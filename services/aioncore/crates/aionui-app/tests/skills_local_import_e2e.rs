//! "Import your skills" through the full router: auth, the runtime-token
//! default-deny allow-list, CSRF, the host-owner rule, and linking.
//!
//! `HOME` points at a temp home laid out like the real tool folders, so the
//! owner's scan reads fixtures and never the real machine.

mod common;

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use aionui_ai_agent::{RuntimeTokenScope, TEAM_RUNTIME_TOKEN_SESSION_GENERATION};
use aionui_app::{AppConfig, AppServices, create_router};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;

use common::{get_request, get_with_token, json_with_token, setup_and_login};

const PASSWORD: &str = "skills-local-e2e-pw";

fn fixture_home() -> &'static PathBuf {
    static HOME: OnceLock<PathBuf> = OnceLock::new();
    HOME.get_or_init(|| {
        let root = std::fs::canonicalize(std::env::temp_dir())
            .unwrap()
            .join(format!("skills-local-e2e-{}", std::process::id()));
        for (dir, name) in [
            (".claude/skills/alpha", "alpha"),
            (".codex/skills/beta", "beta"),
            (".hermes/skills/productivity/pdf", "pdf"),
        ] {
            let path = root.join(dir);
            std::fs::create_dir_all(&path).unwrap();
            std::fs::write(
                path.join("SKILL.md"),
                format!("---\nname: {name}\ndescription: about {name}\n---\nbody\n"),
            )
            .unwrap();
        }
        // SAFETY: set once, before any app in this binary reads it.
        unsafe { std::env::set_var("HOME", &root) };
        root
    })
}

async fn build(data_dir: &Path) -> (axum::Router, AppServices) {
    fixture_home();
    let db = aionui_db::init_database_memory().await.unwrap();
    let config = AppConfig {
        data_dir: data_dir.to_path_buf(),
        work_dir: data_dir.to_path_buf(),
        ..Default::default()
    };
    let services = AppServices::from_config(db, &config).await.unwrap();
    let router = create_router(&services).await.expect("build router");
    (router, services)
}

async fn send(app: &axum::Router, request: Request<Body>) -> (StatusCode, Value) {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX).await.unwrap();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

fn import_body() -> Value {
    let home = fixture_home();
    json!({"skills": [
        {"sourceTool": "claude", "path": home.join(".claude/skills/alpha")},
        {"sourceTool": "codex", "path": home.join(".codex/skills/beta")},
        {"sourceTool": "hermes", "path": home.join(".hermes/skills/productivity/pdf")},
    ]})
}

#[tokio::test]
async fn signed_out_requests_are_refused() {
    let dir = tempfile::tempdir().unwrap();
    let (app, services) = build(dir.path()).await;
    let (status, _) = send(&app, get_request("/api/skills/onboarding-scan")).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    services.database.close().await;
}

#[tokio::test]
async fn only_the_host_owner_may_scan_or_link() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (_owner_token, _) = setup_and_login(&mut app, &services, "admin", PASSWORD).await;
    let (bob, bob_csrf) = setup_and_login(&mut app, &services, "bob", PASSWORD).await;

    let (status, body) = send(&app, get_with_token("/api/skills/onboarding-scan", &bob)).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "SKILLS_OWNER_ONLY");
    let (status, body) = send(
        &app,
        json_with_token("POST", "/api/skills/import-local", import_body(), &bob, &bob_csrf),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "SKILLS_OWNER_ONLY");

    // Nothing was linked.
    let (_, list) = send(&app, get_with_token("/api/skills", &bob)).await;
    assert!(
        list["data"]
            .as_array()
            .unwrap()
            .iter()
            .all(|s| s["source_tool"].is_null())
    );
    services.database.close().await;
}

#[tokio::test]
async fn a_conversation_runtime_token_is_refused_by_default() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (_token, _) = setup_and_login(&mut app, &services, "admin", PASSWORD).await;

    // An agent running inside Uriel acts as the owner but is not a human
    // session. These routes are not on the helper allow-list, so the central
    // auth middleware refuses the token before the handler runs.
    let issue = services.runtime_token_service.issue(
        "system_default_user",
        "conv-skills",
        TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
        [RuntimeTokenScope::ConversationHelper],
    );
    let runtime = |method: &str, uri: &str, body: Body| {
        Request::builder()
            .method(method)
            .uri(uri)
            .header("content-type", "application/json")
            .header("x-aionui-runtime-token", &issue.token)
            .header("x-aionui-user-id", "system_default_user")
            .header("x-aionui-conversation-id", "conv-skills")
            .body(body)
            .unwrap()
    };
    let (status, body) = send(&app, runtime("GET", "/api/skills/onboarding-scan", Body::empty())).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "RUNTIME_TOKEN_ROUTE_FORBIDDEN");
    let payload = serde_json::to_vec(&import_body()).unwrap();
    let (status, body) = send(&app, runtime("POST", "/api/skills/import-local", Body::from(payload))).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "RUNTIME_TOKEN_ROUTE_FORBIDDEN");
    services.database.close().await;
}

#[tokio::test]
async fn the_owner_scans_links_and_switches_a_skill_off() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", PASSWORD).await;

    let (status, body) = send(&app, get_with_token("/api/skills/onboarding-scan", &token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let sources = body["data"]["sources"].as_array().unwrap();
    let found = |label: &str| -> Vec<String> {
        sources
            .iter()
            .find(|s| s["label"] == label)
            .map(|s| {
                s["skills"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|k| k["name"].as_str().unwrap().to_owned())
                    .collect()
            })
            .unwrap_or_default()
    };
    assert_eq!(found("Claude"), ["alpha"]);
    assert_eq!(found("Codex"), ["beta"]);
    assert_eq!(found("Hermes"), ["pdf"]);

    let (status, body) = send(
        &app,
        json_with_token("POST", "/api/skills/import-local", import_body(), &token, &csrf),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["imported"].as_array().unwrap().len(), 3);
    assert!(body["data"]["failed"].as_array().unwrap().is_empty());

    let (_, list) = send(&app, get_with_token("/api/skills", &token)).await;
    let items = list["data"].as_array().unwrap();
    let pdf = items
        .iter()
        .find(|s| s["name"] == "pdf")
        .expect("pdf is in the library");
    assert_eq!(pdf["source_tool"], "hermes");
    assert_eq!(pdf["enabled_for_all"], true);
    assert_eq!(pdf["missing"], false);

    // A second scan reports them as imported.
    let (_, body) = send(&app, get_with_token("/api/skills/onboarding-scan", &token)).await;
    let claude = body["data"]["sources"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["label"] == "Claude")
        .unwrap()
        .clone();
    assert_eq!(claude["skills"][0]["importStatus"], "imported");

    // The dashboard's switch.
    let (status, _) = send(
        &app,
        json_with_token(
            "PUT",
            "/api/skills/pdf/enabled-for-all",
            json!({"enabled": false}),
            &token,
            &csrf,
        ),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (_, list) = send(&app, get_with_token("/api/skills", &token)).await;
    let pdf = list["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["name"] == "pdf")
        .unwrap()
        .clone();
    assert_eq!(pdf["enabled_for_all"], false);
    services.database.close().await;
}
