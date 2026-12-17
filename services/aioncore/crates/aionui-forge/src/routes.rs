// `ApiError` is the intended error type at this HTTP boundary (routes map the
// crate-owned `ForgeError` to it here), so the disallowed_types lint that
// steers service code away from `ApiError` does not apply to this module.
#![allow(clippy::disallowed_types)]

//! Pull request HTTP routes for a conversation.
//!
//! - `GET  /api/conversations/{id}/pull-requests`
//! - `POST /api/conversations/{id}/pull-requests` — add one by URL
//! - `POST .../{pr}/refresh`, `.../dismiss`
//! - `POST .../{pr}/ready` and `.../{pr}/merge` — each is one user click
//!
//! Handlers only translate requests and responses; logic lives in
//! [`PullRequestService`].

use std::sync::Arc;

use aionui_api_types::{
    ApiResponse, MergePullRequestRequest, PullRequestLink, PullRequestListResponse, TrackPullRequestRequest,
};
use aionui_auth::CurrentUser;
use aionui_common::ApiError;
use axum::extract::{Json, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use axum::{Extension, Router};

use crate::error::ForgeError;
use crate::service::PullRequestService;

#[derive(Clone)]
pub struct ForgeRouterState {
    pub service: Arc<PullRequestService>,
}

/// Build the pull request router. Authentication is applied by the caller.
pub fn forge_routes(state: ForgeRouterState) -> Router {
    Router::new()
        .route(
            "/api/conversations/{conversation_id}/pull-requests",
            get(list).post(track),
        )
        .route(
            "/api/conversations/{conversation_id}/pull-requests/{id}/refresh",
            post(refresh),
        )
        .route(
            "/api/conversations/{conversation_id}/pull-requests/{id}/dismiss",
            post(dismiss),
        )
        .route(
            "/api/conversations/{conversation_id}/pull-requests/{id}/ready",
            post(mark_ready),
        )
        .route(
            "/api/conversations/{conversation_id}/pull-requests/{id}/merge",
            post(merge),
        )
        .with_state(state)
}

async fn list(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(conversation_id): Path<String>,
) -> Result<Json<ApiResponse<PullRequestListResponse>>, ApiError> {
    let pull_requests = state
        .service
        .list(&user.id, &conversation_id)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(PullRequestListResponse { pull_requests })))
}

async fn track(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(conversation_id): Path<String>,
    Json(body): Json<TrackPullRequestRequest>,
) -> Result<Json<ApiResponse<PullRequestLink>>, ApiError> {
    let link = state
        .service
        .track(&user.id, &conversation_id, &body.url)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(link)))
}

async fn refresh(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((conversation_id, id)): Path<(String, String)>,
) -> Result<Json<ApiResponse<()>>, ApiError> {
    state
        .service
        .refresh(&user.id, &conversation_id, &id)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::success()))
}

async fn dismiss(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((conversation_id, id)): Path<(String, String)>,
) -> Result<Json<ApiResponse<()>>, ApiError> {
    state
        .service
        .dismiss(&user.id, &conversation_id, &id)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::success()))
}

async fn mark_ready(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((conversation_id, id)): Path<(String, String)>,
) -> Result<Json<ApiResponse<PullRequestLink>>, ApiError> {
    let link = state
        .service
        .mark_ready(&user.id, &conversation_id, &id)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(link)))
}

async fn merge(
    State(state): State<ForgeRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((conversation_id, id)): Path<(String, String)>,
    Json(body): Json<MergePullRequestRequest>,
) -> Result<Json<ApiResponse<PullRequestLink>>, ApiError> {
    let link = state
        .service
        .merge(&user.id, &conversation_id, &id, body)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(link)))
}

fn to_api_error(error: ForgeError) -> ApiError {
    match error {
        ForgeError::NotFound(message) => ApiError::coded(StatusCode::NOT_FOUND, "forge_not_found", message, None),
        ForgeError::BadRequest(message) => ApiError::coded(StatusCode::BAD_REQUEST, "forge_bad_request", message, None),
        ForgeError::Refused { code, message } => {
            let status = if code == "forge_stale" {
                StatusCode::CONFLICT
            } else {
                StatusCode::BAD_GATEWAY
            };
            ApiError::coded(status, code, message, None)
        }
        ForgeError::Internal => ApiError::coded(
            StatusCode::INTERNAL_SERVER_ERROR,
            "forge_internal",
            "internal error",
            None,
        ),
    }
}
