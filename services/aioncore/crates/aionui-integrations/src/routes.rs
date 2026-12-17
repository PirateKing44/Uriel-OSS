#![allow(clippy::disallowed_types)]

//! Routes: request/response transformation only. Logic lives in `service.rs`.
//!
//! Security layers, outermost first: the app's auth middleware (sign-in
//! required; it also refuses conversation-runtime tokens on these routes,
//! which are not on the helper allow-list) and CSRF layer (all writes), then,
//! on `PUT`, the human-session check here (defence in depth should the routes
//! ever be mounted without that allow-list: an agent running inside Uriel,
//! acting as the user, must never flip a switch) and the host-owner check.
//! Any signed-in user may read the switches, with `isOwner` telling clients
//! whether to show the tabs at all.

use aionui_api_types::{ApiResponse, IntegrationsStateResponse, UpdateIntegrationsRequest};
use aionui_auth::{CurrentUser, RUNTIME_TOKEN_HEADER};
use aionui_common::ApiError;
use axum::extract::State;
use axum::extract::rejection::JsonRejection;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::get;
use axum::{Extension, Json, Router};

use crate::domain::IntegrationsError;
use crate::state::IntegrationsRouterState;

pub const HUMAN_ONLY_CODE: &str = "INTEGRATIONS_HUMAN_ONLY";
pub const OWNER_ONLY_CODE: &str = "INTEGRATIONS_OWNER_ONLY";
pub const INVALID_INPUT_CODE: &str = "INTEGRATIONS_INVALID_INPUT";

pub fn integrations_routes(state: IntegrationsRouterState) -> Router {
    Router::new()
        .route("/api/integrations", get(get_settings).put(put_settings))
        .with_state(state)
}

fn to_api_error(error: IntegrationsError) -> ApiError {
    tracing::error!(%error, "integrations: update failed");
    // The storage detail (paths, OS errors) stays in the log.
    ApiError::coded(
        StatusCode::INTERNAL_SERVER_ERROR,
        error.code(),
        "Integration settings could not be saved.",
        None,
    )
}

type ApiResult<T> = Result<Json<ApiResponse<T>>, ApiError>;

async fn get_settings(
    State(state): State<IntegrationsRouterState>,
    Extension(user): Extension<CurrentUser>,
) -> ApiResult<IntegrationsStateResponse> {
    let is_owner = state.owner.is_host_owner(&user.id).await;
    Ok(Json(ApiResponse::ok(IntegrationsStateResponse {
        settings: state.service.settings(),
        is_owner,
    })))
}

async fn put_settings(
    State(state): State<IntegrationsRouterState>,
    Extension(user): Extension<CurrentUser>,
    headers: HeaderMap,
    body: Result<Json<UpdateIntegrationsRequest>, JsonRejection>,
) -> ApiResult<IntegrationsStateResponse> {
    if headers.contains_key(RUNTIME_TOKEN_HEADER) {
        return Err(ApiError::coded(
            StatusCode::FORBIDDEN,
            HUMAN_ONLY_CODE,
            "Integration switches can only be changed from a signed-in session.",
            None,
        ));
    }
    if !state.owner.is_host_owner(&user.id).await {
        tracing::info!(code = OWNER_ONLY_CODE, "integrations: update refused");
        return Err(ApiError::coded(
            StatusCode::FORBIDDEN,
            OWNER_ONLY_CODE,
            "Only this host's owner can change the integration switches.",
            None,
        ));
    }
    let Json(request) = body.map_err(|rejection| {
        ApiError::coded(
            StatusCode::BAD_REQUEST,
            INVALID_INPUT_CODE,
            format!("Invalid integration settings: {}", rejection.body_text()),
            None,
        )
    })?;
    let settings = state.service.update(request).await.map_err(to_api_error)?;
    tracing::info!(
        user = %user.id,
        grok_bot = settings.grok_bot_enabled,
        hermes = settings.hermes_enabled,
        "integrations: settings updated"
    );
    Ok(Json(ApiResponse::ok(IntegrationsStateResponse {
        settings,
        is_owner: true,
    })))
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use aionui_api_types::WebSocketMessage;
    use aionui_realtime::EventBroadcaster;
    use axum::body::Body;
    use axum::http::Request;
    use http_body_util::BodyExt;
    use serde_json::{Value, json};
    use tower::ServiceExt;

    use aionui_api_types::IntegrationsSettingsDto;
    use aionui_auth::FixedOwner;

    use super::*;
    use crate::service::IntegrationsService;

    #[derive(Default)]
    struct FakeBus(Mutex<Vec<WebSocketMessage<Value>>>);

    impl EventBroadcaster for FakeBus {
        fn broadcast(&self, event: WebSocketMessage<Value>) {
            self.0.lock().unwrap().push(event);
        }
    }

    const OWNER: &str = "owner-1";

    /// The routes behind a stand-in for the app's auth middleware that signs in
    /// `x-test-user` (the host owner when the header is absent).
    fn app(dir: &std::path::Path) -> (Router, Arc<IntegrationsService>, Arc<FakeBus>) {
        let bus = Arc::new(FakeBus::default());
        let service = Arc::new(IntegrationsService::in_data_dir(dir, bus.clone()));
        let router = integrations_routes(IntegrationsRouterState {
            service: service.clone(),
            owner: Arc::new(FixedOwner(Some(OWNER.into()))),
        })
        .layer(axum::middleware::from_fn(
            |mut request: axum::extract::Request, next: axum::middleware::Next| async move {
                let id = request
                    .headers()
                    .get("x-test-user")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or(OWNER)
                    .to_string();
                let mut user = CurrentUser::local_default();
                user.id = id;
                request.extensions_mut().insert(user);
                next.run(request).await
            },
        ));
        (router, service, bus)
    }

    fn put() -> axum::http::request::Builder {
        Request::builder()
            .method("PUT")
            .uri("/api/integrations")
            .header("content-type", "application/json")
    }

    async fn json_of(response: axum::response::Response) -> Value {
        serde_json::from_slice(&response.into_body().collect().await.unwrap().to_bytes()).unwrap()
    }

    #[tokio::test]
    async fn get_then_put_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let (router, _service, bus) = app(dir.path());
        let response = router
            .clone()
            .oneshot(Request::get("/api/integrations").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            json_of(response).await["data"],
            json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": true})
        );

        let body = r#"{"hermesEnabled": true}"#;
        let response = router.oneshot(put().body(Body::from(body)).unwrap()).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            json_of(response).await["data"],
            json!({"grokBotEnabled": false, "hermesEnabled": true, "isOwner": true})
        );
        let pushed = bus.0.lock().unwrap();
        assert_eq!(pushed.len(), 1);
        // The push goes to everyone, so it carries no caller-specific field.
        assert_eq!(pushed[0].data, json!({"grokBotEnabled": false, "hermesEnabled": true}));
    }

    #[tokio::test]
    async fn a_non_owner_may_read_the_switches_but_never_flip_them() {
        let dir = tempfile::tempdir().unwrap();
        let (router, service, bus) = app(dir.path());
        let response = router
            .clone()
            .oneshot(
                Request::get("/api/integrations")
                    .header("x-test-user", "someone-else")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            json_of(response).await["data"],
            json!({"grokBotEnabled": false, "hermesEnabled": false, "isOwner": false})
        );

        let body = r#"{"grokBotEnabled": true, "hermesEnabled": true}"#;
        let response = router
            .oneshot(
                put()
                    .header("x-test-user", "someone-else")
                    .body(Body::from(body))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::FORBIDDEN);
        assert_eq!(json_of(response).await["code"], OWNER_ONLY_CODE);
        assert_eq!(service.settings(), IntegrationsSettingsDto::default());
        assert!(bus.0.lock().unwrap().is_empty(), "a refused update pushes nothing");
        assert!(!dir.path().join("integrations/settings.json").exists());
    }

    #[tokio::test]
    async fn runtime_token_cannot_flip_a_switch() {
        let dir = tempfile::tempdir().unwrap();
        let (router, service, bus) = app(dir.path());
        let body = r#"{"grokBotEnabled": true}"#;
        let response = router
            .oneshot(
                put()
                    .header(RUNTIME_TOKEN_HEADER, "agent-token")
                    .body(Body::from(body))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::FORBIDDEN);
        assert_eq!(json_of(response).await["code"], HUMAN_ONLY_CODE);
        assert!(!service.settings().grok_bot_enabled);
        assert!(bus.0.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn malformed_bodies_are_refused_with_a_code() {
        let dir = tempfile::tempdir().unwrap();
        let (router, service, _bus) = app(dir.path());
        for body in [r#"{"grokBotEnabled": "yes"}"#, "not json", r#"{"hermesEnabled": 1}"#] {
            let response = router
                .clone()
                .oneshot(put().body(Body::from(body)).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::BAD_REQUEST, "{body}");
            assert_eq!(json_of(response).await["code"], INVALID_INPUT_CODE, "{body}");
        }
        assert_eq!(service.settings(), IntegrationsSettingsDto::default());
    }
}
