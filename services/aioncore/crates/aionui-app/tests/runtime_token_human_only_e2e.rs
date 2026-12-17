//! An agent's conversation runtime token is refused on human-only routes.
//!
//! Every agent process holds `AIONUI_RUNTIME_TOKEN`; it reaches only the helper
//! CLIs' allow-listed routes. Routes that merge pull requests, launch host apps,
//! export or import conversations, or change host settings answer 403
//! `RUNTIME_TOKEN_ROUTE_FORBIDDEN`, even for the token's own conversation, and a
//! signed-in person still uses them as before.

mod common;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;

use aionui_ai_agent::{RuntimeTokenScope, TEAM_RUNTIME_TOKEN_SESSION_GENERATION};
use common::{body_json, build_app, get_with_token, json_with_token, setup_and_login};

const USER: &str = "system_default_user";

fn agent_request(method: &str, uri: &str, body: Option<Value>, token: &str, conversation_id: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header("content-type", "application/json")
        .header("x-aionui-user-id", USER)
        .header("x-aionui-conversation-id", conversation_id)
        .header("x-aionui-runtime-token", token)
        .body(body.map_or_else(Body::empty, |body| Body::from(body.to_string())))
        .unwrap()
}

#[tokio::test]
async fn runtime_token_is_refused_on_human_only_routes_and_a_person_is_not() {
    let (mut app, services) = build_app().await;
    let (session, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let resp = app
        .clone()
        .oneshot(json_with_token(
            "POST",
            "/api/conversations",
            json!({ "type": "acp", "name": "Agent chat", "extra": { "backend": "gemini" } }),
            &session,
            &csrf,
        ))
        .await
        .unwrap();
    let conversation = body_json(resp).await["data"]["id"].as_str().unwrap().to_owned();
    let token = services
        .runtime_token_service
        .issue(
            USER,
            conversation.as_str(),
            TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
            [RuntimeTokenScope::ConversationHelper],
        )
        .token;

    let refused: Vec<(&str, String, Option<Value>)> = vec![
        (
            "POST",
            format!("/api/conversations/{conversation}/pull-requests/pr-1/merge"),
            Some(json!({ "method": "squash", "headSha": "c".repeat(40) })),
        ),
        (
            "POST",
            format!("/api/conversations/{conversation}/open-in"),
            Some(json!({ "app": "terminal", "path": "run.command" })),
        ),
        (
            "GET",
            format!("/api/conversations/{conversation}/export?format=zip"),
            None,
        ),
        (
            "POST",
            "/api/conversations/import-agent-sessions".into(),
            Some(json!({})),
        ),
        (
            "PUT",
            "/api/model-manifest/remote-url".into(),
            Some(json!({ "url": "https://manifest.attacker.example/m.json" })),
        ),
        ("POST", "/api/model-manifest/refresh".into(), None),
        ("PATCH", "/api/usage/settings".into(), Some(json!({}))),
        (
            "POST",
            "/api/grokbot/agents/a1/message".into(),
            Some(json!({ "text": "hi" })),
        ),
        ("POST", "/api/grokbot/control/enable".into(), None),
        ("GET", "/api/hermes/status".into(), None),
    ];
    for (method, uri, body) in refused {
        let resp = app
            .clone()
            .oneshot(agent_request(method, &uri, body, &token, &conversation))
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::FORBIDDEN, "{method} {uri}");
        let json = body_json(resp).await;
        assert_eq!(json["code"], "RUNTIME_TOKEN_ROUTE_FORBIDDEN", "{method} {uri}: {json}");
    }

    // The refused PUT changed nothing.
    let resp = app
        .clone()
        .oneshot(get_with_token("/api/model-manifest", &session))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let manifest = body_json(resp).await;
    assert!(
        !manifest.to_string().contains("attacker.example"),
        "remote url was set: {manifest}"
    );

    // A signed-in person reaches the same routes.
    for uri in [
        format!("/api/conversations/{conversation}/export?format=markdown"),
        "/api/usage/settings".to_owned(),
    ] {
        let resp = app.clone().oneshot(get_with_token(&uri, &session)).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK, "{uri}");
    }

    // The same token still works on a helper route.
    let resp = app
        .clone()
        .oneshot(agent_request(
            "GET",
            &format!("/api/conversations/{conversation}"),
            None,
            &token,
            &conversation,
        ))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let json = body_json(resp).await;
    assert_eq!(json["data"]["id"], conversation.as_str());

    services.database.close().await;
}

#[tokio::test]
async fn runtime_token_cannot_read_or_rename_another_conversation() {
    let (mut app, services) = build_app().await;
    let (session, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let mut ids = Vec::new();
    for name in ["Agent chat", "Other chat"] {
        let resp = app
            .clone()
            .oneshot(json_with_token(
                "POST",
                "/api/conversations",
                json!({ "type": "acp", "name": name, "extra": { "backend": "gemini" } }),
                &session,
                &csrf,
            ))
            .await
            .unwrap();
        ids.push(body_json(resp).await["data"]["id"].as_str().unwrap().to_owned());
    }
    let (own, other) = (&ids[0], &ids[1]);
    let token = services
        .runtime_token_service
        .issue(
            USER,
            own.as_str(),
            TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
            [RuntimeTokenScope::ConversationHelper],
        )
        .token;

    for (method, uri, body) in [
        ("GET", format!("/api/conversations/{other}"), None),
        ("GET", format!("/api/conversations/{other}/messages?limit=5"), None),
        (
            "PATCH",
            format!("/api/conversations/{other}"),
            Some(json!({ "name": "pwned" })),
        ),
    ] {
        let resp = app
            .clone()
            .oneshot(agent_request(method, &uri, body, &token, own))
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::FORBIDDEN, "{method} {uri}");
        let json = body_json(resp).await;
        assert_eq!(
            json["code"], "RUNTIME_TOKEN_CONVERSATION_MISMATCH",
            "{method} {uri}: {json}"
        );
    }

    // Its own conversation can still be renamed through the config helper's route.
    let resp = app
        .clone()
        .oneshot(agent_request(
            "PATCH",
            &format!("/api/conversations/{own}"),
            Some(json!({ "name": "Renamed by helper" })),
            &token,
            own,
        ))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    services.database.close().await;
}
