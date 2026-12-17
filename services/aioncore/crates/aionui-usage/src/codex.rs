//! Codex rollout parser (`~/.codex/sessions/**/rollout-*.jsonl`).
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/provider/Drivers/codexUsage.ts` (`parseCodexRecord`,
//! `CodexScanState`, `readCodexTokenUsage`, `rebaseCodexUsage`,
//! `unreportedRequests`, fork-copy suppression) with its test file as the spec.
//!
//! Not ported: the `CodexUsageHistory` lookup that resolves a service tier from
//! t3code's own orchestration database. It has no Uriel equivalent, so a rollout
//! without `thread_settings_applied` bills as standard.
//!
//! Format verified (event and field names only, no content copied) against local rollouts under
//! `~/.codex/sessions`: `session_meta`, `turn_context` (model, turn_id), `token_usage_record`,
//! and `event_msg` `token_count` with `info.{last_token_usage,total_token_usage}` carrying
//! `cache_write_input_tokens`. `thread_settings_applied` was not seen in the sampled file, so the
//! service-tier handling stays as ported and unverified against a local rollout.

use aionui_api_types::{UsageProviderKind, UsageTokenTotals};
use serde_json::Value;

use crate::record::{UsageRecord, UsageSpeed, parse_timestamp_ms};

/// Substrings a Codex line must contain to possibly carry usage or state.
pub const CODEX_USAGE_MARKERS: &[&str] = &[
    "\"token_count\"",
    "\"token_usage_record\"",
    "\"turn_context\"",
    "\"thread_settings_applied\"",
    "\"session_meta\"",
];

/// Forks copy and restamp parent history in a burst (0-40ms gaps); genuine child usage
/// follows a model turn (5s+ observed).
const FORK_COPY_MAX_GAP_MS: i64 = 1000;

const FIELD_COUNT: usize = 6;

/// Validated Codex counters. Fields: input, cached, cache write, output, reasoning, total.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CodexTokenUsage {
    pub input_tokens: i64,
    pub cached_input_tokens: i64,
    pub cache_write_input_tokens: i64,
    pub output_tokens: i64,
    pub reasoning_output_tokens: i64,
    pub total_tokens: i64,
}

impl CodexTokenUsage {
    fn fields(&self) -> [i64; FIELD_COUNT] {
        [
            self.input_tokens,
            self.cached_input_tokens,
            self.cache_write_input_tokens,
            self.output_tokens,
            self.reasoning_output_tokens,
            self.total_tokens,
        ]
    }

    /// Counters that are non-negative and internally consistent, else `None`.
    fn from_fields(f: [i64; FIELD_COUNT]) -> Option<Self> {
        let usage = Self {
            input_tokens: f[0],
            cached_input_tokens: f[1],
            cache_write_input_tokens: f[2],
            output_tokens: f[3],
            reasoning_output_tokens: f[4],
            total_tokens: f[5],
        };
        let valid = f.iter().all(|v| *v >= 0)
            && usage.cached_input_tokens + usage.cache_write_input_tokens <= usage.input_tokens
            && usage.reasoning_output_tokens <= usage.output_tokens
            && usage.total_tokens >= usage.input_tokens + usage.output_tokens;
        valid.then_some(usage)
    }

    fn zip_with(&self, other: &Self, op: impl Fn(i64, i64) -> i64) -> [i64; FIELD_COUNT] {
        let (a, b) = (self.fields(), other.fields());
        std::array::from_fn(|i| op(a[i], b[i]))
    }
}

/// `None` when the value is not an object with numeric input and output, or fails validation.
fn read_codex_token_usage(value: Option<&Value>) -> Option<CodexTokenUsage> {
    let raw = value?.as_object()?;
    let input = raw.get("input_tokens")?;
    let output = raw.get("output_tokens")?;
    if !input.is_number() || !output.is_number() {
        return None;
    }
    let int_or = |key: &str, default: Option<i64>| -> Option<i64> {
        match raw.get(key) {
            None => default,
            Some(v) => v.as_i64(),
        }
    };
    let input = input.as_i64()?;
    let output = output.as_i64()?;
    CodexTokenUsage::from_fields([
        input,
        int_or("cached_input_tokens", Some(0))?,
        int_or("cache_write_input_tokens", Some(0))?,
        output,
        int_or("reasoning_output_tokens", Some(0))?,
        int_or("total_tokens", Some(input + output))?,
    ])
}

/// What a request is billed as is fixed when it is read, not when a later snapshot reconciles it.
#[derive(Debug, Clone)]
struct UnreportedRequest {
    attribution: Attribution,
    usage: CodexTokenUsage,
}

#[derive(Debug, Clone)]
struct Attribution {
    timestamp_ms: i64,
    model: String,
    speed: UsageSpeed,
}

/// Codex `token_count` events carry no model or service tier, so both are carried forward:
/// the model from the most recent `turn_context`, the tier from `thread_settings_applied`.
#[derive(Debug, Clone, Default)]
pub struct CodexScanState {
    model: String,
    speed: UsageSpeed,
    session_id: String,
    last_usage_signature: Option<CodexTokenUsage>,
    last_cumulative_usage: Option<CodexTokenUsage>,
    sequence_start_signature: Option<(i64, CodexTokenUsage)>,
    /// `token_usage_record` usage since the last cumulative snapshot, one entry per record.
    unreported_requests: Option<Vec<UnreportedRequest>>,
    malformed_records: u64,
    saw_session_meta: bool,
    suppressing_fork_copies: bool,
    fork_copy_anchor_ms: i64,
}

impl CodexScanState {
    pub fn new() -> Self {
        Self::default()
    }

    /// Cumulative malformed or inconsistent usage records, including skipped records.
    pub fn malformed_records(&self) -> u64 {
        self.malformed_records
    }

    #[cfg(test)]
    fn last_cumulative(&self) -> Option<CodexTokenUsage> {
        self.last_cumulative_usage
    }
}

// A zeroed baseline rebases the counters, so the sequence start measured against it is forgotten.
fn rebase(state: &mut CodexScanState, cumulative: CodexTokenUsage) {
    state.last_cumulative_usage = Some(cumulative);
    state.unreported_requests = None;
    if cumulative.input_tokens + cumulative.output_tokens == 0 {
        state.sequence_start_signature = None;
    }
}

fn advance(previous: Option<CodexTokenUsage>, last: CodexTokenUsage) -> Option<CodexTokenUsage> {
    let base = previous.map_or([0; FIELD_COUNT], |p| p.fields());
    let l = last.fields();
    CodexTokenUsage::from_fields(std::array::from_fn(|i| base[i] + l[i]))
}

/// An interrupted turn can end before a snapshot reports its last request. Bill those requests
/// only when the `token_usage_record`s since the previous snapshot explain the whole gap; `last`
/// is the final one.
fn unreported_requests(
    previous: Option<CodexTokenUsage>,
    cumulative: CodexTokenUsage,
    last: CodexTokenUsage,
    pending: Option<&Vec<UnreportedRequest>>,
) -> Option<Vec<UnreportedRequest>> {
    let (previous, pending) = (previous?, pending?);
    let gap = cumulative.zip_with(&previous, |a, b| a - b);
    let mut sums = [0i64; FIELD_COUNT];
    for request in pending {
        for (sum, v) in sums.iter_mut().zip(request.usage.fields()) {
            *sum += v;
        }
    }
    if gap != sums {
        return None;
    }
    let final_request = pending.last()?;
    let remainder = CodexTokenUsage::from_fields(final_request.usage.zip_with(&last, |a, b| a - b))?;
    let mut bridged: Vec<UnreportedRequest> = pending[..pending.len() - 1].to_vec();
    bridged.push(UnreportedRequest {
        attribution: final_request.attribution.clone(),
        usage: remainder,
    });
    bridged.retain(|r| r.usage.input_tokens + r.usage.output_tokens > 0);
    Some(bridged)
}

fn is_forked_session_meta(payload: &Value) -> bool {
    if payload.get("forked_from_id").is_some_and(Value::is_string) {
        return true;
    }
    payload
        .pointer("/source/subagent/thread_spawn/parent_thread_id")
        .is_some_and(Value::is_string)
}

// The first usage line past the copied burst ends suppression for the rest of the rollout.
fn is_fork_copy(state: &mut CodexScanState, timestamp_ms: i64) -> bool {
    if !state.suppressing_fork_copies {
        return false;
    }
    if timestamp_ms - state.fork_copy_anchor_ms < FORK_COPY_MAX_GAP_MS {
        state.fork_copy_anchor_ms = timestamp_ms;
        return true;
    }
    state.suppressing_fork_copies = false;
    state.last_usage_signature = None;
    false
}

/// Missing, default and standard tiers bill as standard; fast aliases priority.
fn codex_speed(service_tier: Option<&Value>) -> UsageSpeed {
    match service_tier.and_then(Value::as_str) {
        Some("priority" | "fast") => UsageSpeed::Fast,
        Some("ultrafast") => UsageSpeed::Ultrafast,
        _ => UsageSpeed::Standard,
    }
}

/// Cumulative counters validate request deltas. Older events without cumulative counters use
/// normalized consecutive-request deduplication.
pub fn parse_codex_line(line: &str, state: &mut CodexScanState) -> Vec<UsageRecord> {
    match serde_json::from_str::<Value>(line) {
        Ok(value) => parse_codex_record(&value, state),
        Err(_) => Vec::new(),
    }
}

fn attribution(state: &CodexScanState, timestamp_ms: i64) -> Attribution {
    Attribution {
        timestamp_ms,
        model: state.model.clone(),
        speed: state.speed,
    }
}

fn request_record(state: &CodexScanState, usage: &CodexTokenUsage, attribution: &Attribution) -> UsageRecord {
    UsageRecord {
        provider: UsageProviderKind::Codex,
        timestamp_ms: attribution.timestamp_ms,
        model: attribution.model.clone(),
        session_id: state.session_id.clone(),
        totals: UsageTokenTotals {
            // Codex reports `input_tokens` inclusive of the cached portion.
            uncached_input_tokens: (usage.input_tokens - usage.cached_input_tokens - usage.cache_write_input_tokens)
                as u64,
            cached_input_tokens: usage.cached_input_tokens as u64,
            cache_creation_tokens: usage.cache_write_input_tokens as u64,
            output_tokens: usage.output_tokens as u64,
            // Reported inside output_tokens, surfaced separately for the token mix.
            reasoning_tokens: usage.reasoning_output_tokens as u64,
        },
        reported_cost_usd: None,
        speed: attribution.speed,
        dedupe_key: None,
    }
}

pub fn parse_codex_record(record: &Value, state: &mut CodexScanState) -> Vec<UsageRecord> {
    let Some(payload) = record.get("payload").filter(|p| p.is_object()) else {
        return Vec::new();
    };
    let payload_type = payload.get("type").and_then(Value::as_str);
    let record_type = record.get("type").and_then(Value::as_str);

    if record_type == Some("session_meta") {
        // Only the first meta identifies this session; copied ancestor metas would misattribute.
        if state.saw_session_meta {
            return Vec::new();
        }
        state.saw_session_meta = true;
        let id = payload.get("id").or_else(|| payload.get("session_id"));
        if let Some(id) = id.and_then(Value::as_str) {
            state.session_id = id.to_string();
        }
        if let Some(meta_ms) = parse_timestamp_ms(record.get("timestamp"))
            && is_forked_session_meta(payload)
        {
            state.suppressing_fork_copies = true;
            state.fork_copy_anchor_ms = meta_ms;
        }
        return Vec::new();
    }

    if record_type == Some("turn_context") {
        if let Some(model) = payload.get("model").and_then(Value::as_str) {
            state.model = model.to_string();
        }
        return Vec::new();
    }

    // Several of these may sit between two snapshots, so they only explain a gap in the counters.
    if record_type == Some("token_usage_record") {
        let timestamp_ms = parse_timestamp_ms(record.get("timestamp"));
        let usage = read_codex_token_usage(payload.get("usage"));
        let (Some(timestamp_ms), Some(usage)) = (timestamp_ms, usage) else {
            return Vec::new();
        };
        if state.model.is_empty() || is_fork_copy(state, timestamp_ms) {
            return Vec::new();
        }
        let attribution = attribution(state, timestamp_ms);
        state
            .unreported_requests
            .get_or_insert_with(Vec::new)
            .push(UnreportedRequest { attribution, usage });
        return Vec::new();
    }

    if payload_type == Some("thread_settings_applied") {
        if let Some(settings) = payload.get("thread_settings").filter(|s| s.is_object()) {
            state.speed = codex_speed(settings.get("service_tier"));
        }
        return Vec::new();
    }

    if payload_type != Some("token_count") {
        return Vec::new();
    }
    let Some(info) = payload.get("info").filter(|i| i.is_object()) else {
        return Vec::new();
    };

    // Codex may re-emit these counters after the model or timestamp becomes available.
    let Some(timestamp_ms) = parse_timestamp_ms(record.get("timestamp")) else {
        return Vec::new();
    };
    if state.model.is_empty() {
        return Vec::new();
    }

    let last = read_codex_token_usage(info.get("last_token_usage"));
    let raw_cumulative = info.get("total_token_usage").filter(|v| !v.is_null());
    let has_cumulative = raw_cumulative.is_some();
    let cumulative = if has_cumulative {
        read_codex_token_usage(raw_cumulative)
    } else {
        None
    };

    if is_fork_copy(state, timestamp_ms) {
        // Copied history is already billed in the parent, but establishes the child's baseline.
        if let Some(cumulative) = cumulative {
            rebase(state, cumulative);
        } else if !has_cumulative
            && let Some(last) = last
            && Some(last) != state.last_usage_signature
        {
            state.last_cumulative_usage = advance(state.last_cumulative_usage, last);
        }
        state.last_usage_signature = last;
        return Vec::new();
    }

    let previous = state.last_cumulative_usage;
    let pending = state.unreported_requests.clone();
    // A valid snapshot remains the next baseline even when its paired request is malformed.
    if let Some(cumulative) = cumulative {
        rebase(state, cumulative);
    }
    let Some(last) = last else {
        state.malformed_records += 1;
        return Vec::new();
    };
    if has_cumulative && cumulative.is_none() {
        state.malformed_records += 1;
        return Vec::new();
    }

    // Zero-component counters report context size, not a request: fill_to_context_window, or the
    // post-compaction marker whose total is the new context size (its cumulative may reset to zero).
    if last.input_tokens + last.output_tokens == 0 {
        state.last_usage_signature = None;
        return Vec::new();
    }

    if let (Some(cumulative), Some(previous)) = (cumulative, previous)
        && cumulative.fields() == previous.fields()
    {
        return Vec::new();
    }

    if last.total_tokens != last.input_tokens + last.output_tokens {
        state.malformed_records += 1;
        return Vec::new();
    }

    let mut unreported: Vec<UnreportedRequest> = Vec::new();
    if let Some(cumulative) = cumulative {
        // A session resumed in a new Codex process restarts its cumulative counters at this request.
        let restarted = cumulative.fields() == last.fields();
        let sequence_start = (timestamp_ms, last);
        // Only the same event is a replay; a later request can restart with identical counters.
        if restarted && state.sequence_start_signature == Some(sequence_start) {
            state.last_cumulative_usage = previous;
            return Vec::new();
        }
        // Forks and paginated continuations can inherit totals without copying a counter
        // snapshot. Only bill the latest request, and require the unseen prefix to be valid usage.
        let reconciled = match previous {
            None => CodexTokenUsage::from_fields(cumulative.zip_with(&last, |a, b| a - b)).is_some(),
            Some(previous) => cumulative.zip_with(&previous, |a, b| a - b) == last.fields(),
        };
        if !restarted && !reconciled {
            match unreported_requests(previous, cumulative, last, pending.as_ref()) {
                Some(bridged) => unreported = bridged,
                None => {
                    state.malformed_records += 1;
                    return Vec::new();
                }
            }
        }
        if restarted {
            state.sequence_start_signature = Some(sequence_start);
        }
    } else {
        if state.last_usage_signature == Some(last) {
            return Vec::new();
        }
        // Advance expected totals for billed legacy requests so a cumulative re-emission is stale.
        let Some(advanced) = advance(previous, last) else {
            state.malformed_records += 1;
            return Vec::new();
        };
        state.last_cumulative_usage = Some(advanced);
    }
    state.last_usage_signature = Some(last);

    let mut records: Vec<UsageRecord> = unreported
        .iter()
        .map(|request| request_record(state, &request.usage, &request.attribution))
        .collect();
    records.push(request_record(state, &last, &attribution(state, timestamp_ms)));
    records
}

#[cfg(test)]
#[path = "codex_test.rs"]
mod tests;
