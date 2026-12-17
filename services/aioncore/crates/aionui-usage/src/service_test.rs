use std::fs;

use aionui_api_types::{UsageCostSource, UsagePricingStatus};
use serde_json::{Value, json};
use tempfile::{TempDir, tempdir};

use super::*;

struct FakeLimits(Result<Value, String>);

#[async_trait::async_trait]
impl CodexLimitsSource for FakeLimits {
    async fn read_rate_limits(&self) -> Result<Value, String> {
        self.0.clone()
    }
}

struct Fixture {
    _dir: TempDir,
    claude: PathBuf,
    codex: PathBuf,
    service: UsageService,
}

fn fixture(limits: Result<Value, String>) -> Fixture {
    let dir = tempdir().unwrap();
    let claude = dir.path().join("claude/projects");
    let codex = dir.path().join("codex/sessions");
    // A cached price table keeps the test offline and deterministic.
    let rates_path = dir.path().join("rates.json");
    let cache = json!({"fetchedAtMs": Utc::now().timestamp_millis(), "document": {
        "claude-opus-4-1": {"input_cost_per_token": 1e-5, "output_cost_per_token": 5e-5,
            "cache_read_input_token_cost": 1e-6, "cache_creation_input_token_cost": 1.25e-5},
        "gpt-6": {"input_cost_per_token": 2e-6, "output_cost_per_token": 1e-5, "cache_read_input_token_cost": 2e-7}
    }});
    fs::write(&rates_path, serde_json::to_vec(&cache).unwrap()).unwrap();
    let service = UsageService::new(
        UsageRoots {
            claude_projects: claude.clone(),
            codex_sessions: codex.clone(),
        },
        Arc::new(RatesStore::new(rates_path, "http://127.0.0.1:1/offline")),
        Arc::new(UsageSettingsStore::load(dir.path().join("settings.json"))),
        Arc::new(FakeLimits(limits)),
    );
    Fixture {
        _dir: dir,
        claude,
        codex,
        service,
    }
}

fn input() -> UsageSummaryInput {
    UsageSummaryInput {
        since_day: "2026-08-01".to_string(),
        until_day: "2026-08-31".to_string(),
        time_zone: "UTC".to_string(),
        resolution: None,
        since_time: None,
        until_time: None,
        model_filter: None,
    }
}

fn claude_block(message_id: &str, output: u64) -> String {
    json!({"type": "assistant", "timestamp": "2026-08-07T04:05:13.944Z", "sessionId": "claude-1",
        "requestId": "req", "message": {"id": message_id, "model": "claude-opus-4-1",
        "usage": {"input_tokens": 100, "cache_read_input_tokens": 1000, "output_tokens": output}}})
    .to_string()
}

fn codex_rollout(session: &str) -> String {
    let usage = json!({"input_tokens": 1000, "cached_input_tokens": 400, "cache_write_input_tokens": 0,
        "output_tokens": 200, "reasoning_output_tokens": 50, "total_tokens": 1200});
    [
        json!({"type": "session_meta", "timestamp": "2026-08-07T05:00:00.000Z", "payload": {"id": session}}),
        json!({"type": "turn_context", "payload": {"model": "gpt-6"}}),
        json!({"type": "event_msg", "timestamp": "2026-08-07T05:00:10.000Z", "payload": {"type": "token_count",
            "info": {"last_token_usage": usage, "total_token_usage": usage}}}),
    ]
    .map(|v| v.to_string())
    .join("\n")
}

#[tokio::test]
async fn summarizes_claude_and_codex_usage_with_pricing_and_dedupe() {
    let f = fixture(Ok(json!({})));
    fs::create_dir_all(f.claude.join("proj")).unwrap();
    fs::create_dir_all(f.codex.join("2026/08/07")).unwrap();
    // Three content blocks of one message plus a second message.
    let body = [
        claude_block("m1", 40),
        claude_block("m1", 40),
        claude_block("m1", 40),
        claude_block("m2", 10),
    ]
    .join("\n");
    fs::write(f.claude.join("proj/a.jsonl"), body).unwrap();
    fs::write(f.codex.join("2026/08/07/rollout-1.jsonl"), codex_rollout("codex-1")).unwrap();

    let summary = f.service.summary(input()).await.unwrap();
    assert_eq!(summary.contract_version, 6);
    assert_eq!(summary.pricing.status, UsagePricingStatus::Cached);
    assert_eq!(summary.pricing.known_models, 2);

    let claude = summary
        .buckets
        .iter()
        .find(|b| b.provider == UsageProviderKind::Claude)
        .unwrap();
    assert_eq!(claude.day, "2026-08-07");
    assert_eq!(claude.records, 2);
    assert_eq!(claude.totals.output_tokens, 50);
    assert_eq!(claude.cost_source, UsageCostSource::ModelPriced);
    let expected = 2.0 * (100.0 * 1e-5 + 1000.0 * 1e-6) + 50.0 * 5e-5;
    assert!((claude.cost_usd - expected).abs() < 1e-9, "{}", claude.cost_usd);
    assert!((claude.cache_savings_usd - 2.0 * 1000.0 * (1e-5 - 1e-6)).abs() < 1e-9);

    let codex = summary
        .buckets
        .iter()
        .find(|b| b.provider == UsageProviderKind::Codex)
        .unwrap();
    assert_eq!(codex.totals.uncached_input_tokens, 600);
    assert_eq!(codex.totals.cached_input_tokens, 400);
    assert_eq!(codex.totals.reasoning_tokens, 50);
    assert_eq!(codex.sessions, 1);

    assert_eq!(summary.sources.len(), 2);
    assert!(
        summary
            .sources
            .iter()
            .all(|s| s.status == UsageSourceStatus::Ok && s.scanned_files == 1)
    );
}

#[tokio::test]
async fn missing_transcript_directories_are_reported_not_fatal() {
    let f = fixture(Ok(json!({})));
    let summary = f.service.summary(input()).await.unwrap();
    assert!(summary.buckets.is_empty());
    assert!(summary.sources.iter().all(|s| s.status == UsageSourceStatus::Missing));
    assert_eq!(
        summary.sources[0].message.as_deref(),
        Some("No transcript directory on this environment.")
    );
}

#[tokio::test]
async fn a_codex_rollout_copied_into_two_files_is_counted_once_but_repeats_within_a_file_stay() {
    let f = fixture(Ok(json!({})));
    fs::create_dir_all(&f.codex).unwrap();
    fs::write(f.codex.join("rollout-a.jsonl"), codex_rollout("dup")).unwrap();
    fs::write(f.codex.join("rollout-b.jsonl"), codex_rollout("dup")).unwrap();
    let summary = f.service.summary(input()).await.unwrap();
    let codex = summary
        .buckets
        .iter()
        .find(|b| b.provider == UsageProviderKind::Codex)
        .unwrap();
    assert_eq!(codex.records, 1);
}

#[tokio::test]
async fn grown_files_are_re_read_and_malformed_records_mark_the_source_partial() {
    let f = fixture(Ok(json!({})));
    fs::create_dir_all(&f.claude).unwrap();
    let path = f.claude.join("a.jsonl");
    fs::write(&path, claude_block("m1", 10)).unwrap();
    assert_eq!(f.service.summary(input()).await.unwrap().buckets[0].records, 1);
    fs::write(&path, format!("{}\n{}", claude_block("m1", 10), claude_block("m2", 10))).unwrap();
    assert_eq!(f.service.summary(input()).await.unwrap().buckets[0].records, 2);

    fs::create_dir_all(&f.codex).unwrap();
    let bad = json!({"type": "event_msg", "timestamp": "2026-08-07T05:00:10.000Z", "payload": {"type": "token_count",
        "info": {"last_token_usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 9}}}});
    let meta = json!({"type": "turn_context", "payload": {"model": "gpt-6"}});
    fs::write(f.codex.join("r.jsonl"), format!("{meta}\n{bad}")).unwrap();
    let summary = f.service.summary(input()).await.unwrap();
    let source = summary
        .sources
        .iter()
        .find(|s| s.fingerprint.provider == UsageProviderKind::Codex)
        .unwrap();
    assert_eq!(source.status, UsageSourceStatus::Partial);
    assert_eq!(source.malformed_records, 1);
    assert!(
        source
            .message
            .as_deref()
            .unwrap()
            .contains("1 malformed or inconsistent usage record(s)")
    );
}

#[tokio::test]
async fn custom_prices_and_aliases_apply_to_the_summary() {
    let f = fixture(Ok(json!({})));
    fs::create_dir_all(&f.claude).unwrap();
    fs::write(f.claude.join("a.jsonl"), claude_block("m1", 10)).unwrap();
    let patch: UsageSettingsPatch = serde_json::from_value(json!({
        "priceOverrides": {"my-model": {"inputCostPerMillionTokens": 1.0, "outputCostPerMillionTokens": 2.0}},
        "modelAliases": {"claude-opus-4-1": "my-model"}
    }))
    .unwrap();
    f.service.patch_settings(patch).await.unwrap();
    let summary = f.service.summary(input()).await.unwrap();
    assert_eq!(summary.buckets[0].model, "my-model");
    let expected = 100.0 * 1e-6 + 1000.0 * 1e-6 + 10.0 * 2e-6;
    assert!(
        (summary.buckets[0].cost_usd - expected).abs() < 1e-12,
        "{}",
        summary.buckets[0].cost_usd
    );
}

#[tokio::test]
async fn rejects_invalid_windows_with_specific_messages() {
    let f = fixture(Ok(json!({})));
    let mut bad = input();
    bad.since_day = "08/01/2026".to_string();
    assert_eq!(
        f.service.summary(bad).await.unwrap_err().to_string(),
        "sinceDay must be a YYYY-MM-DD date."
    );

    let mut reversed = input();
    reversed.since_day = "2026-09-01".to_string();
    assert_eq!(
        f.service.summary(reversed).await.unwrap_err().to_string(),
        "sinceDay must not be after untilDay."
    );

    let mut hourly = input();
    hourly.resolution = Some(UsageResolution::Hour);
    assert_eq!(
        f.service.summary(hourly.clone()).await.unwrap_err().to_string(),
        "sinceTime is required for hourly usage."
    );
    hourly.since_time = Some("2026-08-01T00:00:00Z".to_string());
    hourly.until_time = Some("2026-08-03T00:00:00Z".to_string());
    assert_eq!(
        f.service.summary(hourly).await.unwrap_err().to_string(),
        "Hourly usage needs a window of up to 24 hours."
    );
}

#[tokio::test]
async fn limits_report_codex_windows_and_mark_claude_unavailable() {
    let response = json!({"rateLimits": {"planType": "pro", "primary": {"usedPercent": 48, "windowDurationMins": 10080, "resetsAt": 1794380683}}});
    let limits = fixture(Ok(response)).service.limits().await;
    assert_eq!(limits.providers.len(), 2);
    assert!(limits.providers[0].limits.unavailable.is_some());
    assert_eq!(limits.providers[1].limits.windows[0].used_percent, 48.0);
    assert!(limits.providers[1].limits.unavailable.is_none());
}

#[tokio::test]
async fn a_failed_codex_probe_is_an_unavailable_state_with_its_message() {
    let limits = fixture(Err("Codex could not be started to read usage.".to_string()))
        .service
        .limits()
        .await;
    let codex = &limits.providers[1].limits;
    let unavailable = codex.unavailable.as_ref().unwrap();
    assert_eq!(unavailable.reason, ProviderUsageUnavailableReason::ProbeFailed);
    assert_eq!(
        unavailable.message.as_deref(),
        Some("Codex could not be started to read usage.")
    );
}
