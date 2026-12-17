//! LiteLLM price table with a 24 hour on-disk cache that keeps working offline.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/usage/UsageService.ts` (the `RATES_TTL_MS` / `RATES_REFRESH_FLOOR_MS`
//! rate loading, `RatesCacheFile` and `pricing()` status), plus `parseRateTable`.
//! Upstream also tries a GitHub contents API URL as a second source; this port uses the raw URL only.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use aionui_api_types::{UsagePricing, UsagePricingStatus};
use chrono::{DateTime, SecondsFormat, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::sync::Mutex;

use crate::pricing::{RateTable, parse_rate_table};

pub const LITELLM_RATES_URL: &str =
    "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json";

const RATES_TTL_MS: i64 = 24 * 60 * 60 * 1000;
/// Minimum gap between network attempts, so an offline host is not retried on every request.
const RATES_REFRESH_FLOOR_MS: i64 = 60 * 1000;
const FETCH_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RatesCacheFile {
    fetched_at_ms: i64,
    document: Value,
}

struct RatesState {
    loaded_from_disk: bool,
    table: Arc<RateTable>,
    fetched_at_ms: Option<i64>,
    /// True only when the last successful fetch happened in this process.
    fetched_this_run: bool,
    last_attempt_ms: Option<i64>,
}

pub struct RatesStore {
    cache_path: PathBuf,
    url: String,
    client: reqwest::Client,
    state: Mutex<RatesState>,
}

fn now_ms() -> i64 {
    Utc::now().timestamp_millis()
}

impl RatesStore {
    pub fn new(cache_path: PathBuf, url: impl Into<String>) -> Self {
        let client = reqwest::Client::builder()
            .timeout(FETCH_TIMEOUT)
            .build()
            .unwrap_or_default();
        Self {
            cache_path,
            url: url.into(),
            client,
            state: Mutex::new(RatesState {
                loaded_from_disk: false,
                table: Arc::new(RateTable::new()),
                fetched_at_ms: None,
                fetched_this_run: false,
                last_attempt_ms: None,
            }),
        }
    }

    /// The best price table available now. Refreshes when the cache is older than the TTL;
    /// a failed refresh keeps the last cached table.
    pub async fn current(&self) -> (Arc<RateTable>, UsagePricing) {
        let mut state = self.state.lock().await;
        if !state.loaded_from_disk {
            state.loaded_from_disk = true;
            if let Some(cache) = read_cache_file(&self.cache_path).await {
                state.table = Arc::new(parse_rate_table(&cache.document));
                state.fetched_at_ms = Some(cache.fetched_at_ms);
            }
        }
        let now = now_ms();
        let stale = state
            .fetched_at_ms
            .is_none_or(|at| now - at >= RATES_TTL_MS || at > now);
        let may_attempt = state
            .last_attempt_ms
            .is_none_or(|at| now - at >= RATES_REFRESH_FLOOR_MS);
        if stale && may_attempt {
            state.last_attempt_ms = Some(now);
            match self.fetch().await {
                Ok(document) => {
                    let table = parse_rate_table(&document);
                    if table.is_empty() {
                        tracing::warn!(
                            "usage pricing: fetched price table had no usable models; keeping the cached one"
                        );
                    } else {
                        state.table = Arc::new(table);
                        state.fetched_at_ms = Some(now);
                        state.fetched_this_run = true;
                        if let Err(error) = write_cache_file(&self.cache_path, now, &document).await {
                            tracing::warn!(%error, "usage pricing: could not write the price cache");
                        }
                    }
                }
                Err(error) => {
                    tracing::info!(%error, "usage pricing: price refresh failed; using the cached table");
                }
            }
        }
        let status = if state.table.is_empty() {
            UsagePricingStatus::Unavailable
        } else if state.fetched_this_run {
            UsagePricingStatus::Fresh
        } else {
            UsagePricingStatus::Cached
        };
        let pricing = UsagePricing {
            status,
            source: self.url.clone(),
            fetched_at: state
                .fetched_at_ms
                .and_then(DateTime::<Utc>::from_timestamp_millis)
                .map(|dt| dt.to_rfc3339_opts(SecondsFormat::Millis, true)),
            known_models: state.table.len() as u64,
        };
        (state.table.clone(), pricing)
    }

    async fn fetch(&self) -> Result<Value, String> {
        let response = self.client.get(&self.url).send().await.map_err(|e| e.to_string())?;
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status()));
        }
        let document: Value = response.json().await.map_err(|e| e.to_string())?;
        if !document.is_object() {
            return Err("price table is not a JSON object".to_string());
        }
        Ok(document)
    }
}

async fn read_cache_file(path: &Path) -> Option<RatesCacheFile> {
    let bytes = tokio::fs::read(path).await.ok()?;
    serde_json::from_slice(&bytes).ok()
}

/// Write to a sibling temp file and rename, so a crash never leaves a torn cache.
async fn write_cache_file(path: &Path, fetched_at_ms: i64, document: &Value) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        tokio::fs::create_dir_all(parent).await?;
    }
    let bytes = serde_json::to_vec(&RatesCacheFile {
        fetched_at_ms,
        document: document.clone(),
    })?;
    let tmp = path.with_extension("json.tmp");
    tokio::fs::write(&tmp, bytes).await?;
    tokio::fs::rename(&tmp, path).await
}

#[cfg(test)]
#[path = "rates_test.rs"]
mod tests;
