// `ApiError` is the intended error type at this HTTP boundary; the crate-owned `UsageError`
// is mapped to it here, so the disallowed_types lint that steers service code away from it
// does not apply to this module.
#![allow(clippy::disallowed_types)]

//! Usage HTTP routes (all authenticated by the caller's middleware).
//!
//! - `POST /api/usage/summary` — token, cost and cache-savings buckets for a window.
//! - `GET  /api/usage/limits` — provider limit windows.
//! - `GET`/`PATCH /api/usage/settings` — custom prices and model mappings.

use std::sync::Arc;

use aionui_api_types::{
    ApiResponse, UsageLimitsResponse, UsageSettings, UsageSettingsPatch, UsageSummary, UsageSummaryInput,
};
use aionui_common::ApiError;
use axum::extract::State;
use axum::routing::{get, post};
use axum::{Json, Router};

use crate::error::UsageError;
use crate::service::UsageService;

#[derive(Clone)]
pub struct UsageRouterState {
    pub service: Arc<UsageService>,
}

pub fn usage_routes(state: UsageRouterState) -> Router {
    Router::new()
        .route("/api/usage/summary", post(get_summary))
        .route("/api/usage/limits", get(get_limits))
        .route("/api/usage/settings", get(get_settings).patch(patch_settings))
        .with_state(state)
}

fn to_api_error(error: UsageError) -> ApiError {
    match error {
        UsageError::Invalid(message) => ApiError::BadRequest(message),
        // Internal detail (paths, io errors) stays in the log, not in the response.
        UsageError::Scan(detail) | UsageError::Storage(detail) => {
            tracing::error!(%detail, "usage request failed");
            ApiError::Internal("Usage request failed.".to_string())
        }
    }
}

async fn get_summary(
    State(state): State<UsageRouterState>,
    Json(input): Json<UsageSummaryInput>,
) -> Result<Json<ApiResponse<UsageSummary>>, ApiError> {
    let summary = state.service.summary(input).await.map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(summary)))
}

async fn get_limits(State(state): State<UsageRouterState>) -> Json<ApiResponse<UsageLimitsResponse>> {
    Json(ApiResponse::ok(state.service.limits().await))
}

async fn get_settings(State(state): State<UsageRouterState>) -> Json<ApiResponse<UsageSettings>> {
    Json(ApiResponse::ok(state.service.settings().await))
}

async fn patch_settings(
    State(state): State<UsageRouterState>,
    Json(patch): Json<UsageSettingsPatch>,
) -> Result<Json<ApiResponse<UsageSettings>>, ApiError> {
    let settings = state.service.patch_settings(patch).await.map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(settings)))
}
