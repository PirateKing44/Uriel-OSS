//! Host integration switches (`/api/integrations`) through the full router:
//! auth (including the runtime-token allow-list), CSRF, the host-owner rule, persistence, the
//! `integrations.settingsChanged` push, and enforcement on the Grok Bot and
//! Hermes routes at runtime.

mod common;

use std::path::Path;
use std::sync::Once;

use aionui_ai_agent::{RuntimeTokenScope, TEAM_RUNTIME_TOKEN_SESSION_GENERATION};
use aionui_app::{AppConfig, AppServices, create_router};
use aionui_realtime::WsOutbound;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;

use common::{extract_csrf_token, get_request, get_with_token, json_with_token, setup_and_login};

const PASSWORD: &str = "integrations-e2e-pw";

/// Point both integrations at empty temp homes for this whole test binary, so
/// switching them on never reads, probes or quits the real Grok Bot app or
/// Hermes gateways of whoever runs the tests.
fn isolate_integrations() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let root = std::env::temp_dir().join(format!("integrations-e2e-{}", std::process::id()));
        let store = root.join("grokbot/sand-client-persistence");
        let hermes = root.join("hermes");
        std::fs::create_dir_all(&store).unwrap();
        std::fs::create_dir_all(&hermes).unwrap();
        // SAFETY: set once, before any app in this binary reads them.
        unsafe {
            std::env::set_var("AION_GROKBOT_STORE_DIR", &store);
            std::env::set_var("AION_HERMES_HOME", &hermes);
            std::env::remove_var("AION_HERMES_MODE");
        }
    });
}

async fn build(data_dir: &Path) -> (axum::Router, AppServices) {
    isolate_integrations();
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

/// Signed in as the host owner (`admin`, the seeded system user).
async fn owner(app: &mut axum::Router, services: &AppServices) -> (String, String) {
    setup_and_login(app, services, "admin", PASSWORD).await
}

async fn send(app: &axum::Router, request: Request<Body>) -> (StatusCode, Value) {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX).await.unwrap();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

async fn put_settings(app: &axum::Router, body: Value, token: &str, csrf: &str) -> (StatusCode, Value) {
    send(app, json_with_token("PUT", "/api/integrations", body, token, csrf)).await
}

async fn get_settings(app: &axum::Router, token: &str) -> Value {
    let (status, body) = send(app, get_with_token("/api/integrations", token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body["data"].clone()
}

/// Every Grok Bot route, with a method and a concrete path.
const GROKBOT_ROUTES: &[(&str, &str)] = &[
    ("GET", "/api/grokbot/status"),
    ("GET", "/api/grokbot/roster"),
    ("POST", "/api/grokbot/agents"),
    ("GET", "/api/grokbot/agents/a1/transcript"),
    ("POST", "/api/grokbot/agents/a1/message"),
    ("POST", "/api/grokbot/agents/a1/read"),
    ("POST", "/api/grokbot/agents/a1/messages/e1/reaction"),
    ("GET", "/api/grokbot/agents/a1/messages/e1/files/0"),
    ("POST", "/api/grokbot/control/enable"),
    ("POST", "/api/grokbot/control/open-window"),
];

const THREAD: &str = "/api/hermes/agents/default/threads/20261119_102103_345103bc";

fn hermes_routes() -> Vec<(&'static str, String)> {
    vec![
        ("GET", "/api/hermes/activity".into()),
        ("POST", "/api/hermes/agents/default/start".into()),
        ("GET", "/api/hermes/agents/default/commands".into()),
        ("GET", "/api/hermes/agents/default/threads".into()),
        ("POST", "/api/hermes/agents/default/threads".into()),
        ("POST", "/api/hermes/agents/default/attachments".into()),
        ("GET", format!("{THREAD}/transcript")),
        ("POST", format!("{THREAD}/message")),
        ("POST", format!("{THREAD}/seen")),
        ("GET", format!("{THREAD}/handoff")),
    ]
}

fn request(method: &str, uri: &str, token: &str, csrf: &str) -> Request<Body> {
    if method == "GET" {
        get_with_token(uri, token)
    } else {
        json_with_token(method, uri, json!({}), token, csrf)
    }
}

#[tokio::test]
async fn unauthenticated_requests_are_refused() {
    let dir = tempfile::tempdir().unwrap();
    let (app, services) = build(dir.path()).await;

    let (status, _) = send(&app, get_request("/api/integrations")).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    // A PUT with a valid CSRF pair but no session reaches auth, which refuses it.
    let resp = app.clone().oneshot(get_request("/api/auth/status")).await.unwrap();
    let csrf = extract_csrf_token(&resp).unwrap();
    let put = Request::builder()
        .method("PUT")
        .uri("/api/integrations")
        .header("content-type", "application/json")
        .header("x-csrf-token", &csrf)
        .header("cookie", format!("aionui-csrf-token={csrf}"))
        .body(Body::from(r#"{"grokBotEnabled":true}"#))
        .unwrap();
    let (status, _) = send(&app, put).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    for uri in ["/api/grokbot/status", "/api/hermes/status"] {
        let (status, _) = send(&app, get_request(uri)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{uri}");
    }
    assert!(!dir.path().join("integrations/settings.json").exists());
    services.database.close().await;
}

#[tokio::test]
async fn off_by_default_and_a_put_persists_a_partial_update() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (token, csrf) = owner(&mut app, &services).await;

    assert_eq!(
        get_settings(&app, &token).await,
        json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": true})
    );

    let (status, body) = put_settings(&app, json!({"hermesEnabled": true}), &token, &csrf).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["data"],
        json!({"grokBotEnabled": false, "hermesEnabled": true, "isOwner": true})
    );
    assert_eq!(
        get_settings(&app, &token).await,
        json!({"grokBotEnabled": false, "hermesEnabled": true, "isOwner": true})
    );

    let saved: Value =
        serde_json::from_slice(&std::fs::read(dir.path().join("integrations/settings.json")).unwrap()).unwrap();
    assert_eq!(saved, json!({"grokBotEnabled": false, "hermesEnabled": true}));
    services.database.close().await;

    // A restarted host reads the saved switches back.
    let (mut app, services) = build(dir.path()).await;
    let (token, _) = owner(&mut app, &services).await;
    assert_eq!(get_settings(&app, &token).await["hermesEnabled"], true);
    services.database.close().await;
}

#[tokio::test]
async fn a_put_needs_csrf_a_human_session_and_a_valid_body() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (token, csrf) = owner(&mut app, &services).await;

    // No CSRF header.
    let put = Request::builder()
        .method("PUT")
        .uri("/api/integrations")
        .header("content-type", "application/json")
        .header("authorization", format!("Bearer {token}"))
        .header("cookie", format!("aionui-csrf-token={csrf}"))
        .body(Body::from(r#"{"grokBotEnabled":true}"#))
        .unwrap();
    let (status, body) = send(&app, put).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "CSRF_INVALID");

    // A mismatched CSRF header.
    let (status, body) = put_settings(&app, json!({"grokBotEnabled": true}), &token, "").await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "CSRF_INVALID");

    // A conversation runtime token acts as the user but is not a human session.
    // `/api/integrations` is not on the runtime-token helper allow-list (no
    // bundled helper CLI calls it), so the central auth middleware refuses the
    // token on both methods before the route's own human-only check runs.
    let issue = services.runtime_token_service.issue(
        "system_default_user",
        "conv-integrations",
        TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
        [RuntimeTokenScope::ConversationHelper],
    );
    let runtime = |method: &str, body: Body| {
        Request::builder()
            .method(method)
            .uri("/api/integrations")
            .header("content-type", "application/json")
            .header("x-aionui-runtime-token", &issue.token)
            .header("x-aionui-user-id", "system_default_user")
            .header("x-aionui-conversation-id", "conv-integrations")
            .body(body)
            .unwrap()
    };
    let (status, body) = send(&app, runtime("PUT", Body::from(r#"{"grokBotEnabled":true}"#))).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "RUNTIME_TOKEN_ROUTE_FORBIDDEN");
    let (status, body) = send(&app, runtime("GET", Body::empty())).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "RUNTIME_TOKEN_ROUTE_FORBIDDEN");

    let (status, body) = put_settings(&app, json!({"grokBotEnabled": "yes"}), &token, &csrf).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["code"], "INTEGRATIONS_INVALID_INPUT");

    assert_eq!(
        get_settings(&app, &token).await,
        json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": true}),
        "no refused request changed anything"
    );
    services.database.close().await;
}

#[tokio::test]
async fn switches_gate_grokbot_and_hermes_routes_at_runtime() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (token, csrf) = owner(&mut app, &services).await;

    // Off (the default): every Grok Bot route is refused, Hermes answers as `Off`.
    for (method, uri) in GROKBOT_ROUTES {
        let (status, body) = send(&app, request(method, uri, &token, &csrf)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "GROKBOT_DISABLED", "{method} {uri}");
    }
    for (method, uri) in hermes_routes() {
        let (status, body) = send(&app, request(method, &uri, &token, &csrf)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "HERMES_DISABLED", "{method} {uri}");
    }
    let (status, body) = send(&app, get_with_token("/api/hermes/status", &token)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["mode"], "off");

    // On: both work again, without a restart.
    let (status, _) = put_settings(
        &app,
        json!({"grokBotEnabled": true, "hermesEnabled": true}),
        &token,
        &csrf,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = send(&app, get_with_token("/api/grokbot/status", &token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["pushEvents"], true, "the watcher runs");
    let (status, body) = send(&app, get_with_token("/api/hermes/status", &token)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["mode"], "full", "AION_HERMES_MODE applies when on");
    let (status, body) = send(&app, get_with_token("/api/hermes/activity", &token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    // Off again: refused again.
    let (status, _) = put_settings(&app, json!({"grokBotEnabled": false}), &token, &csrf).await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = send(&app, get_with_token("/api/grokbot/status", &token)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "GROKBOT_DISABLED");
    let (status, _) = send(&app, get_with_token("/api/hermes/activity", &token)).await;
    assert_eq!(status, StatusCode::OK, "Hermes is still on");
    services.database.close().await;
}

#[tokio::test]
async fn the_grokbot_mirror_is_the_host_owners_alone() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (owner_token, csrf) = owner(&mut app, &services).await;
    let (other_token, other_csrf) = setup_and_login(&mut app, &services, "bob", PASSWORD).await;

    let (status, _) = put_settings(&app, json!({"grokBotEnabled": true}), &owner_token, &csrf).await;
    assert_eq!(status, StatusCode::OK);

    for (method, uri) in GROKBOT_ROUTES {
        let (status, body) = send(&app, request(method, uri, &other_token, &other_csrf)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "GROKBOT_OWNER_ONLY", "{method} {uri}");
    }
    let (status, body) = send(&app, get_with_token("/api/grokbot/status", &owner_token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    services.database.close().await;
}

#[tokio::test]
async fn only_the_host_owner_flips_the_switches_or_uses_hermes() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (owner_token, csrf) = owner(&mut app, &services).await;
    let (other_token, other_csrf) = setup_and_login(&mut app, &services, "bob", PASSWORD).await;

    // Anyone signed in may read the switches; `isOwner` tells clients to hide the tabs.
    assert_eq!(
        get_settings(&app, &other_token).await,
        json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": false})
    );
    let (status, body) = put_settings(
        &app,
        json!({"grokBotEnabled": true, "hermesEnabled": true}),
        &other_token,
        &other_csrf,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["code"], "INTEGRATIONS_OWNER_ONLY");
    assert_eq!(
        get_settings(&app, &owner_token).await,
        json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": true}),
        "the refused update changed nothing"
    );
    assert!(!dir.path().join("integrations/settings.json").exists());

    let (status, _) = put_settings(&app, json!({"hermesEnabled": true}), &owner_token, &csrf).await;
    assert_eq!(status, StatusCode::OK);
    let mut every_hermes_route = hermes_routes();
    every_hermes_route.push(("GET", "/api/hermes/status".into()));
    for (method, uri) in every_hermes_route {
        let (status, body) = send(&app, request(method, &uri, &other_token, &other_csrf)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "HERMES_OWNER_ONLY", "{method} {uri}");
    }
    let (status, body) = send(&app, get_with_token("/api/hermes/status", &owner_token)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    services.database.close().await;
}

#[tokio::test]
async fn a_change_is_pushed_to_every_signed_in_user() {
    let dir = tempfile::tempdir().unwrap();
    let (mut app, services) = build(dir.path()).await;
    let (token, csrf) = owner(&mut app, &services).await;

    let (owner_tx, mut owner_rx) = tokio::sync::mpsc::channel(16);
    services
        .ws_manager
        .add_client_for_user("system_default_user".into(), "t1".into(), owner_tx);
    let (other_tx, mut other_rx) = tokio::sync::mpsc::channel(16);
    services
        .ws_manager
        .add_client_for_user("someone-else".into(), "t2".into(), other_tx);

    let (status, _) = put_settings(&app, json!({"grokBotEnabled": true}), &token, &csrf).await;
    assert_eq!(status, StatusCode::OK);

    for rx in [&mut owner_rx, &mut other_rx] {
        let frame = next_settings_frame(rx).await;
        assert_eq!(frame["name"], "integrations.settingsChanged");
        assert_eq!(frame["data"], json!({"grokBotEnabled": true, "hermesEnabled": false}));
    }

    // Nothing changes, nothing is pushed.
    let (status, _) = put_settings(&app, json!({"grokBotEnabled": true}), &token, &csrf).await;
    assert_eq!(status, StatusCode::OK);
    let quiet = tokio::time::timeout(std::time::Duration::from_millis(300), async {
        loop {
            if let Some(WsOutbound::Text(text)) = owner_rx.recv().await
                && text.contains("integrations.settingsChanged")
            {
                return;
            }
        }
    })
    .await;
    assert!(quiet.is_err(), "a no-op update pushes nothing");
    services.database.close().await;
}

/// The next `integrations.settingsChanged` frame on a socket, skipping others.
async fn next_settings_frame(rx: &mut tokio::sync::mpsc::Receiver<WsOutbound>) -> Value {
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            let Some(WsOutbound::Text(text)) = rx.recv().await else {
                continue;
            };
            let frame: Value = serde_json::from_str(&text).unwrap();
            if frame["name"] == "integrations.settingsChanged" {
                return frame;
            }
        }
    })
    .await
    .expect("the settings event reaches the socket")
}
