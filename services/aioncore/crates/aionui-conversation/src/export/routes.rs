#![allow(clippy::disallowed_types)]

//! `GET /api/conversations/{id}/export?format=markdown|zip`. Read-only, so no CSRF token is
//! needed; it is mounted in the authenticated conversation router and scoped to the
//! caller's own conversations.

use axum::Router;
use axum::extract::{Extension, Json, Path, Query, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use serde::{Deserialize, Serialize};

use aionui_api_types::ApiResponse;
use aionui_auth::CurrentUser;
use aionui_common::ApiError;

use crate::state::ConversationRouterState;

#[derive(Debug, Deserialize)]
pub struct ExportQuery {
    #[serde(default)]
    format: Option<String>,
    /// Comma-separated ids of team-member conversations to pack into a ZIP.
    #[serde(default)]
    members: Option<String>,
}

/// Markdown export body.
#[derive(Debug, Serialize)]
pub struct MarkdownExportResponse {
    pub title: String,
    pub markdown: String,
}

pub fn export_routes(state: ConversationRouterState) -> Router {
    Router::new()
        .route("/api/conversations/{id}/export", get(export))
        .with_state(state)
}

async fn export(
    State(state): State<ConversationRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Query(query): Query<ExportQuery>,
) -> Result<Response, ApiError> {
    match query.format.as_deref().unwrap_or("markdown") {
        "markdown" => {
            let export = state
                .service
                .export_markdown(&user.id, &id)
                .await
                .map_err(ApiError::from)?;
            Ok(Json(ApiResponse::ok(MarkdownExportResponse {
                title: export.title,
                markdown: export.markdown,
            }))
            .into_response())
        }
        "zip" => {
            let members: Vec<String> = query
                .members
                .as_deref()
                .unwrap_or_default()
                .split(',')
                .map(str::trim)
                .filter(|id| !id.is_empty())
                .map(str::to_owned)
                .collect();
            let export = state
                .service
                .export_zip(&user.id, &id, &members)
                .await
                .map_err(ApiError::from)?;
            let mut response = (StatusCode::OK, export.bytes).into_response();
            let headers = response.headers_mut();
            headers.insert(header::CONTENT_TYPE, HeaderValue::from_static("application/zip"));
            headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
            // The file name is an ASCII slug, so it is safe inside a quoted header value.
            if let Ok(value) = HeaderValue::from_str(&format!("attachment; filename=\"{}\"", export.file_name)) {
                headers.insert(header::CONTENT_DISPOSITION, value);
            }
            Ok(response)
        }
        _ => Err(ApiError::BadRequest("format must be markdown or zip".into())),
    }
}
