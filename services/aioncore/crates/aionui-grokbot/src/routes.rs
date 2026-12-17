#![allow(clippy::disallowed_types)]

//! Routes: request/response transformation only. Reading lives in `service.rs`.

use aionui_api_types::{
    ApiResponse, GrokBotControlActionResponse, GrokBotCreateAgentRequest, GrokBotCreateAgentResponse,
    GrokBotReactRequest, GrokBotReactResultDto, GrokBotReadResponse, GrokBotRosterResponse, GrokBotSendMessageRequest,
    GrokBotSendResultDto, GrokBotStatusResponse, GrokBotTranscriptResponse,
};
use aionui_auth::CurrentUser;
use aionui_common::{ApiError, now_ms};
use axum::extract::{Path, Request, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Extension, Json, Router};

use crate::access::{DISABLED_CODE, OWNER_ONLY_CODE};
use crate::control::ControlError;
use crate::domain::{FileDownload, GrokBotError};
use crate::dto::{agent_dto, control_dto, roster_dto, transcript_dto};
use crate::files;
use crate::state::GrokBotRouterState;

/// The whole mirror is machine-local: the host reads Grok Bot's store for the
/// OS user it runs as. Layers, outermost first: the app's auth middleware
/// (sign-in required) and CSRF layer, then [`require_enabled`] (the host's
/// "Link Grok Bot" switch), then [`owner_only`] (the host owner's account
/// alone), then [`note_viewer`].
pub fn grokbot_routes(state: GrokBotRouterState) -> Router {
    Router::new()
        .route("/api/grokbot/status", get(get_status))
        .route("/api/grokbot/roster", get(get_roster))
        .route("/api/grokbot/agents", post(post_create_agent))
        .route("/api/grokbot/agents/{id}/transcript", get(get_transcript))
        .route("/api/grokbot/agents/{id}/message", post(post_message))
        .route("/api/grokbot/agents/{id}/read", post(post_mark_read))
        .route(
            "/api/grokbot/agents/{id}/messages/{entry}/reaction",
            post(post_reaction),
        )
        .route("/api/grokbot/agents/{id}/messages/{entry}/files/{index}", get(get_file))
        .route("/api/grokbot/control/enable", post(post_control_enable))
        .route("/api/grokbot/control/open-window", post(post_control_open_window))
        .route_layer(middleware::from_fn_with_state(state.clone(), note_viewer))
        .route_layer(middleware::from_fn_with_state(state.clone(), owner_only))
        .route_layer(middleware::from_fn_with_state(state.clone(), require_enabled))
        .with_state(state)
}

/// While the integration is switched off, every route is refused.
async fn require_enabled(State(state): State<GrokBotRouterState>, request: Request, next: Next) -> Response {
    if !state.service.is_enabled() {
        return ApiError::coded(
            StatusCode::FORBIDDEN,
            DISABLED_CODE,
            "Grok Bot is not linked on this host.",
            None,
        )
        .into_response();
    }
    next.run(request).await
}

/// The mirror is the host owner's: any other account is refused, and so is
/// never noted as a viewer, so it receives no `grokbot.*` push either.
async fn owner_only(State(state): State<GrokBotRouterState>, request: Request, next: Next) -> Response {
    let allowed = match request.extensions().get::<CurrentUser>() {
        Some(user) => state.owner.is_host_owner(&user.id).await,
        None => false,
    };
    if !allowed {
        tracing::info!(code = OWNER_ONLY_CODE, "grokbot: request refused");
        return ApiError::coded(
            StatusCode::FORBIDDEN,
            OWNER_ONLY_CODE,
            "Grok Bot is available only to this host's owner.",
            None,
        )
        .into_response();
    }
    next.run(request).await
}

/// Remember who uses the Grok Bots tab, so the watcher's pushes reach them
/// (the WebSocket bridge only delivers events that name a user).
async fn note_viewer(State(state): State<GrokBotRouterState>, request: Request, next: Next) -> Response {
    if let Some(user) = request.extensions().get::<CurrentUser>() {
        state.service.note_viewer(&user.id);
    }
    next.run(request).await
}

/// Map a domain error to its HTTP status, keeping the stable `GROKBOT_*` code.
pub fn to_api_error(error: GrokBotError) -> ApiError {
    let message = format!("{}: {error}", error.code());
    match error {
        GrokBotError::StoreMissing(_) | GrokBotError::UnknownAgent(_) => ApiError::NotFound(message),
        GrokBotError::EntryMissing(_) => ApiError::Conflict(message),
        GrokBotError::Malformed { .. } | GrokBotError::Io(_) => ApiError::Internal(message),
    }
}

/// Control failures are the user's to fix (relaunch, open a window), so they are
/// conflicts rather than server faults.
pub fn to_control_api_error(error: ControlError) -> ApiError {
    let message = format!("{}: {error}", error.code());
    match error {
        ControlError::EntryNotFound(_) | ControlError::FileRefused => ApiError::NotFound(message),
        ControlError::Store(GrokBotError::UnknownAgent(_)) => ApiError::NotFound(message),
        ControlError::NotActionable(_) | ControlError::InvalidInput(_) => ApiError::BadRequest(message),
        ControlError::FileTooLarge(_) => ApiError::PayloadTooLarge(message),
        _ => ApiError::Conflict(message),
    }
}

type ApiResult<T> = Result<Json<ApiResponse<T>>, ApiError>;

async fn get_status(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<GrokBotStatusResponse> {
    let store = state.service.store();
    let control = state.service.control();
    let account_slot = store.account_slot().ok().flatten();

    Ok(Json(ApiResponse::ok(GrokBotStatusResponse {
        store_present: store.exists(),
        store_dir: store.dir().display().to_string(),
        account_slot,
        control: control_dto(&control),
        checked_at_ms: now_ms(),
        push_events: state.service.pushes_events(),
    })))
}

async fn get_roster(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<GrokBotRosterResponse> {
    let roster = state.service.roster().map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(roster_dto(roster))))
}

async fn get_transcript(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path(id): Path<String>,
) -> ApiResult<GrokBotTranscriptResponse> {
    let transcript = state.service.transcript(&id).map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(transcript_dto(transcript))))
}

/// Drive the app's own composer. `landed: false` is a first-class answer, not an
/// error: the app accepted the keystroke but has not confirmed it on disk yet.
async fn post_message(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(body): Json<GrokBotSendMessageRequest>,
) -> ApiResult<GrokBotSendResultDto> {
    let reply_to = body.reply_to.as_deref().map(str::trim).filter(|id| !id.is_empty());
    let outcome = match reply_to {
        Some(entry) => state.service.send_reply(&id, &body.text, entry).await,
        None => state.service.send_message(&id, &body.text).await,
    }
    .map_err(to_control_api_error)?;
    Ok(Json(ApiResponse::ok(GrokBotSendResultDto {
        agent_id: outcome.agent_id,
        landed: outcome.landed,
        seq: outcome.seq,
        opened_agent: outcome.opened_agent,
        waited_ms: outcome.waited_ms,
        reply_mode: outcome.reply_mode.map(|mode| mode.as_str().to_string()),
    })))
}

/// Relaunch Grok Bot with a debugger socket. Interrupts the app for a few
/// seconds; already-controllable is a no-op.
async fn post_control_enable(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<GrokBotControlActionResponse> {
    let was_controllable = state.service.control().controllable;
    state.service.enable_control().await.map_err(to_control_api_error)?;
    let control = state.service.control();
    Ok(Json(ApiResponse::ok(GrokBotControlActionResponse {
        performed: !was_controllable,
        detail: if was_controllable {
            "Grok Bot was already controllable".to_string()
        } else {
            "Grok Bot relaunched with a debugger socket".to_string()
        },
        control: control_dto(&control),
    })))
}

/// Ask the app for a window. Cheaper than a relaunch, and the fix for the app
/// quietly running with zero windows.
async fn post_control_open_window(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
) -> ApiResult<GrokBotControlActionResponse> {
    let had_window = state.service.control().window_present;
    state.service.open_window().map_err(to_control_api_error)?;
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    let control = state.service.control();
    Ok(Json(ApiResponse::ok(GrokBotControlActionResponse {
        performed: !had_window,
        detail: if had_window {
            "Grok Bot already had a window".to_string()
        } else {
            "Asked Grok Bot to open a window".to_string()
        },
        control: control_dto(&control),
    })))
}

/// Create a bot by driving Grok Bot's own "New Bot" dialog. The app owns the
/// record, so the response carries the row the app actually minted.
async fn post_create_agent(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Json(body): Json<GrokBotCreateAgentRequest>,
) -> ApiResult<GrokBotCreateAgentResponse> {
    let agent = state
        .service
        .create_agent(&body.name, body.section_id.as_deref())
        .await
        .map_err(to_control_api_error)?;
    let detail = format!("created bot {}", agent.name);
    Ok(Json(ApiResponse::ok(GrokBotCreateAgentResponse {
        agent: agent_dto(agent),
        detail,
    })))
}

/// Clear a bot's unread badge. Read state is the app's, so we nudge the view and
/// report whether it agreed; `performed: false` is an answer, not an error.
async fn post_mark_read(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path(id): Path<String>,
) -> ApiResult<GrokBotReadResponse> {
    let performed = state.service.mark_read(&id).await.map_err(to_control_api_error)?;
    Ok(Json(ApiResponse::ok(GrokBotReadResponse {
        agent_id: id,
        performed,
        detail: if performed {
            "bot marked read".to_string()
        } else {
            "bot still shows unread; open it in Grok Bot".to_string()
        },
    })))
}

/// Toggle the user's reaction on a message, through the app's own menu.
/// `landed: false` is an answer, not an error, as with a send.
async fn post_reaction(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((id, entry)): Path<(String, String)>,
    Json(body): Json<GrokBotReactRequest>,
) -> ApiResult<GrokBotReactResultDto> {
    let outcome = state
        .service
        .react(&id, &entry, &body.emoji)
        .await
        .map_err(to_control_api_error)?;
    Ok(Json(ApiResponse::ok(GrokBotReactResultDto {
        agent_id: outcome.agent_id,
        entry_id: outcome.entry_id,
        emoji: outcome.emoji,
        now_mine: outcome.now_mine,
        landed: outcome.landed,
        waited_ms: outcome.waited_ms,
    })))
}

/// `GET …/messages/{entry}/files/{index}`: a file the message carries, read
/// through Grok Bot. Always an attachment, never rendered on Uriel's origin.
async fn get_file(
    State(state): State<GrokBotRouterState>,
    Extension(_user): Extension<CurrentUser>,
    Path((id, entry, index)): Path<(String, String, u32)>,
) -> Result<Response, ApiError> {
    let file = state
        .service
        .file(&id, &entry, index)
        .await
        .map_err(to_control_api_error)?;
    Ok(file_response(file))
}

fn file_response(file: FileDownload) -> Response {
    let FileDownload {
        name,
        content_type,
        bytes,
    } = file;
    let mut response = bytes.into_response();
    let headers = response.headers_mut();
    if let Ok(value) = HeaderValue::from_str(&content_type) {
        headers.insert(header::CONTENT_TYPE, value);
    }
    if let Ok(value) = HeaderValue::from_str(&content_disposition(&name)) {
        headers.insert(header::CONTENT_DISPOSITION, value);
    }
    headers.insert(header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    headers.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; sandbox"),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("private, no-store"));
    response
}

/// RFC 6266 / 5987: an ASCII fallback plus the UTF-8 name, as the Hermes media
/// route sends it.
fn content_disposition(name: &str) -> String {
    let ascii: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_graphic() && c != '"' && c != '\\' || c == ' ' {
                c
            } else {
                '_'
            }
        })
        .collect();
    format!(
        "attachment; filename=\"{ascii}\"; filename*=UTF-8''{}",
        files::percent_encode(name)
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    use axum::body::Body;
    use axum::http::Request as HttpRequest;
    use http_body_util::BodyExt;
    use serde_json::{Value, json};
    use tower::ServiceExt;

    use crate::events::BroadcastSink;
    use crate::events::tests::FakeBus;
    use crate::service::GrokBotService;
    use crate::store::Store;
    use aionui_auth::FixedOwner;

    const OWNER: &str = "owner-1";

    /// Every route the mirror serves, with a method and a concrete path.
    const ROUTES: &[(&str, &str)] = &[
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

    /// The mirror over an empty temp store (no app, no debugger socket), behind
    /// a stand-in for the app's auth middleware that signs in `x-test-user`.
    fn app(name: &str) -> (Router, Arc<GrokBotService>, Arc<FakeBus>) {
        let dir = std::env::temp_dir().join(format!("grokbot-routes-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("sand-client-persistence")).unwrap();
        let bus = Arc::new(FakeBus::default());
        let service = Arc::new(GrokBotService::with_sink(
            Store::at(dir.join("sand-client-persistence")),
            Arc::new(BroadcastSink::new(bus.clone())),
        ));
        let router = grokbot_routes(GrokBotRouterState {
            service: service.clone(),
            owner: Arc::new(FixedOwner(Some(OWNER.into()))),
        })
        .layer(middleware::from_fn(|mut request: Request, next: Next| async move {
            let id = request
                .headers()
                .get("x-test-user")
                .and_then(|v| v.to_str().ok())
                .map(str::to_string);
            if let Some(id) = id {
                let mut user = CurrentUser::local_default();
                user.id = id;
                request.extensions_mut().insert(user);
            }
            next.run(request).await
        }));
        (router, service, bus)
    }

    fn request(method: &str, path: &str, user: &str) -> Request {
        HttpRequest::builder()
            .method(method)
            .uri(path)
            .header("x-test-user", user)
            .header("content-type", "application/json")
            .body(Body::from("{}"))
            .unwrap()
    }

    async fn call(router: &Router, method: &str, path: &str, user: &str) -> (StatusCode, Value) {
        let response = router.clone().oneshot(request(method, path, user)).await.unwrap();
        let status = response.status();
        let bytes = response.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    #[tokio::test]
    async fn every_route_is_refused_while_switched_off_and_restored_when_on() {
        let (router, service, bus) = app("switch");
        service.set_enabled(false);
        for (method, path) in ROUTES {
            let (status, body) = call(&router, method, path, OWNER).await;
            assert_eq!(status, StatusCode::FORBIDDEN, "{method} {path}");
            assert_eq!(body["code"], DISABLED_CODE, "{method} {path}");
        }
        assert!(!service.pushes_events(), "the watcher is stopped");
        // Nobody was noted while off, so nothing could be pushed.
        service.sink.emit("grokbot.roster_changed", json!({"roster": {}}));
        assert!(bus.0.lock().unwrap().is_empty());

        // On again, without rebuilding anything.
        service.set_enabled(true);
        assert!(service.pushes_events(), "the watcher runs again");
        let (status, body) = call(&router, "GET", "/api/grokbot/status", OWNER).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(body["data"]["control"]["appRunning"], false);

        service.set_enabled(false);
        let (status, body) = call(&router, "GET", "/api/grokbot/status", OWNER).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        assert_eq!(body["code"], DISABLED_CODE);
    }

    #[tokio::test]
    async fn only_the_host_owner_may_use_the_mirror_or_receive_its_pushes() {
        let (router, service, bus) = app("owner");
        for (method, path) in ROUTES {
            let (status, body) = call(&router, method, path, "someone-else").await;
            assert_eq!(status, StatusCode::FORBIDDEN, "{method} {path}");
            assert_eq!(body["code"], OWNER_ONLY_CODE, "{method} {path}");
        }
        // A request with no signed-in user at all is refused too.
        let response = router
            .clone()
            .oneshot(
                HttpRequest::builder()
                    .uri("/api/grokbot/status")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::FORBIDDEN);

        let (status, _) = call(&router, "GET", "/api/grokbot/status", OWNER).await;
        assert_eq!(status, StatusCode::OK);
        let (status, body) = call(&router, "GET", "/api/grokbot/roster", OWNER).await;
        assert_eq!(status, StatusCode::CONFLICT, "the owner reaches the service: {body}");

        // A roster push goes to the owner alone.
        service.sink.emit("grokbot.roster_changed", json!({"roster": {}}));
        let sent = bus.0.lock().unwrap();
        let users: Vec<&str> = sent.iter().map(|e| e.data["user_id"].as_str().unwrap()).collect();
        assert_eq!(users, vec![OWNER]);
    }

    #[test]
    fn downloads_are_attachments_with_a_safe_name() {
        let response = file_response(FileDownload {
            name: "example \"plan\" é.pdf".into(),
            content_type: "application/pdf".into(),
            bytes: b"%PDF".to_vec(),
        });
        let headers = response.headers();
        assert_eq!(headers[header::CONTENT_TYPE], "application/pdf");
        assert_eq!(headers[header::X_CONTENT_TYPE_OPTIONS], "nosniff");
        let disposition = headers[header::CONTENT_DISPOSITION].to_str().unwrap();
        assert!(disposition.starts_with("attachment; filename=\"example _plan_ _.pdf\""));
        assert!(disposition.ends_with("filename*=UTF-8''example%20%22plan%22%20%C3%A9.pdf"));
    }

    #[test]
    fn control_errors_map_to_http_statuses() {
        assert!(matches!(
            to_control_api_error(ControlError::FileRefused),
            ApiError::NotFound(_)
        ));
        assert!(matches!(
            to_control_api_error(ControlError::EntryNotFound("t1".into())),
            ApiError::NotFound(_)
        ));
        assert!(matches!(
            to_control_api_error(ControlError::InvalidInput("x".into())),
            ApiError::BadRequest(_)
        ));
        assert!(matches!(
            to_control_api_error(ControlError::FileTooLarge(1)),
            ApiError::PayloadTooLarge(_)
        ));
        let ApiError::Conflict(message) = to_control_api_error(ControlError::FileUnavailable("zip".into())) else {
            panic!("expected a conflict");
        };
        assert!(message.starts_with("GROKBOT_FILE_UNAVAILABLE: "));
    }
}
