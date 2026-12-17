//! Usage summary and limits business logic. No HTTP types here.
//!
//! Orchestration adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/server/src/usage/UsageService.ts`
//! (window start slack, per-directory sources, cross-file dedupe of shared Codex sessions,
//! malformed-record warning). Not ported: the persisted scan cache, remote hosts, inflight
//! scan sharing and the CLIProxyAPI sources.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use aionui_api_types::{
    ProviderUsageLimitsEntry, USAGE_CONTRACT_VERSION, UsageLimitsResponse, UsageProviderKind, UsageResolution,
    UsageSettings, UsageSettingsPatch, UsageSource, UsageSourceFingerprint, UsageSourceStatus, UsageSummary,
    UsageSummaryInput,
};
use chrono::{DateTime, NaiveDate, SecondsFormat, Utc};
use tokio::sync::Semaphore;

use crate::aggregate::{AggregateOptions, UsageAggregator, canonical_model_filter, resolve_model_aliases};
use crate::codex_probe::CodexLimitsSource;
use crate::error::UsageError;
use crate::limits::{claude_limits_unavailable, codex_rate_limits_to_limits, make_unavailable_usage_limits};
use crate::pricing::create_override_rate_table;
use crate::rates::RatesStore;
use crate::reader::{ParsedTranscript, TranscriptFormat, list_transcript_files, read_transcript_records};
use crate::settings::UsageSettingsStore;
use aionui_api_types::ProviderUsageUnavailableReason;

// mtime slack includes writes just before local midnight on the window's first day.
const MTIME_SLACK_MS: i64 = 36 * 60 * 60 * 1000;
const MAX_HOURLY_WINDOW_MS: i64 = 24 * 60 * 60 * 1000;
const CACHE_RETENTION_MS: i64 = 92 * 24 * 60 * 60 * 1000;
const READ_CONCURRENCY: usize = 4;

/// Transcript directories on this host.
#[derive(Debug, Clone)]
pub struct UsageRoots {
    pub claude_projects: PathBuf,
    pub codex_sessions: PathBuf,
}

impl UsageRoots {
    /// `CLAUDE_CONFIG_DIR` or `~/.claude`, and `CODEX_HOME` or `~/.codex`.
    pub fn from_env() -> Self {
        let home = dirs::home_dir().unwrap_or_default();
        let from_env = |name: &str, fallback: &str| -> PathBuf {
            std::env::var(name)
                .ok()
                .map(|v| v.trim().to_string())
                .filter(|v| !v.is_empty())
                .map_or_else(|| home.join(fallback), PathBuf::from)
        };
        Self {
            claude_projects: from_env("CLAUDE_CONFIG_DIR", ".claude").join("projects"),
            codex_sessions: from_env("CODEX_HOME", ".codex").join("sessions"),
        }
    }
}

struct CachedFile {
    size: u64,
    mtime_ms: i64,
    parsed: Arc<ParsedTranscript>,
}

pub struct UsageService {
    roots: UsageRoots,
    rates: Arc<RatesStore>,
    settings: Arc<UsageSettingsStore>,
    limits_source: Arc<dyn CodexLimitsSource>,
    file_cache: Mutex<HashMap<PathBuf, CachedFile>>,
    host_id: String,
}

struct ProviderScan {
    provider: UsageProviderKind,
    root: PathBuf,
    format: TranscriptFormat,
}

struct ScannedFile {
    parsed: Arc<ParsedTranscript>,
}

struct ScannedRoot {
    provider: UsageProviderKind,
    root: PathBuf,
    volume_id: String,
    exists: bool,
    failed_paths: u64,
    files: Vec<ScannedFile>,
}

impl UsageService {
    pub fn new(
        roots: UsageRoots,
        rates: Arc<RatesStore>,
        settings: Arc<UsageSettingsStore>,
        limits_source: Arc<dyn CodexLimitsSource>,
    ) -> Self {
        Self {
            roots,
            rates,
            settings,
            limits_source,
            file_cache: Mutex::new(HashMap::new()),
            host_id: "local".to_string(),
        }
    }

    pub async fn settings(&self) -> UsageSettings {
        self.settings.get().await
    }

    pub async fn patch_settings(&self, patch: UsageSettingsPatch) -> Result<UsageSettings, UsageError> {
        self.settings.patch(patch).await
    }

    pub async fn summary(&self, input: UsageSummaryInput) -> Result<UsageSummary, UsageError> {
        let started = Instant::now();
        let window = ValidatedWindow::parse(&input)?;
        let settings = self.settings.get().await;
        let (rate_table, pricing) = self.rates.current().await;

        let model_filter = canonical_model_filter(input.model_filter.as_ref());
        let mut aggregator = UsageAggregator::new(AggregateOptions {
            time_zone: input.time_zone.clone(),
            since_day: input.since_day.clone(),
            until_day: input.until_day.clone(),
            rates: (*rate_table).clone(),
            price_overrides: Some(create_override_rate_table(&settings.price_overrides)),
            model_aliases: resolve_model_aliases(&settings.model_aliases),
            model_filter: model_filter.clone(),
            resolution: window.resolution,
            since_time_ms: window.since_time_ms,
            until_time_ms: window.until_time_ms,
        })
        .map_err(UsageError::Invalid)?;

        let scans = [
            ProviderScan {
                provider: UsageProviderKind::Claude,
                root: self.roots.claude_projects.clone(),
                format: TranscriptFormat::Claude,
            },
            ProviderScan {
                provider: UsageProviderKind::Codex,
                root: self.roots.codex_sessions.clone(),
                format: TranscriptFormat::Codex,
            },
        ];
        let mut scanned_roots = Vec::new();
        for scan in scans {
            scanned_roots.push(self.scan_root(scan, window.window_start_ms).await?);
        }

        let cross_file_sessions = shared_codex_sessions(&scanned_roots);
        let mut sources = Vec::new();
        for scanned in &scanned_roots {
            let mut scanned_files = 0u64;
            let mut skipped_files = 0u64;
            let mut malformed = 0u64;
            let mut session_ids: HashSet<String> = HashSet::new();
            let dir = scanned.root.to_string_lossy().into_owned();
            for file in &scanned.files {
                malformed += file.parsed.malformed_records;
                if file.parsed.records.is_empty() {
                    skipped_files += 1;
                    continue;
                }
                scanned_files += 1;
                let mut occurrences: HashMap<String, u64> = HashMap::new();
                for record in &file.parsed.records {
                    let mut record = record.clone();
                    if record.provider == UsageProviderKind::Codex && cross_file_sessions.contains(&record.session_id) {
                        // Dedupe moved copies but retain repeated equal events within a file,
                        // including second-precision timestamps.
                        let key = format!(
                            "{}\u{0}{}\u{0}{}\u{0}{}\u{0}{:?}",
                            record.provider.as_str(),
                            record.session_id,
                            record.timestamp_ms,
                            record.model,
                            record.totals
                        );
                        let occurrence = occurrences.entry(key.clone()).or_insert(0);
                        *occurrence += 1;
                        record.dedupe_key = Some(format!("{key}:{occurrence}"));
                    }
                    if aggregator.add(&record, &dir) && !record.session_id.is_empty() {
                        session_ids.insert(record.session_id.clone());
                    }
                }
            }
            sources.push(self.describe_source(scanned, scanned_files, skipped_files, malformed, session_ids.len()));
        }

        let result = aggregator.finish();
        tracing::debug!(
            duplicates_dropped = result.duplicates_dropped,
            out_of_window = result.out_of_window,
            "usage summary aggregated"
        );
        Ok(UsageSummary {
            contract_version: USAGE_CONTRACT_VERSION,
            read_at: Utc::now().to_rfc3339_opts(SecondsFormat::Millis, true),
            time_zone: input.time_zone,
            since_day: input.since_day,
            until_day: input.until_day,
            buckets: result.buckets,
            sources,
            pricing,
            scan_duration_ms: started.elapsed().as_millis() as u64,
            model_filter,
        })
    }

    fn describe_source(
        &self,
        scanned: &ScannedRoot,
        scanned_files: u64,
        skipped_files: u64,
        malformed: u64,
        distinct_sessions: usize,
    ) -> UsageSource {
        let base_message = if !scanned.exists {
            Some("No transcript directory on this environment.".to_string())
        } else if scanned.failed_paths > 0 {
            Some("Some transcript paths could not be read.".to_string())
        } else {
            None
        };
        let status = if !scanned.exists && scanned_files == 0 {
            UsageSourceStatus::Missing
        } else if malformed > 0 || scanned.failed_paths > 0 {
            UsageSourceStatus::Partial
        } else {
            UsageSourceStatus::Ok
        };
        let message = if malformed > 0 {
            let warning =
                format!("{malformed} malformed or inconsistent usage record(s) were skipped; usage may be incomplete.");
            Some(
                [base_message, Some(warning)]
                    .into_iter()
                    .flatten()
                    .collect::<Vec<_>>()
                    .join(" "),
            )
        } else {
            base_message
        };
        UsageSource {
            fingerprint: UsageSourceFingerprint {
                host_id: self.host_id.clone(),
                provider: scanned.provider,
                resolved_home_path: scanned.root.to_string_lossy().into_owned(),
                volume_id: scanned.volume_id.clone(),
            },
            status,
            scanned_files,
            skipped_files,
            malformed_records: malformed,
            distinct_sessions: distinct_sessions as u64,
            message,
        }
    }

    async fn scan_root(&self, scan: ProviderScan, window_start_ms: i64) -> Result<ScannedRoot, UsageError> {
        let root = scan.root.clone();
        let exists = tokio::fs::metadata(&root).await.is_ok();
        let volume_id = volume_id(&root).await;
        if !exists {
            return Ok(ScannedRoot {
                provider: scan.provider,
                root,
                volume_id,
                exists,
                failed_paths: 0,
                files: Vec::new(),
            });
        }
        let listing_root = root.clone();
        let listed = tokio::task::spawn_blocking(move || list_transcript_files(&listing_root, window_start_ms))
            .await
            .map_err(|e| UsageError::Scan(e.to_string()))?;

        let semaphore = Arc::new(Semaphore::new(READ_CONCURRENCY));
        let mut tasks = Vec::new();
        for file in listed.files {
            let cached = {
                let cache = self.file_cache.lock().unwrap_or_else(|e| e.into_inner());
                cache
                    .get(&file.path)
                    .filter(|c| c.size == file.size && c.mtime_ms == file.mtime_ms)
                    .map(|c| c.parsed.clone())
            };
            let semaphore = semaphore.clone();
            let format = scan.format;
            tasks.push(tokio::spawn(async move {
                if let Some(parsed) = cached {
                    return (file, Some(parsed));
                }
                let _permit = semaphore.acquire_owned().await.ok();
                let path = file.path.clone();
                let parsed = tokio::task::spawn_blocking(move || read_transcript_records(&path, format))
                    .await
                    .ok()
                    .flatten()
                    .map(Arc::new);
                (file, parsed)
            }));
        }

        let mut files = Vec::new();
        let mut failed_paths = listed.failed_paths;
        for task in tasks {
            let (file, parsed) = task.await.map_err(|e| UsageError::Scan(e.to_string()))?;
            match parsed {
                Some(parsed) => {
                    self.file_cache.lock().unwrap_or_else(|e| e.into_inner()).insert(
                        file.path.clone(),
                        CachedFile {
                            size: file.size,
                            mtime_ms: file.mtime_ms,
                            parsed: parsed.clone(),
                        },
                    );
                    files.push(ScannedFile { parsed });
                }
                None => failed_paths += 1,
            }
        }
        let retention_cutoff = Utc::now().timestamp_millis() - CACHE_RETENTION_MS;
        self.file_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .retain(|_, c| c.mtime_ms >= retention_cutoff);
        Ok(ScannedRoot {
            provider: scan.provider,
            root,
            volume_id,
            exists,
            failed_paths,
            files,
        })
    }

    /// Current limit windows per provider. A failed probe is reported as unavailable, not as an error.
    pub async fn limits(&self) -> UsageLimitsResponse {
        let checked_at = Utc::now().to_rfc3339_opts(SecondsFormat::Millis, true);
        let codex = match self.limits_source.read_rate_limits().await {
            Ok(response) => codex_rate_limits_to_limits(&response, &checked_at),
            Err(message) => {
                make_unavailable_usage_limits(&checked_at, ProviderUsageUnavailableReason::ProbeFailed, Some(&message))
            }
        };
        UsageLimitsResponse {
            providers: vec![
                ProviderUsageLimitsEntry {
                    provider: UsageProviderKind::Claude,
                    label: "Claude".to_string(),
                    limits: claude_limits_unavailable(&checked_at),
                },
                ProviderUsageLimitsEntry {
                    provider: UsageProviderKind::Codex,
                    label: "Codex".to_string(),
                    limits: codex,
                },
            ],
        }
    }
}

/// Only Codex sessions can appear in more than one file (a rollout that moved after it was read).
fn shared_codex_sessions(roots: &[ScannedRoot]) -> HashSet<String> {
    let mut first_file: HashMap<&str, usize> = HashMap::new();
    let mut shared = HashSet::new();
    let mut index = 0usize;
    for root in roots {
        for file in &root.files {
            index += 1;
            let mut previous = "";
            for record in &file.parsed.records {
                let id = record.session_id.as_str();
                if record.provider != UsageProviderKind::Codex || id == previous || id.is_empty() {
                    continue;
                }
                previous = id;
                match first_file.get(id) {
                    None => {
                        first_file.insert(id, index);
                    }
                    Some(first) if *first != index => {
                        shared.insert(id.to_string());
                    }
                    Some(_) => {}
                }
            }
        }
    }
    shared
}

#[cfg(unix)]
async fn volume_id(path: &Path) -> String {
    use std::os::unix::fs::MetadataExt;
    tokio::fs::metadata(path)
        .await
        .map(|m| format!("{}:{}", m.dev(), m.ino()))
        .unwrap_or_default()
}

#[cfg(not(unix))]
async fn volume_id(_path: &Path) -> String {
    String::new()
}

struct ValidatedWindow {
    resolution: UsageResolution,
    since_time_ms: Option<i64>,
    until_time_ms: Option<i64>,
    window_start_ms: i64,
}

impl ValidatedWindow {
    fn parse(input: &UsageSummaryInput) -> Result<Self, UsageError> {
        let invalid = |m: &str| UsageError::Invalid(m.to_string());
        if input.time_zone.trim().is_empty() {
            return Err(invalid("A time zone is required."));
        }
        let since = NaiveDate::parse_from_str(&input.since_day, "%Y-%m-%d")
            .map_err(|_| invalid("sinceDay must be a YYYY-MM-DD date."))?;
        let until = NaiveDate::parse_from_str(&input.until_day, "%Y-%m-%d")
            .map_err(|_| invalid("untilDay must be a YYYY-MM-DD date."))?;
        if since > until {
            return Err(invalid("sinceDay must not be after untilDay."));
        }
        let resolution = input.resolution.unwrap_or_default();
        let day_start = since
            .and_hms_opt(0, 0, 0)
            .unwrap_or_default()
            .and_utc()
            .timestamp_millis();
        if resolution == UsageResolution::Day {
            return Ok(Self {
                resolution,
                since_time_ms: None,
                until_time_ms: None,
                window_start_ms: day_start - MTIME_SLACK_MS,
            });
        }
        let parse = |value: &Option<String>, name: &str| -> Result<i64, UsageError> {
            let text = value
                .as_deref()
                .ok_or_else(|| UsageError::Invalid(format!("{name} is required for hourly usage.")))?;
            DateTime::parse_from_rfc3339(text)
                .map(|d| d.timestamp_millis())
                .map_err(|_| UsageError::Invalid(format!("{name} must be an RFC 3339 timestamp.")))
        };
        let since_ms = parse(&input.since_time, "sinceTime")?;
        let until_ms = parse(&input.until_time, "untilTime")?;
        if until_ms <= since_ms || until_ms - since_ms > MAX_HOURLY_WINDOW_MS {
            return Err(invalid("Hourly usage needs a window of up to 24 hours."));
        }
        Ok(Self {
            resolution,
            since_time_ms: Some(since_ms),
            until_time_ms: Some(until_ms),
            window_start_ms: since_ms - MTIME_SLACK_MS,
        })
    }
}

#[cfg(test)]
#[path = "service_test.rs"]
mod tests;
