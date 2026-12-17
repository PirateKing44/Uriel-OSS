#![allow(clippy::disallowed_types)]

//! Routes: request/response transformation only. Logic lives in `service.rs`.
//!
//! Security layers, outermost first: the app's auth middleware (sign-in
//! required) and CSRF layer (all writes), then [`switched_on`] (the host's
//! "Link Hermes" switch), then [`human_only`] here (no conversation-runtime
//! tokens: an agent running inside Uriel cannot drive Hermes), then
//! [`owner_only`] (the host owner's account alone), then [`note_viewer`], then
//! the service's mode switch, per-user rate limits and input validation.

use aionui_api_types::HermesAttachmentDto;
use aionui_api_types::{
    ApiResponse, HermesActionResponse, HermesActivityResponse, HermesArchiveThreadRequest, HermesCommandsResponse,
    HermesCreateThreadRequest, HermesEventsQuery, HermesEventsResponse, HermesHandoffRequest, HermesHandoffStateDto,
    HermesOpenThreadResponse, HermesReactRequest, HermesReactResponse, HermesRenameThreadRequest, HermesRespondRequest,
    HermesSendMessageRequest, HermesSendResultDto, HermesStartAgentResponse, HermesStatusResponse, HermesThreadDto,
    HermesThreadsQuery, HermesThreadsResponse, HermesTranscriptQuery, HermesTranscriptResponse,
};
use aionui_auth::{CurrentUser, RUNTIME_TOKEN_HEADER};
use aionui_common::ApiError;
use axum::extract::{DefaultBodyLimit, Multipart, Path, Query, Request, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Extension, Json, Router};

use serde::Deserialize;
use tower::ServiceExt;
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::services::ServeFile;

use crate::attachments;
use crate::domain::HermesError;
use crate::state::HermesRouterState;

pub fn hermes_routes(state: HermesRouterState) -> Router {
    let thread = "/api/hermes/agents/{profile}/threads/{session_id}";
    let router = Router::new()
        .route(STATUS_PATH, get(get_status))
        .route("/api/hermes/activity", get(get_activity))
        .route("/api/hermes/agents/{profile}/start", post(post_start))
        .route("/api/hermes/agents/{profile}/commands", get(get_commands))
        .route(
            "/api/hermes/agents/{profile}/threads",
            get(get_threads).post(post_thread),
        )
        .route(&format!("{thread}/transcript"), get(get_transcript))
        .route(&format!("{thread}/open"), post(post_open))
        .route(&format!("{thread}/events"), get(get_events))
        .route(&format!("{thread}/message"), post(post_message))
        .route(&format!("{thread}/interrupt"), post(post_interrupt))
        .route(&format!("{thread}/respond"), post(post_respond))
        .route(&format!("{thread}/rename"), post(post_rename))
        .route(&format!("{thread}/archive"), post(post_archive))
        .route(&format!("{thread}/react"), post(post_react))
        .route(&format!("{thread}/seen"), post(post_seen))
        .route(&format!("{thread}/handoff"), get(get_handoff).post(post_handoff))
        .route(&format!("{thread}/media"), get(get_media))
        .route_layer(middleware::from_fn_with_state(state.clone(), note_viewer))
        .route_layer(middleware::from_fn_with_state(state.clone(), owner_only))
        .route_layer(middleware::from_fn(human_only))
        .route_layer(middleware::from_fn_with_state(state.clone(), switched_on))
        .with_state(state.clone());
    // Uploads carry their own body cap: the app-wide 10 MB default is lifted for
    // this route only (the same pattern as `/api/fs/upload`).
    let uploads = Router::new()
        .route("/api/hermes/agents/{profile}/attachments", post(post_attachment))
        .layer(DefaultBodyLimit::disable())
        .layer(RequestBodyLimitLayer::new(UPLOAD_BODY_LIMIT))
        .route_layer(middleware::from_fn_with_state(state.clone(), owner_only))
        .route_layer(middleware::from_fn(human_only))
        .route_layer(middleware::from_fn_with_state(state.clone(), switched_on))
        .with_state(state);
    router.merge(uploads)
}

/// Largest upload body: the 100 MB file cap plus multipart framing.
const UPLOAD_BODY_LIMIT: usize = attachments::MAX_FILE_BYTES + 1024 * 1024;

/// While the host's "Link Hermes" switch is off, every route answers
/// `HERMES_DISABLED` before any body is read, as `Off` mode does. The status
/// route still answers, reporting mode `off`, so clients can tell why.
async fn switched_on(State(state): State<HermesRouterState>, request: Request, next: Next) -> Response {
    if !state.service.is_enabled() && request.uri().path() != STATUS_PATH {
        return to_api_error(HermesError::Disabled).into_response();
    }
    next.run(request).await
}

const STATUS_PATH: &str = "/api/hermes/status";

/// Refuse the conversation-runtime token channel. That channel lets agent
/// helper CLIs running inside Uriel act as the signed-in user
/// (`aionui-auth/src/middleware.rs`, `runtime_token_channel`); a prompt-injected
/// coding agent must not be able to send commands to Hermes through it.
pub async fn human_only(request: Request, next: Next) -> Response {
    if request.headers().contains_key(RUNTIME_TOKEN_HEADER) {
        return to_api_error(HermesError::HumanOnly).into_response();
    }
    next.run(request).await
}

/// Hermes is the host owner's: any other account is refused, and so is never
/// noted as a viewer, so it receives no `hermes.*` push either.
async fn owner_only(State(state): State<HermesRouterState>, request: Request, next: Next) -> Response {
    let allowed = match request.extensions().get::<CurrentUser>() {
        Some(user) => state.owner.is_host_owner(&user.id).await,
        None => false,
    };
    if !allowed {
        return to_api_error(HermesError::OwnerOnly).into_response();
    }
    next.run(request).await
}

/// Remember who is using the Hermes tab, so the host pushes its live events to
/// them (the WebSocket bridge only delivers events that name a user).
async fn note_viewer(State(state): State<HermesRouterState>, request: Request, next: Next) -> Response {
    if let Some(user) = request.extensions().get::<CurrentUser>() {
        state.service.note_viewer(&user.id);
    }
    next.run(request).await
}

pub fn to_api_error(error: HermesError) -> ApiError {
    let code = error.code();
    let message = error.to_string();
    let status = match &error {
        HermesError::Disabled | HermesError::ReadOnly | HermesError::HumanOnly | HermesError::OwnerOnly => {
            StatusCode::FORBIDDEN
        }
        HermesError::UnknownProfile | HermesError::UnknownPrompt | HermesError::MediaMissing => StatusCode::NOT_FOUND,
        HermesError::MediaNotDelivered => StatusCode::FORBIDDEN,
        HermesError::InvalidInput(_) => StatusCode::BAD_REQUEST,
        HermesError::RateLimited => StatusCode::TOO_MANY_REQUESTS,
        HermesError::GatewayUnavailable(_) | HermesError::Refused(_) | HermesError::Rendezvous(_) => {
            StatusCode::CONFLICT
        }
        HermesError::Timeout => StatusCode::GATEWAY_TIMEOUT,
        HermesError::Protocol(_) => StatusCode::BAD_GATEWAY,
    };
    if !matches!(error, HermesError::Refused(_) | HermesError::InvalidInput(_)) {
        tracing::info!(code, "hermes: request refused");
    }
    ApiError::coded(status, code, message, None)
}

type ApiResult<T> = Result<Json<ApiResponse<T>>, ApiError>;

fn ok<T>(value: T) -> ApiResult<T> {
    Ok(Json(ApiResponse::ok(value)))
}

fn done() -> ApiResult<HermesActionResponse> {
    ok(HermesActionResponse {
        performed: true,
        detail: None,
    })
}

async fn get_status(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<HermesStatusResponse> {
    ok(state.service.status().await)
}

async fn get_activity(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<HermesActivityResponse> {
    ok(state.service.activity().map_err(to_api_error)?)
}

async fn post_start(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(profile): Path<String>,
) -> ApiResult<HermesStartAgentResponse> {
    let (agent, detail) = state.service.start(&user.id, &profile).await.map_err(to_api_error)?;
    ok(HermesStartAgentResponse {
        agent,
        detail: Some(detail),
    })
}

async fn get_commands(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path(profile): Path<String>,
) -> ApiResult<HermesCommandsResponse> {
    ok(state.service.commands(&profile).await.map_err(to_api_error)?)
}

async fn get_threads(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path(profile): Path<String>,
    Query(query): Query<HermesThreadsQuery>,
) -> ApiResult<HermesThreadsResponse> {
    ok(state
        .service
        .threads(&profile, query.query.as_deref(), query.cursor.as_deref(), query.limit)
        .await
        .map_err(to_api_error)?)
}

async fn post_thread(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(profile): Path<String>,
    Json(body): Json<HermesCreateThreadRequest>,
) -> ApiResult<HermesThreadDto> {
    ok(state
        .service
        .create_thread(&user.id, &profile, body.title.as_deref())
        .await
        .map_err(to_api_error)?)
}

async fn get_transcript(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Query(query): Query<HermesTranscriptQuery>,
) -> ApiResult<HermesTranscriptResponse> {
    ok(state
        .service
        .transcript(&profile, &session_id, query.cursor.as_deref(), query.limit)
        .await
        .map_err(to_api_error)?)
}

async fn post_open(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
) -> ApiResult<HermesOpenThreadResponse> {
    ok(state.service.open(&profile, &session_id).await.map_err(to_api_error)?)
}

async fn get_events(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Query(query): Query<HermesEventsQuery>,
) -> ApiResult<HermesEventsResponse> {
    ok(state
        .service
        .events(&profile, &session_id, query.after.unwrap_or(0))
        .map_err(to_api_error)?)
}

async fn post_message(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesSendMessageRequest>,
) -> ApiResult<HermesSendResultDto> {
    ok(state
        .service
        .send(
            &user.id,
            &profile,
            &session_id,
            &body.text,
            body.client_id.as_deref(),
            &body.attachment_ids,
        )
        .await
        .map_err(to_api_error)?)
}

async fn post_interrupt(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
) -> ApiResult<HermesActionResponse> {
    state
        .service
        .interrupt(&user.id, &profile, &session_id)
        .await
        .map_err(to_api_error)?;
    done()
}

async fn post_respond(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesRespondRequest>,
) -> ApiResult<HermesActionResponse> {
    state
        .service
        .respond(
            &user.id,
            &profile,
            &session_id,
            &body.prompt_id,
            body.choice.as_deref(),
            body.answers.as_ref(),
        )
        .await
        .map_err(to_api_error)?;
    done()
}

async fn post_rename(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesRenameThreadRequest>,
) -> ApiResult<HermesActionResponse> {
    state
        .service
        .rename(&user.id, &profile, &session_id, &body.title)
        .await
        .map_err(to_api_error)?;
    done()
}

async fn post_archive(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesArchiveThreadRequest>,
) -> ApiResult<HermesActionResponse> {
    state
        .service
        .archive(&user.id, &profile, &session_id, body.archived)
        .await
        .map_err(to_api_error)?;
    done()
}

async fn post_react(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesReactRequest>,
) -> ApiResult<HermesReactResponse> {
    ok(state
        .service
        .react(
            &user.id,
            &profile,
            &session_id,
            body.row_id,
            body.newest_role.as_deref(),
            body.emoji.as_deref(),
        )
        .await
        .map_err(to_api_error)?)
}

async fn post_seen(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
) -> ApiResult<HermesActionResponse> {
    let performed = state.service.mark_seen(&profile, &session_id).map_err(to_api_error)?;
    ok(HermesActionResponse {
        performed,
        detail: None,
    })
}

async fn post_handoff(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Json(body): Json<HermesHandoffRequest>,
) -> ApiResult<HermesHandoffStateDto> {
    ok(state
        .service
        .handoff(&user.id, &profile, &session_id, body.platform.as_deref())
        .await
        .map_err(to_api_error)?)
}

async fn get_handoff(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
) -> ApiResult<HermesHandoffStateDto> {
    ok(state
        .service
        .handoff_state(&profile, &session_id)
        .await
        .map_err(to_api_error)?)
}

#[derive(Debug, Deserialize)]
struct MediaQuery {
    path: String,
    #[serde(default)]
    download: Option<String>,
}

/// `GET …/threads/{id}/media?path=&download=1`: a file the agent delivered on
/// this thread. Range requests are honoured (video seeking).
async fn get_media(
    State(state): State<HermesRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((profile, session_id)): Path<(String, String)>,
    Query(query): Query<MediaQuery>,
    request: Request,
) -> Result<Response, ApiError> {
    let file = state
        .service
        .media_file(&profile, &session_id, &query.path)
        .await
        .map_err(to_api_error)?;
    let mut response = ServeFile::new_with_mime(
        &file.path,
        &file
            .content_type
            .parse()
            .map_err(|_| ApiError::Internal("bad content type".into()))?,
    )
    .oneshot(request)
    .await
    .map_err(|_| ApiError::Internal("could not read the file".into()))?
    .into_response();
    let forced = query.download.as_deref().is_some_and(|v| v == "1" || v == "true");
    let disposition = if file.inline && !forced { "inline" } else { "attachment" };
    // RFC 6266 / 5987: ASCII fallback plus the UTF-8 name.
    let ascii: String = file
        .name
        .chars()
        .map(|c| {
            if c.is_ascii_graphic() && c != '"' && c != '\\' || c == ' ' {
                c
            } else {
                '_'
            }
        })
        .collect();
    let value = format!(
        "{disposition}; filename=\"{ascii}\"; filename*=UTF-8''{}",
        crate::media::percent_encode(&file.name)
    );
    let headers = response.headers_mut();
    if let Ok(value) = HeaderValue::from_str(&value) {
        headers.insert(header::CONTENT_DISPOSITION, value);
    }
    headers.insert(header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    headers.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; img-src 'self'; media-src 'self'; sandbox"),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("private, max-age=300"));
    Ok(response)
}

/// `POST /api/hermes/agents/{profile}/attachments` (multipart field `file`).
async fn post_attachment(
    State(state): State<HermesRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(profile): Path<String>,
    mut multipart: Multipart,
) -> ApiResult<HermesAttachmentDto> {
    let invalid = |m: &str| to_api_error(HermesError::InvalidInput(m.to_string()));
    while let Some(field) = multipart.next_field().await.map_err(|_| invalid("unreadable upload"))? {
        if field.name() != Some("file") {
            continue;
        }
        let name = field.file_name().unwrap_or("file").to_string();
        let bytes = field
            .bytes()
            .await
            .map_err(|_| invalid("the upload is too large or was interrupted"))?;
        return ok(state
            .service
            .stage_attachment(&user.id, &profile, &name, bytes.to_vec())
            .await
            .map_err(to_api_error)?);
    }
    Err(invalid("no file in the upload"))
}
