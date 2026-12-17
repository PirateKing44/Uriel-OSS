#![allow(clippy::disallowed_types)]

//! `/api/open-in/*` and `POST /api/conversations/{id}/open-in`. Mounted inside the
//! authenticated conversation router, so every request is auth-protected, and state
//! changing requests (the POST) pass the router-wide CSRF double-submit middleware.

use std::path::PathBuf;

use axum::Router;
use axum::extract::{Extension, Json, Path, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use aionui_api_types::ApiResponse;
use aionui_auth::CurrentUser;
use aionui_common::ApiError;

use super::{OpenInError, TargetError, resolve_target};
use crate::session_mentions::workspace_from_extra;
use crate::state::ConversationRouterState;

/// Installed applications on the host, in menu order.
#[derive(Debug, Serialize)]
pub struct OpenInAppsResponse {
    pub apps: Vec<&'static str>,
}

/// Open request: an application id and an optional path inside the conversation's workspace.
#[derive(Debug, Deserialize)]
pub struct OpenInRequest {
    pub app: String,
    /// Absolute path inside the workspace, or relative to it; omitted opens the workspace folder.
    #[serde(default)]
    pub path: Option<String>,
}

/// Open result: always the host, so remote clients can say where it opened.
#[derive(Debug, Serialize)]
pub struct OpenInResponse {
    pub app: String,
    pub opened_on: &'static str,
}

pub fn open_in_routes(state: ConversationRouterState) -> Router {
    Router::new()
        .route("/api/open-in/apps", get(list_apps))
        .route("/api/open-in/icons/{app}", get(app_icon))
        .route("/api/conversations/{id}/open-in", post(open_in))
        .with_state(state)
}

async fn list_apps(State(state): State<ConversationRouterState>) -> Json<ApiResponse<OpenInAppsResponse>> {
    Json(ApiResponse::ok(OpenInAppsResponse {
        apps: state.open_in.apps().await,
    }))
}

async fn app_icon(State(state): State<ConversationRouterState>, Path(app): Path<String>) -> Response {
    match state.open_in.icon(&app).await {
        Some(bytes) => {
            let mut response = (StatusCode::OK, bytes.as_ref().clone()).into_response();
            let headers = response.headers_mut();
            headers.insert(header::CONTENT_TYPE, HeaderValue::from_static("image/png"));
            headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("private, max-age=3600"));
            response
        }
        None => ApiError::NotFound("No icon for this application".into()).into_response(),
    }
}

async fn open_in(
    State(state): State<ConversationRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    body: Result<Json<OpenInRequest>, axum::extract::rejection::JsonRejection>,
) -> Result<Json<ApiResponse<OpenInResponse>>, ApiError> {
    let Json(req) = body.map_err(ApiError::from)?;
    let row = state
        .service
        .conversation_repo()
        .get(&user.id, &id)
        .await
        .map_err(|_| ApiError::Internal("Failed to load conversation".into()))?
        .ok_or_else(|| ApiError::NotFound(format!("Conversation {id} not found")))?;
    let workspace = workspace_from_extra(&row.extra)
        .ok_or_else(|| ApiError::BadRequest("Conversation has no workspace assigned".into()))?;
    let (target, is_file) =
        resolve_target(&PathBuf::from(workspace), req.path.as_deref()).map_err(|error| match error {
            TargetError::NoWorkspace => ApiError::NotFound("Workspace folder not found".into()),
            TargetError::OutsideWorkspace => ApiError::BadRequest("Path is outside the conversation workspace".into()),
            TargetError::NotFound => ApiError::NotFound("Path not found".into()),
        })?;
    state
        .open_in
        .open(&req.app, &target.to_string_lossy(), is_file)
        .await
        .map_err(|error| match error {
            OpenInError::UnknownApp => ApiError::BadRequest("Unknown application".into()),
            OpenInError::NotInstalled => ApiError::NotFound("Application is not installed on the host".into()),
            OpenInError::LaunchFailed => ApiError::BadGateway("The application failed to open".into()),
        })?;
    Ok(Json(ApiResponse::ok(OpenInResponse {
        app: req.app,
        opened_on: "host",
    })))
}
