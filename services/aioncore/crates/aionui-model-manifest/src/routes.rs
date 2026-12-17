// `ApiError` is the intended error type at this HTTP boundary; the crate-owned error is mapped
// to it here, so the disallowed_types lint that steers service code away from it does not
// apply to this module.
#![allow(clippy::disallowed_types)]

//! Model manifest HTTP routes (authenticated by the caller's middleware).
//!
//! - `GET  /api/model-manifest` — source, `updatedAt`, remote URL (off by default).
//! - `POST /api/model-manifest/annotate` — checks a picker model list against the catalog.
//! - `POST /api/model-manifest/refresh` — force a refresh (no-op while remote is off).
//! - `PUT  /api/model-manifest/remote-url` — set or clear the remote manifest URL.

use std::sync::Arc;

use aionui_api_types::{
    AnnotateModelsRequest, AnnotateModelsResponse, ApiResponse, ModelManifestStatus, SetModelManifestUrlRequest,
};
use aionui_common::ApiError;
use axum::extract::State;
use axum::routing::{get, post, put};
use axum::{Json, Router};

use crate::error::ModelManifestError;
use crate::service::ModelManifestService;

#[derive(Clone)]
pub struct ModelManifestRouterState {
    pub service: Arc<ModelManifestService>,
}

pub fn model_manifest_routes(state: ModelManifestRouterState) -> Router {
    Router::new()
        .route("/api/model-manifest", get(get_status))
        .route("/api/model-manifest/annotate", post(annotate))
        .route("/api/model-manifest/refresh", post(refresh))
        .route("/api/model-manifest/remote-url", put(set_remote_url))
        .with_state(state)
}

fn to_api_error(error: ModelManifestError) -> ApiError {
    match error {
        ModelManifestError::Invalid(message) => ApiError::BadRequest(message),
    }
}

async fn get_status(State(state): State<ModelManifestRouterState>) -> Json<ApiResponse<ModelManifestStatus>> {
    Json(ApiResponse::ok(state.service.status()))
}

async fn annotate(
    State(state): State<ModelManifestRouterState>,
    Json(request): Json<AnnotateModelsRequest>,
) -> Result<Json<ApiResponse<AnnotateModelsResponse>>, ApiError> {
    let response = state.service.annotate(request).await.map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(response)))
}

async fn refresh(State(state): State<ModelManifestRouterState>) -> Json<ApiResponse<ModelManifestStatus>> {
    Json(ApiResponse::ok(state.service.refresh().await))
}

async fn set_remote_url(
    State(state): State<ModelManifestRouterState>,
    Json(request): Json<SetModelManifestUrlRequest>,
) -> Result<Json<ApiResponse<ModelManifestStatus>>, ApiError> {
    let status = state
        .service
        .set_remote_url(request.remote_url)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(status)))
}
