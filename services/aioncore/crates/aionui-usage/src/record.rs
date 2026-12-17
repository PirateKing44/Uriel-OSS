//! Shared usage record types and tiny helpers.
//!
//! Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `packages/provider-core/src/server/usage.ts` (`UsageRecord`, `tokenCount`,
//! `parseTimestampMs`, `totalTokens`).

use aionui_api_types::{UsageProviderKind, UsageTokenTotals};
use chrono::DateTime;
use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum UsageSpeed {
    #[default]
    Standard,
    Fast,
    Ultrafast,
}

/// One billed provider request, produced by a transcript parser.
#[derive(Debug, Clone, PartialEq)]
pub struct UsageRecord {
    pub provider: UsageProviderKind,
    pub timestamp_ms: i64,
    pub model: String,
    pub session_id: String,
    pub totals: UsageTokenTotals,
    pub reported_cost_usd: Option<f64>,
    pub speed: UsageSpeed,
    pub dedupe_key: Option<String>,
}

/// Reasoning tokens are a subset of output tokens and must not be added again.
#[cfg(test)]
pub fn total_tokens(totals: &UsageTokenTotals) -> u64 {
    totals.uncached_input_tokens + totals.cached_input_tokens + totals.cache_creation_tokens + totals.output_tokens
}

/// A finite positive JSON number truncated to an integer; anything else is zero.
pub fn token_count(value: Option<&Value>) -> u64 {
    match value.and_then(Value::as_f64) {
        Some(n) if n.is_finite() && n > 0.0 => n.trunc() as u64,
        _ => 0,
    }
}

/// Epoch milliseconds of an RFC 3339 timestamp string.
pub fn parse_timestamp_ms(value: Option<&Value>) -> Option<i64> {
    let text = value?.as_str()?;
    DateTime::parse_from_rfc3339(text).ok().map(|dt| dt.timestamp_millis())
}
