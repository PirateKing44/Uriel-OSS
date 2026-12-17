//! The allow-list against the real router: every listed route takes the
//! runtime token, and the conversation-bound ones only for their own conversation.

use aionui_ai_agent::{RuntimeTokenScope, TEAM_RUNTIME_TOKEN_SESSION_GENERATION};
use axum::body::{Body, to_bytes};
use axum::http::{Method, Request, StatusCode};
use serde_json::Value;
use tower::ServiceExt;

use super::*;
use crate::config::AppConfig;
use crate::services::AppServices;

const USER: &str = "system_default_user";
const CONVERSATION: &str = "conv-helper-routes";

async fn app() -> (axum::Router, AppServices, String) {
    let db = aionui_db::init_database_memory().await.unwrap();
    let services = AppServices::from_config(db, &AppConfig::default()).await.unwrap();
    let router = crate::create_router(&services).await.expect("build router");
    sqlx::query(
        "INSERT INTO conversations (id, user_id, name, type, extra, status, created_at, updated_at)
         VALUES (?, ?, 'Helper Conversation', 'acp', '{}', 'pending', 1, 1)",
    )
    .bind(CONVERSATION)
    .bind(USER)
    .execute(services.database.pool())
    .await
    .unwrap();
    let token = services
        .runtime_token_service
        .issue(
            USER,
            CONVERSATION,
            TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
            [RuntimeTokenScope::ConversationHelper],
        )
        .token;
    (router, services, token)
}

/// Fill a route template: conversation parameters with `conversation`, every
/// other parameter with an id that does not exist.
fn concrete(route: &RuntimeRoute, conversation: &str) -> String {
    route
        .path()
        .split('/')
        .map(
            |segment| match segment.strip_prefix('{').and_then(|s| s.strip_suffix('}')) {
                Some(param) if Some(param) == route.conversation_param() => conversation.to_owned(),
                Some(_) => "zz-missing".to_owned(),
                None => segment.to_owned(),
            },
        )
        .collect::<Vec<_>>()
        .join("/")
}

/// A helper request. Writes carry a body no handler accepts, so a handler that
/// is reached rejects it before doing anything.
fn helper_request(method: &Method, path: &str, token: &str) -> Request<Body> {
    let body = if *method == Method::GET {
        Body::empty()
    } else {
        Body::from("not json")
    };
    Request::builder()
        .method(method.clone())
        .uri(path)
        .header("content-type", "application/json")
        .header("x-aionui-user-id", USER)
        .header("x-aionui-conversation-id", CONVERSATION)
        .header("x-aionui-runtime-token", token)
        .body(body)
        .unwrap()
}

async fn code(response: axum::response::Response) -> Option<String> {
    let body = to_bytes(response.into_body(), usize::MAX).await.unwrap();
    serde_json::from_slice::<Value>(&body)
        .ok()
        .and_then(|json| json["code"].as_str().map(str::to_owned))
}

/// Routes whose handlers take no input and change host state at once; they are
/// checked against the list only, so the test does not toggle the skills market.
const NO_INPUT_WRITES: &[&str] = &["/api/skills/market/enable", "/api/skills/market/disable"];

#[tokio::test]
async fn every_allow_listed_route_accepts_the_runtime_token() {
    let (router, services, token) = app().await;
    let list = helper_route_allow_list();
    for route in HELPER_ROUTES {
        let path = concrete(route, CONVERSATION);
        if NO_INPUT_WRITES.contains(&route.path()) {
            assert_eq!(
                list.check(route.method(), Some(route.path()), &[], CONVERSATION),
                Ok(())
            );
            continue;
        }
        // Without credentials the route answers 401: the method and path name a
        // registered route behind auth_middleware (an unknown one is 404 or 405).
        let mut anonymous = helper_request(route.method(), &path, &token);
        let headers = anonymous.headers_mut();
        headers.remove("x-aionui-runtime-token");
        headers.insert("x-csrf-token", "csrf-1".parse().unwrap());
        headers.insert("cookie", "aionui-csrf-token=csrf-1".parse().unwrap());
        let response = router.clone().oneshot(anonymous).await.unwrap();
        assert_eq!(response.status(), StatusCode::UNAUTHORIZED, "{} {path}", route.method());
        // With the token it passes auth. The list matches the exact registered
        // template, so a template that drifted would be refused here.
        let response = router
            .clone()
            .oneshot(helper_request(route.method(), &path, &token))
            .await
            .unwrap();
        let status = response.status();
        let code = code(response).await;
        assert_ne!(status, StatusCode::UNAUTHORIZED, "{} {path}", route.method());
        assert!(
            !code.as_deref().is_some_and(|c| c.starts_with("RUNTIME_TOKEN_")),
            "{} {path} refused the runtime token: {code:?}",
            route.method()
        );
    }
    services.database.close().await;
}

#[tokio::test]
async fn conversation_routes_refuse_a_runtime_token_from_another_conversation() {
    let (router, services, token) = app().await;
    let bound: Vec<_> = HELPER_ROUTES
        .iter()
        .filter(|route| route.conversation_param().is_some())
        .collect();
    assert!(!bound.is_empty());
    for route in bound {
        let path = concrete(route, "conv-someone-else");
        let response = router
            .clone()
            .oneshot(helper_request(route.method(), &path, &token))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::FORBIDDEN, "{} {path}", route.method());
        assert_eq!(
            code(response).await.as_deref(),
            Some("RUNTIME_TOKEN_CONVERSATION_MISMATCH"),
            "{} {path}",
            route.method()
        );
    }
    services.database.close().await;
}

#[tokio::test]
async fn the_own_conversation_is_readable_with_the_runtime_token() {
    let (router, services, token) = app().await;
    let path = format!("/api/conversations/{CONVERSATION}");
    let response = router
        .oneshot(helper_request(&Method::GET, &path, &token))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    services.database.close().await;
}
