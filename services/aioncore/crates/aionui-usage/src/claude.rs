//! Claude Code transcript parser (`~/.claude/projects/**/*.jsonl`).
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/provider/Drivers/claudeUsage.ts` (`parseClaudeRecord`,
//! `parseClaudeLine`) and its test file as the test spec.
//!
//! Format verified (field names only, no content copied) against local transcripts under
//! `~/.claude/projects`: assistant records carry `message.{id,model,usage}`, `requestId`,
//! `sessionId`, and `usage.{input_tokens,cache_read_input_tokens,cache_creation_input_tokens,
//! output_tokens,speed,iterations}`.

use aionui_api_types::{UsageProviderKind, UsageTokenTotals};
use serde_json::Value;

use crate::record::{UsageRecord, UsageSpeed, parse_timestamp_ms, token_count};

/// Claude Code uses this model for local placeholders that never reached the API.
pub const CLAUDE_SYNTHETIC_MODEL: &str = "<synthetic>";

/// Substrings a Claude line must contain to possibly carry usage.
pub const CLAUDE_USAGE_MARKERS: &[&str] = &["\"usage\""];

/// Claude writes one record per assistant content block, and every one repeats the
/// parent message's whole `usage`. Callers must drop repeats by `dedupe_key`.
pub fn parse_claude_line(line: &str) -> Vec<UsageRecord> {
    match serde_json::from_str::<Value>(line) {
        Ok(value) => parse_claude_record(&value),
        Err(_) => Vec::new(),
    }
}

fn str_field<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value.get(key).and_then(Value::as_str)
}

pub fn parse_claude_record(record: &Value) -> Vec<UsageRecord> {
    if !record.is_object() || str_field(record, "type") != Some("assistant") {
        return Vec::new();
    }
    let Some(message) = record.get("message").filter(|m| m.is_object()) else {
        return Vec::new();
    };
    let Some(usage) = message.get("usage").filter(|u| u.is_object()) else {
        return Vec::new();
    };
    let Some(timestamp_ms) = parse_timestamp_ms(record.get("timestamp")) else {
        return Vec::new();
    };
    let model = str_field(message, "model").unwrap_or("");
    if model.is_empty() || model == CLAUDE_SYNTHETIC_MODEL {
        return Vec::new();
    }

    let message_id = str_field(message, "id");
    let request_id = str_field(record, "requestId");
    let dedupe_key = if message_id.is_none() && request_id.is_none() {
        None
    } else {
        Some(format!("{}:{}", message_id.unwrap_or(""), request_id.unwrap_or("")))
    };
    let speed = if str_field(usage, "speed") == Some("fast") {
        UsageSpeed::Fast
    } else {
        UsageSpeed::Standard
    };
    let session_id = str_field(record, "sessionId").unwrap_or("").to_string();

    let executor = UsageRecord {
        provider: UsageProviderKind::Claude,
        timestamp_ms,
        model: model.to_string(),
        session_id: session_id.clone(),
        totals: UsageTokenTotals {
            uncached_input_tokens: token_count(usage.get("input_tokens")),
            cached_input_tokens: token_count(usage.get("cache_read_input_tokens")),
            cache_creation_tokens: token_count(usage.get("cache_creation_input_tokens")),
            output_tokens: token_count(usage.get("output_tokens")),
            // Anthropic folds thinking tokens into output and does not break them out.
            reasoning_tokens: 0,
        },
        reported_cost_usd: record
            .get("costUSD")
            .and_then(Value::as_f64)
            .filter(|cost| cost.is_finite()),
        speed,
        dedupe_key: dedupe_key.clone(),
    };

    // Top-level `usage` is the executor's alone. Advisor calls run on another model at its
    // own rates and appear only in `iterations`, so each is its own record under that model.
    let mut records = vec![executor];
    let Some(iterations) = usage.get("iterations").and_then(Value::as_array) else {
        return records;
    };
    for (index, iteration) in iterations.iter().enumerate() {
        if !iteration.is_object() || str_field(iteration, "type") != Some("advisor_message") {
            continue;
        }
        let advisor_model = str_field(iteration, "model").unwrap_or("");
        if advisor_model.is_empty() || advisor_model == CLAUDE_SYNTHETIC_MODEL {
            continue;
        }
        records.push(UsageRecord {
            provider: UsageProviderKind::Claude,
            timestamp_ms,
            model: advisor_model.to_string(),
            session_id: session_id.clone(),
            totals: UsageTokenTotals {
                uncached_input_tokens: token_count(iteration.get("input_tokens")),
                cached_input_tokens: token_count(iteration.get("cache_read_input_tokens")),
                cache_creation_tokens: token_count(iteration.get("cache_creation_input_tokens")),
                output_tokens: token_count(iteration.get("output_tokens")),
                reasoning_tokens: 0,
            },
            reported_cost_usd: None,
            speed,
            dedupe_key: dedupe_key.as_ref().map(|key| format!("{key}:advisor:{index}")),
        });
    }
    records
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn line(overrides: Value) -> String {
        let mut base = json!({
            "type": "assistant",
            "timestamp": "2026-08-01T05:17:49.919Z",
            "sessionId": "s1",
            "requestId": "req_1",
            "message": {
                "id": "msg_1",
                "model": "claude-opus-4-1",
                "usage": {
                    "input_tokens": 10,
                    "cache_read_input_tokens": 200,
                    "cache_creation_input_tokens": 30,
                    "output_tokens": 40
                }
            }
        });
        if let (Some(base), Some(extra)) = (base.as_object_mut(), overrides.as_object()) {
            for (k, v) in extra {
                base.insert(k.clone(), v.clone());
            }
        }
        base.to_string()
    }

    #[test]
    fn extracts_token_totals_and_a_dedupe_key() {
        let records = parse_claude_line(&line(json!({})));
        assert_eq!(records.len(), 1);
        let record = &records[0];
        assert_eq!(record.model, "claude-opus-4-1");
        assert_eq!(record.session_id, "s1");
        assert_eq!(record.totals.uncached_input_tokens, 10);
        assert_eq!(record.totals.cached_input_tokens, 200);
        assert_eq!(record.totals.cache_creation_tokens, 30);
        assert_eq!(record.totals.output_tokens, 40);
        assert_eq!(record.dedupe_key.as_deref(), Some("msg_1:req_1"));
        assert_eq!(record.speed, UsageSpeed::Standard);
    }

    #[test]
    fn gives_every_content_block_of_one_message_the_same_dedupe_key() {
        let a = parse_claude_line(&line(json!({})));
        let b = parse_claude_line(&line(json!({"uuid": "other"})));
        assert_eq!(a[0].dedupe_key, b[0].dedupe_key);
    }

    #[test]
    fn skips_placeholders_and_non_assistant_lines_but_keeps_zero_token_responses() {
        let synthetic = line(json!({"message": {"id": "m", "model": "<synthetic>", "usage": {"input_tokens": 5}}}));
        assert!(parse_claude_line(&synthetic).is_empty());
        assert!(parse_claude_line(&line(json!({"type": "user"}))).is_empty());
        assert!(parse_claude_line(&line(json!({"timestamp": "nope"}))).is_empty());
        assert!(parse_claude_line("{not json").is_empty());
        assert!(parse_claude_line(&line(json!({"message": {"id": "m", "model": "x"}}))).is_empty());
        let zero = line(
            json!({"message": {"id": "m", "model": "claude-x", "usage": {"input_tokens": 0, "output_tokens": 0}}}),
        );
        assert_eq!(parse_claude_line(&zero).len(), 1);
    }

    #[test]
    fn reports_the_advisor_models_tokens_as_their_own_record() {
        let advisor = line(json!({"message": {
            "id": "msg_1", "model": "claude-sonnet-4",
            "usage": {"input_tokens": 1, "output_tokens": 2, "speed": "fast", "iterations": [
                {"type": "message", "input_tokens": 99},
                {"type": "advisor_message", "model": "claude-opus-4-1", "input_tokens": 7,
                 "cache_read_input_tokens": 8, "cache_creation_input_tokens": 9, "output_tokens": 6},
                {"type": "advisor_message", "model": "", "input_tokens": 1},
                {"type": "advisor_message", "model": "<synthetic>"},
                "garbage"
            ]}
        }}));
        let records = parse_claude_line(&advisor);
        assert_eq!(records.len(), 2);
        assert_eq!(records[0].model, "claude-sonnet-4");
        assert_eq!(records[0].totals.uncached_input_tokens, 1);
        assert_eq!(records[1].model, "claude-opus-4-1");
        assert_eq!(records[1].totals.cached_input_tokens, 8);
        assert_eq!(records[1].dedupe_key.as_deref(), Some("msg_1:req_1:advisor:1"));
        assert_eq!(records[1].speed, UsageSpeed::Fast);
        assert!(records[1].reported_cost_usd.is_none());
    }

    #[test]
    fn missing_ids_give_no_dedupe_key_and_cost_is_kept_when_finite() {
        let l = line(
            json!({"requestId": null, "costUSD": 0.25, "message": {"model": "claude-x", "usage": {"output_tokens": 3}}}),
        );
        let r = &parse_claude_line(&l)[0];
        assert_eq!(r.dedupe_key, None);
        assert_eq!(r.reported_cost_usd, Some(0.25));
    }
}
