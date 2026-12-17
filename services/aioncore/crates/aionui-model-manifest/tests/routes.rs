use std::sync::Arc;

use aionui_model_manifest::{
    CliVersionSource, ManifestStore, ModelManifestRouterState, ModelManifestService, model_manifest_routes,
};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tempfile::tempdir;
use tower::ServiceExt;

struct Fixed(&'static str);

#[async_trait::async_trait]
impl CliVersionSource for Fixed {
    async fn installed_version(&self, _driver: &str) -> Option<String> {
        Some(self.0.to_string())
    }
}

fn app(dir: &std::path::Path) -> axum::Router {
    let store = Arc::new(ManifestStore::new(dir.join("cache.json"), dir.join("settings.json")));
    model_manifest_routes(ModelManifestRouterState {
        service: Arc::new(ModelManifestService::new(store, Arc::new(Fixed("0.152.0")))),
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
async fn status_is_bundled_with_remote_off_and_annotate_returns_needs_newer_cli_hints() {
    let dir = tempdir().unwrap();
    let app = app(dir.path());
    let (status, body) = call(&app, "GET", "/api/model-manifest", json!({})).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["source"], "bundled");
    assert_eq!(body["data"]["remoteUrl"], Value::Null);

    let (status, body) = call(
        &app,
        "POST",
        "/api/model-manifest/annotate",
        json!({"driver": "codex", "models": [{"slug": "gpt-6-astra"}]}),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let slugs: Vec<_> = body["data"]["updateRequiredModels"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["slug"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(slugs, vec!["gpt-6.1-sol", "gpt-6-luna"]);
    assert_eq!(body["data"]["installedVersion"], "0.152.0");
}

#[tokio::test]
async fn bad_driver_and_bad_url_are_400s_with_specific_messages() {
    let dir = tempdir().unwrap();
    let app = app(dir.path());
    let (status, body) = call(
        &app,
        "POST",
        "/api/model-manifest/annotate",
        json!({"driver": "gemini", "models": []}),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(
        body.to_string()
            .contains("Unsupported driver gemini. Use claudeAgent or codex."),
        "{body}"
    );

    let (status, body) = call(
        &app,
        "PUT",
        "/api/model-manifest/remote-url",
        json!({"remoteUrl": "ftp://x/y.json"}),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(body.to_string().contains("must start with https://"), "{body}");
}

#[tokio::test]
async fn the_remote_url_can_be_set_and_cleared() {
    let dir = tempdir().unwrap();
    let app = app(dir.path());
    let (status, body) = call(
        &app,
        "PUT",
        "/api/model-manifest/remote-url",
        json!({"remoteUrl": "https://example.com/model-manifest.json"}),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["remoteUrl"], "https://example.com/model-manifest.json");
    let (_, body) = call(
        &app,
        "PUT",
        "/api/model-manifest/remote-url",
        json!({"remoteUrl": null}),
    )
    .await;
    assert_eq!(body["data"]["remoteUrl"], Value::Null);
}
