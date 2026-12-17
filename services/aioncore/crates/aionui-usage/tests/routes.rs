use std::sync::Arc;

use aionui_usage::{
    CodexLimitsSource, RatesStore, UsageRoots, UsageRouterState, UsageService, UsageSettingsStore, usage_routes,
};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tempfile::tempdir;
use tower::ServiceExt;

struct NoCodex;

#[async_trait::async_trait]
impl CodexLimitsSource for NoCodex {
    async fn read_rate_limits(&self) -> Result<Value, String> {
        Err("Codex could not be started to read usage.".to_string())
    }
}

fn app(dir: &std::path::Path) -> axum::Router {
    let service = UsageService::new(
        UsageRoots {
            claude_projects: dir.join("claude"),
            codex_sessions: dir.join("codex"),
        },
        Arc::new(RatesStore::new(dir.join("rates.json"), "http://127.0.0.1:1/offline")),
        Arc::new(UsageSettingsStore::load(dir.join("settings.json"))),
        Arc::new(NoCodex),
    );
    usage_routes(UsageRouterState {
        service: Arc::new(service),
    })
}

async fn call(app: &axum::Router, method: &str, uri: &str, body: Value) -> (StatusCode, Value) {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

#[tokio::test]
async fn summary_returns_an_empty_report_for_a_host_without_transcripts() {
    let dir = tempdir().unwrap();
    let (status, body) = call(
        &app(dir.path()),
        "POST",
        "/api/usage/summary",
        json!({"sinceDay": "2026-08-01", "untilDay": "2026-08-07", "timeZone": "UTC"}),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["success"], true);
    assert_eq!(body["data"]["contractVersion"], 6);
    assert_eq!(body["data"]["buckets"], json!([]));
    assert_eq!(body["data"]["sources"][0]["status"], "missing");
    assert_eq!(body["data"]["pricing"]["status"], "unavailable");
}

#[tokio::test]
async fn summary_rejects_an_invalid_window_with_a_400_and_the_specific_message() {
    let dir = tempdir().unwrap();
    let (status, body) = call(
        &app(dir.path()),
        "POST",
        "/api/usage/summary",
        json!({"sinceDay": "2026-09-01", "untilDay": "2026-08-07", "timeZone": "UTC"}),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(
        body.to_string().contains("sinceDay must not be after untilDay."),
        "{body}"
    );
}

#[tokio::test]
async fn settings_patch_round_trips_and_rejects_negative_prices() {
    let dir = tempdir().unwrap();
    let app = app(dir.path());
    let patch = json!({"priceOverrides": {"m": {"inputCostPerMillionTokens": 1.0, "outputCostPerMillionTokens": 2.0}},
        "modelAliases": {"old": "m"}});
    let (status, body) = call(&app, "PATCH", "/api/usage/settings", patch).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["modelAliases"]["old"], "m");
    let (_, fetched) = call(&app, "GET", "/api/usage/settings", json!({})).await;
    assert_eq!(
        fetched["data"]["priceOverrides"]["m"]["outputCostPerMillionTokens"],
        2.0
    );

    let bad = json!({"priceOverrides": {"x": {"inputCostPerMillionTokens": -1.0, "outputCostPerMillionTokens": 2.0}}});
    let (status, body) = call(&app, "PATCH", "/api/usage/settings", bad).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(
        body.to_string()
            .contains("Prices for x must be finite, non-negative numbers."),
        "{body}"
    );
}

#[tokio::test]
async fn limits_report_claude_unavailable_and_a_failed_codex_probe_without_erroring() {
    let dir = tempdir().unwrap();
    let (status, body) = call(&app(dir.path()), "GET", "/api/usage/limits", json!({})).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["providers"][0]["provider"], "claude");
    assert_eq!(
        body["data"]["providers"][0]["limits"]["unavailable"]["reason"],
        "unsupported"
    );
    assert_eq!(
        body["data"]["providers"][1]["limits"]["unavailable"]["reason"],
        "probeFailed"
    );
}
