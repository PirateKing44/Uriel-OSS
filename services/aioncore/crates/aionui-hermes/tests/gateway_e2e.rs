//! End-to-end through the HTTP routes against a fake Hermes gateway: a real
//! same-user control socket and a real WebSocket server that enforce the
//! handshake rules Hermes documents (ticket subprotocol, no Origin header,
//! selected protocol), then speak newline-delimited JSON-RPC.

// tungstenite's handshake callback signature fixes the large `ErrorResponse` error type.
#![allow(clippy::result_large_err)]

use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use aionui_api_types::{HermesAccessMode, WebSocketMessage};
use aionui_auth::{CurrentUser, FixedOwner, RUNTIME_TOKEN_HEADER};
use aionui_hermes::hub::{BroadcastSink, EventSink};
use aionui_hermes::launcher::Launcher;
use aionui_hermes::{HermesRouterState, HermesService, hermes_routes};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::{Extension, Router};
use futures_util::{SinkExt, StreamExt};
use http_body_util::BodyExt;
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, UnixListener};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request as WsRequest, Response as WsResponse};
use tower::ServiceExt;

#[derive(Default)]
struct Recorder(Mutex<Vec<(String, Value)>>);

impl EventSink for Recorder {
    fn emit(&self, name: &str, data: Value) {
        self.0.lock().unwrap().push((name.to_string(), data));
    }
}

/// What the fake gateway saw, for assertions.
#[derive(Default)]
struct Seen {
    calls: Vec<(String, Value)>,
    srq_answers: Vec<Value>,
    handshake_ok: bool,
    /// `session.active_list` rows; `None` answers -32601 like an older gateway.
    active: Option<Value>,
}

async fn fake_control_socket(home: &Path, ws_port: u16) {
    let socket = home.join("gateway.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o600)).unwrap();
    let profile_id = home.to_string_lossy().to_string();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let (read, mut write) = stream.into_split();
            let mut line = String::new();
            BufReader::new(read).read_line(&mut line).await.unwrap();
            let request: Value = serde_json::from_str(&line).unwrap();
            let reply = match request["verb"].as_str() {
                Some("resolve-profile") => json!({"ok": true, "protocol": 1, "id": 1, "result": {
                    "state": "ready", "attachable": true, "update_fenced": false, "control": "self",
                    "install_code_sha": "abc",
                    "endpoint": {"ws_url": format!("ws://127.0.0.1:{ws_port}/api/ws"),
                                 "ws_protocol": "hermes-gateway-v1",
                                 "ticket_protocol_prefix": "hermes-gateway-ticket.",
                                 "profile_id": profile_id, "instance_id": "inst-1", "code_sha": "abc",
                                 "capabilities": ["session-authority-v1"]}}}),
                Some("session-ticket") => json!({"ok": true, "protocol": 1, "id": 1, "result": {
                    "profile_id": profile_id, "instance_id": "inst-1", "runtime_protocol": 1,
                    "ticket": "t1", "expires_in_seconds": 30}}),
                _ => json!({"ok": false, "error": "unknown verb"}),
            };
            write.write_all(format!("{reply}\n").as_bytes()).await.unwrap();
        }
    });
}

async fn fake_gateway(seen: Arc<Mutex<Seen>>, out: String) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let seen = seen.clone();
            let out = out.clone();
            tokio::spawn(async move {
                let check_seen = seen.clone();
                let callback = move |req: &WsRequest, mut resp: WsResponse| -> Result<WsResponse, ErrorResponse> {
                    let offered = req
                        .headers()
                        .get("sec-websocket-protocol")
                        .and_then(|v| v.to_str().ok())
                        .unwrap_or("");
                    let ok = offered.contains("hermes-gateway-v1")
                        && offered.contains("hermes-gateway-ticket.t1")
                        && req.headers().get("origin").is_none();
                    check_seen.lock().unwrap().handshake_ok = ok;
                    if !ok {
                        let mut err = ErrorResponse::new(Some("refused".into()));
                        *err.status_mut() = StatusCode::FORBIDDEN;
                        return Err(err);
                    }
                    resp.headers_mut()
                        .insert("sec-websocket-protocol", "hermes-gateway-v1".parse().unwrap());
                    Ok(resp)
                };
                let Ok(ws) = tokio_tungstenite::accept_hdr_async(tcp, callback).await else {
                    return;
                };
                let (mut sink, mut source) = ws.split();
                let (tx, mut rx) = mpsc::unbounded_channel::<Value>();
                tokio::spawn(async move {
                    while let Some(frame) = rx.recv().await {
                        if sink.send(Message::Text(format!("{frame}\n").into())).await.is_err() {
                            break;
                        }
                    }
                });
                let event = |session: &str, kind: &str, payload: Value| {
                    json!({"jsonrpc": "2.0", "method": "event",
                           "params": {"type": kind, "session_id": session, "payload": payload}})
                };
                tx.send(json!({"jsonrpc": "2.0", "method": "event",
                               "params": {"type": "gateway.ready", "payload": {"replay_epoch": "e1"}}}))
                    .unwrap();
                while let Some(Ok(Message::Text(text))) = source.next().await {
                    for line in text.split('\n').filter(|l| !l.is_empty()) {
                        let frame: Value = serde_json::from_str(line).unwrap();
                        let Some(method) = frame.get("method").and_then(Value::as_str) else {
                            // A response to our server request.
                            seen.lock().unwrap().srq_answers.push(frame.clone());
                            continue;
                        };
                        let id = frame["id"].clone();
                        let params = frame["params"].clone();
                        seen.lock().unwrap().calls.push((method.to_string(), params.clone()));
                        let result = match method {
                            "client.capabilities" => json!({"server_requests": ["approval", "clarify"]}),
                            "gateway.ping" => json!({}),
                            "session.list" => json!({"scope": "stored", "sessions": [
                                {"session_id": "20261119_102103_345103bc", "title": "From Telegram",
                                 "source": "telegram", "started_at": 1795101663.3, "message_count": 4,
                                 "running": false, "pinned": false, "last_reply": "Done"}]}),
                            "session.resume" => json!({"session_id": params["session_id"],
                                "subscription_id": "sub-1", "revision": 7, "execution_generation": 3,
                                "running": false, "prompts": [], "open_requests": []}),
                            "prompt.submit" => {
                                let session = params["session_id"].as_str().unwrap().to_string();
                                tx.send(event(&session, "message.start", json!({"turn_id": "t1"})))
                                    .unwrap();
                                tx.send(event(
                                    &session,
                                    "message.delta",
                                    json!({"text": "PO", "turn_id": "t1", "segment": 0, "offset": 0}),
                                ))
                                .unwrap();
                                tx.send(json!({"jsonrpc": "2.0", "id": "srq-1", "method": "approval",
                                               "params": {"session_id": session, "request_id": "appr-1",
                                                          "command": "rm -rf build", "description": "delete",
                                                          "choices": ["once", "session", "always", "deny"]}}))
                                    .unwrap();
                                tx.send(json!({"jsonrpc": "2.0", "id": "srq-2", "method": "sudo",
                                               "params": {"session_id": session, "command": "sudo ls"}}))
                                    .unwrap();
                                json!({"admission_id": "adm-1", "status": "started", "execution_generation": 3})
                            }
                            "slash.exec" => json!({"type": "exec", "output": "model: gpt-6"}),
                            "session.active_list" if seen.lock().unwrap().active.is_some() => {
                                json!({"sessions": seen.lock().unwrap().active.clone().unwrap()})
                            }
                            // `gateway/session_reactions.py::react`.
                            "message.react" => {
                                let row_id = params["row_id"].as_i64().unwrap_or(41);
                                let reactions = match params["emoji"].as_str() {
                                    Some(emoji) => {
                                        json!([{"emoji": emoji, "author": params["author"], "at": 1795199504.5},
                                                          {"emoji": "🎉", "author": "agent", "at": 1795199000.0, "seen": true}])
                                    }
                                    None => json!([]),
                                };
                                json!({"row_id": row_id, "reactions": reactions})
                            }
                            // Hermes accepts only `oldest` | `latest` (canonical_stored_reads.py).
                            "session.transcript" if params["order"] == "latest" => json!({
                                "session_id": params["session_id"], "reset": true, "next_cursor": "c2",
                                "rows": [{"role": "user", "text": "hi", "timestamp": 1.0, "row_id": 1, "row_kind": "message",
                                          "display_metadata": {"reactions": [{"emoji": "👍", "author": "agent", "at": 2.5}]}},
                                         {"role": "assistant", "timestamp": 2.0, "row_id": 2, "row_kind": "message",
                                          "text": format!("Here you go:\nMEDIA:{out}/a.png\nMEDIA:{out}/page.html\nMEDIA:{out}/.env")}]}),
                            _ => {
                                tx.send(json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "unknown"}}))
                                    .unwrap();
                                continue;
                            }
                        };
                        tx.send(json!({"jsonrpc": "2.0", "id": id, "result": result})).unwrap();
                    }
                }
            });
        }
    });
    port
}

struct Harness {
    app: Router,
    service: Arc<HermesService>,
    seen: Arc<Mutex<Seen>>,
    events: Arc<Recorder>,
    root: std::path::PathBuf,
    out: std::path::PathBuf,
    _dir: tempfile::TempDir,
}

const PNG: &[u8] = b"\x89PNG\r\n\x1a\nfake-image-bytes";

async fn harness(mode: HermesAccessMode) -> Harness {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join(".hermes");
    std::fs::create_dir(&root).unwrap();
    std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o700)).unwrap();
    let root = root.canonicalize().unwrap();
    let out = dir.path().join("out");
    std::fs::create_dir(&out).unwrap();
    let out = out.canonicalize().unwrap();
    std::fs::write(out.join("a.png"), PNG).unwrap();
    std::fs::write(out.join("page.html"), "<script>alert(1)</script>").unwrap();
    std::fs::write(out.join(".env"), "SECRET=1").unwrap();
    std::fs::write(out.join("never-shared.png"), PNG).unwrap();
    let seen = Arc::new(Mutex::new(Seen::default()));
    let port = fake_gateway(seen.clone(), out.to_string_lossy().to_string()).await;
    fake_control_socket(&root, port).await;
    let events = Arc::new(Recorder::default());
    let service = Arc::new(HermesService::new(
        mode,
        Some(root.clone()),
        events.clone(),
        Launcher::new("/nonexistent/hermes".into()),
    ));
    let app = routes_as(&service, CurrentUser::local_default());
    Harness {
        app,
        service,
        seen,
        events,
        root,
        out,
        _dir: dir,
    }
}

/// The routes as seen by `user`, with the local default user as host owner.
fn routes_as(service: &Arc<HermesService>, user: CurrentUser) -> Router {
    hermes_routes(HermesRouterState {
        service: service.clone(),
        owner: Arc::new(FixedOwner(Some(CurrentUser::local_default().id))),
    })
    .layer(Extension(user))
}

fn other_user() -> CurrentUser {
    let mut user = CurrentUser::local_default();
    user.id = "someone-else".into();
    user.username = "someone-else".into();
    user
}

async fn call(app: &Router, method: &str, uri: &str, body: Option<Value>, runtime_token: bool) -> (StatusCode, Value) {
    let mut builder = Request::builder().method(method).uri(uri);
    if runtime_token {
        builder = builder.header(RUNTIME_TOKEN_HEADER, "tok");
    }
    let request = match body {
        Some(body) => builder
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap(),
        None => builder.body(Body::empty()).unwrap(),
    };
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

const THREAD: &str = "/api/hermes/agents/default/threads/20261119_102103_345103bc";

async fn wait_for(mut check: impl FnMut() -> bool) {
    for _ in 0..100 {
        if check() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("condition not met in time");
}

#[tokio::test]
async fn full_flow_through_routes() {
    let h = harness(HermesAccessMode::Full).await;

    let (status, body) = call(&h.app, "GET", "/api/hermes/status", None, false).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["mode"], "full");
    assert_eq!(body["data"]["agents"][0]["profile"], "default");
    assert_eq!(body["data"]["agents"][0]["state"], "ready");
    assert_eq!(body["data"]["agents"][0]["attachable"], true);

    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["threads"][0]["source"], "telegram");
    assert!(h.seen.lock().unwrap().handshake_ok);
    {
        let seen = h.seen.lock().unwrap();
        assert_eq!(seen.calls[0].0, "client.capabilities");
        assert_eq!(seen.calls[0].1, json!({"server_requests": true}));
    }

    let (status, body) = call(&h.app, "GET", &format!("{THREAD}/transcript?limit=2"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["rows"][0]["text"], "hi");
    assert_eq!(body["data"]["nextCursor"], "c2");

    let (status, body) = call(&h.app, "POST", &format!("{THREAD}/open"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["executionState"], "idle");

    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "hello", "clientId": "c-1"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["kind"], "prompt");
    assert_eq!(body["data"]["admissionId"], "adm-1");
    {
        let seen = h.seen.lock().unwrap();
        let submit = seen.calls.iter().find(|(m, _)| m == "prompt.submit").unwrap();
        assert_eq!(submit.1["submission_id"], "c-1");
        assert!(submit.1.get("yolo").is_none());
    }

    // Live events and the approval land in the buffer and on the push channel.
    let events = h.events.clone();
    wait_for(|| events.0.lock().unwrap().iter().any(|(n, _)| n == "hermes.promptOpened")).await;
    let (_, body) = call(&h.app, "GET", &format!("{THREAD}/events?after=0"), None, false).await;
    let types: Vec<String> = body["data"]["events"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["type"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(types, vec!["message.start", "message.delta", "uriel.promptOpened"]);
    let prompt = &body["data"]["events"][2]["payload"];
    assert_eq!(prompt["promptId"], "appr-1");
    assert_eq!(prompt["choices"], json!(["once", "session", "deny"]));

    // The sudo request is declined fast, never surfaced.
    let seen = h.seen.clone();
    wait_for(|| seen.lock().unwrap().srq_answers.iter().any(|a| a["id"] == "srq-2")).await;
    {
        let seen = h.seen.lock().unwrap();
        let sudo = seen.srq_answers.iter().find(|a| a["id"] == "srq-2").unwrap();
        assert_eq!(sudo["error"]["code"], -32601);
    }

    // "always" is refused even if a client sends it.
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/respond"),
        Some(json!({"promptId": "appr-1", "choice": "always"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");

    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/respond"),
        Some(json!({"promptId": "appr-1", "choice": "once"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    wait_for(|| seen.lock().unwrap().srq_answers.iter().any(|a| a["id"] == "srq-1")).await;
    {
        let seen = h.seen.lock().unwrap();
        let answer = seen.srq_answers.iter().find(|a| a["id"] == "srq-1").unwrap();
        assert_eq!(answer["result"], json!({"choice": "once"}));
    }
    let (status, _) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/respond"),
        Some(json!({"promptId": "appr-1", "choice": "once"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND, "an answered prompt is gone");

    // Slash commands run through slash.exec; blocked ones never reach Hermes.
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "/model"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["kind"], "command");
    assert_eq!(body["data"]["output"], "model: gpt-6");
    let calls_before = h.seen.lock().unwrap().calls.len();
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "/yolo"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert!(body.to_string().contains("HERMES_REFUSED"), "{body}");
    assert_eq!(h.seen.lock().unwrap().calls.len(), calls_before);
}

#[tokio::test]
async fn runtime_tokens_are_refused_everywhere() {
    let h = harness(HermesAccessMode::Full).await;
    for (method, uri, body) in [
        ("GET", "/api/hermes/status".to_string(), None),
        ("POST", format!("{THREAD}/message"), Some(json!({"text": "hi"}))),
        ("POST", "/api/hermes/agents/default/start".to_string(), None),
    ] {
        let (status, body) = call(&h.app, method, &uri, body, true).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{uri}");
        assert!(body.to_string().contains("HERMES_HUMAN_ONLY"), "{body}");
    }
    assert!(h.seen.lock().unwrap().calls.is_empty(), "nothing reached Hermes");
}

#[tokio::test]
async fn read_only_mode_blocks_writes_but_not_reads() {
    let h = harness(HermesAccessMode::ReadOnly).await;
    let (status, _) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "hi"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(body.to_string().contains("HERMES_READ_ONLY"), "{body}");
}

#[tokio::test]
async fn bad_inputs_are_rejected_with_codes() {
    let h = harness(HermesAccessMode::Full).await;
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/nobody/threads", None, false).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(body.to_string().contains("HERMES_UNKNOWN_PROFILE"), "{body}");
    let (status, body) = call(
        &h.app,
        "POST",
        "/api/hermes/agents/default/threads/bad%20id/message",
        Some(json!({"text": "hi"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(body.to_string().contains("HERMES_INVALID_INPUT"), "{body}");
    let (status, _) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "   "})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/handoff"),
        Some(json!({"platform": "../tg"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

async fn raw(app: &Router, request: Request<Body>) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response.into_body().collect().await.unwrap().to_bytes().to_vec();
    (status, headers, bytes)
}

fn get(uri: &str) -> Request<Body> {
    Request::builder().uri(uri).body(Body::empty()).unwrap()
}

#[tokio::test]
async fn delivered_files_are_served_and_nothing_else() {
    let h = harness(HermesAccessMode::Full).await;
    let (status, body) = call(&h.app, "GET", &format!("{THREAD}/transcript"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let row = &body["data"]["rows"][1];
    assert_eq!(
        row["text"],
        "Here you go:\n![a.png](media:0)\n[page.html](media:1)\n[.env](media:2)"
    );
    let url = |i: usize| row["media"][i]["url"].as_str().unwrap().to_string();

    // A delivered image renders inline with the safety headers.
    let (status, headers, bytes) = raw(&h.app, get(&url(0))).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(bytes, PNG);
    assert_eq!(headers["content-type"], "image/png");
    assert!(headers["content-disposition"].to_str().unwrap().starts_with("inline"));
    assert_eq!(headers["x-content-type-options"], "nosniff");
    assert!(headers["content-security-policy"].to_str().unwrap().contains("sandbox"));
    let (_, headers, _) = raw(&h.app, get(&format!("{}&download=1", url(0)))).await;
    assert!(
        headers["content-disposition"]
            .to_str()
            .unwrap()
            .starts_with("attachment")
    );

    // Scriptable types are never served inline.
    let (status, headers, _) = raw(&h.app, get(&url(1))).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["content-type"], "application/octet-stream");
    assert!(
        headers["content-disposition"]
            .to_str()
            .unwrap()
            .starts_with("attachment")
    );

    // Credential files are refused even when the agent "delivered" them.
    let (status, _, bytes) = raw(&h.app, get(&url(2))).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(String::from_utf8_lossy(&bytes).contains("HERMES_MEDIA_NOT_SHARED"));

    // A real file the agent never delivered on this thread is refused.
    let other = h.out.join("never-shared.png");
    let uri = format!(
        "{THREAD}/media?path={}",
        aionui_hermes::media::percent_encode(&other.to_string_lossy())
    );
    let (status, _, _) = raw(&h.app, get(&uri)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    // …and so is a path outside every thread, like a system file.
    let (status, _, _) = raw(&h.app, get(&format!("{THREAD}/media?path=%2Fetc%2Fpasswd"))).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

fn multipart(name: &str, bytes: &[u8]) -> Request<Body> {
    let boundary = "XBOUNDARYX";
    let mut body = format!(
        "--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{name}\"\r\nContent-Type: application/octet-stream\r\n\r\n"
    )
    .into_bytes();
    body.extend_from_slice(bytes);
    body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    Request::builder()
        .method("POST")
        .uri("/api/hermes/agents/default/attachments")
        .header("content-type", format!("multipart/form-data; boundary={boundary}"))
        .body(Body::from(body))
        .unwrap()
}

#[tokio::test]
async fn uploads_stage_and_send_as_hermes_attachments() {
    let h = harness(HermesAccessMode::Full).await;
    let (status, _, bytes) = raw(&h.app, multipart("photo.heic", PNG)).await;
    assert_eq!(status, StatusCode::OK, "{}", String::from_utf8_lossy(&bytes));
    let staged: Value = serde_json::from_slice(&bytes).unwrap();
    let id = staged["data"]["id"].as_str().unwrap().to_string();
    assert_eq!(staged["data"]["kind"], "image");
    assert_eq!(staged["data"]["mime"], "image/png");
    assert!(h.root.join(format!("cache/images/uriel-{id}.png")).is_file());

    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "", "attachmentIds": [id]})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    {
        let seen = h.seen.lock().unwrap();
        let submit = seen.calls.iter().rev().find(|(m, _)| m == "prompt.submit").unwrap();
        assert_eq!(submit.1["attachments"][0]["mime"], "image/png");
        assert!(submit.1["attachments"][0]["path"].as_str().unwrap().ends_with(".png"));
        assert_eq!(submit.1["text"], "See the attached file(s).");
    }
    // Single use.
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "again", "attachmentIds": [id]})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");

    // Uploads are refused to runtime tokens like every other route.
    let mut request = multipart("x.png", PNG);
    request
        .headers_mut()
        .insert(RUNTIME_TOKEN_HEADER, "tok".parse().unwrap());
    let (status, _, _) = raw(&h.app, request).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

/// An iPhone HEIC photo through the real route: staged and submitted as JPEG,
/// because Hermes's prompt attachments only admit png/jpeg/gif/webp.
#[cfg(target_os = "macos")]
#[tokio::test]
async fn a_heic_upload_reaches_hermes_as_jpeg() {
    let heic = aionui_runtime::heif::sample_heic_for_tests()
        .await
        .expect("sips writes HEIC on macOS");
    assert_eq!(&heic[4..12], b"ftypheic");

    let h = harness(HermesAccessMode::Full).await;
    let (status, _, bytes) = raw(&h.app, multipart("IMG_0001.HEIC", &heic)).await;
    assert_eq!(status, StatusCode::OK, "{}", String::from_utf8_lossy(&bytes));
    let staged: Value = serde_json::from_slice(&bytes).unwrap();
    let id = staged["data"]["id"].as_str().unwrap().to_string();
    assert_eq!(staged["data"]["kind"], "image");
    assert_eq!(staged["data"]["mime"], "image/jpeg");
    assert_eq!(staged["data"]["name"], "IMG_0001.jpg");
    let on_disk = std::fs::read(h.root.join(format!("cache/images/uriel-{id}.jpg"))).unwrap();
    assert!(on_disk.starts_with(&[0xFF, 0xD8, 0xFF]), "the staged file is JPEG");

    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/message"),
        Some(json!({"text": "what is this?", "attachmentIds": [id]})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let seen = h.seen.lock().unwrap();
    let submit = seen.calls.iter().rev().find(|(m, _)| m == "prompt.submit").unwrap();
    assert_eq!(submit.1["attachments"][0]["mime"], "image/jpeg");
    assert!(submit.1["attachments"][0]["path"].as_str().unwrap().ends_with(".jpg"));
}

#[tokio::test]
async fn reactions_show_on_rows_and_are_set_as_the_user() {
    let h = harness(HermesAccessMode::Full).await;
    let (status, body) = call(&h.app, "GET", &format!("{THREAD}/transcript"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["data"]["rows"][0]["reactions"],
        json!([{"emoji": "👍", "author": "agent", "atMs": 2500}])
    );
    assert!(body["data"]["rows"][1].get("reactions").is_none(), "omitted when empty");

    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/react"),
        Some(json!({"rowId": 7, "emoji": " ❤️ "})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["rowId"], 7);
    assert_eq!(
        body["data"]["reactions"],
        json!([{"emoji": "❤️", "author": "user", "atMs": 1_795_199_504_500_i64},
               {"emoji": "🎉", "author": "agent", "atMs": 1_795_199_000_000_i64}])
    );
    {
        let seen = h.seen.lock().unwrap();
        let methods: Vec<&str> = seen.calls.iter().map(|(m, _)| m.as_str()).collect();
        let react_at = methods.iter().position(|m| *m == "message.react").unwrap();
        assert!(
            methods[..react_at].contains(&"session.resume"),
            "the session is attached first: {methods:?}"
        );
        assert_eq!(
            seen.calls[react_at].1,
            json!({"session_id": "20261119_102103_345103bc", "row_id": 7, "emoji": "❤️", "author": "user"})
        );
    }

    // Clearing the newest assistant row's reaction: `emoji: null` is sent.
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/react"),
        Some(json!({"newestRole": "assistant", "emoji": null})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["reactions"], json!([]));
    {
        let seen = h.seen.lock().unwrap();
        let (_, params) = seen.calls.iter().rev().find(|(m, _)| m == "message.react").unwrap();
        assert_eq!(params["newest_role"], "assistant");
        assert!(params["emoji"].is_null() && params.get("row_id").is_none());
        assert_eq!(params["author"], "user");
    }

    // Invalid requests never reach Hermes.
    let calls_before = h.seen.lock().unwrap().calls.len();
    for bad in [
        json!({"emoji": "👍"}),
        json!({"rowId": 7, "newestRole": "user", "emoji": "👍"}),
        json!({"rowId": 0, "emoji": "👍"}),
        json!({"newestRole": "tool", "emoji": "👍"}),
        json!({"rowId": 7, "emoji": "a b"}),
        json!({"rowId": 7, "emoji": "x".repeat(17)}),
    ] {
        let (status, body) = call(&h.app, "POST", &format!("{THREAD}/react"), Some(bad.clone()), false).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad} -> {body}");
    }
    assert_eq!(h.seen.lock().unwrap().calls.len(), calls_before);
}

#[tokio::test]
async fn reacting_is_refused_in_read_only_mode() {
    let h = harness(HermesAccessMode::ReadOnly).await;
    let (status, body) = call(
        &h.app,
        "POST",
        &format!("{THREAD}/react"),
        Some(json!({"rowId": 7, "emoji": "👍"})),
        false,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(body.to_string().contains("HERMES_READ_ONLY"), "{body}");
    assert!(h.seen.lock().unwrap().calls.is_empty());
}

#[tokio::test]
async fn thread_list_shows_live_running_and_waiting() {
    let h = harness(HermesAccessMode::Full).await;
    // An older gateway without `session.active_list`: the stored rows as they are.
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["threads"][0]["running"], false);
    assert_eq!(body["data"]["threads"][0]["waiting"], false);

    h.seen.lock().unwrap().active = Some(json!([
        {"id": "20261119_102103_345103bc", "session_key": "20261119_102103_345103bc",
         "status": "waiting", "title": "From Telegram"}]));
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["threads"][0]["running"], true);
    assert_eq!(body["data"]["threads"][0]["waiting"], true);
    // The tracker learned it from the same answer.
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(body["data"]["threads"][0]["state"], "waiting");
}

#[tokio::test]
async fn activity_tracks_working_completed_and_seen() {
    let h = harness(HermesAccessMode::Full).await;
    let (status, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["threads"], json!([]));

    h.seen.lock().unwrap().active = Some(json!([
        {"id": "20261119_102103_345103bc", "session_key": "20261119_102103_345103bc",
         "status": "working", "title": "From Telegram"},
        {"id": "s-idle", "session_key": "s-idle", "status": "idle", "title": "Quiet"}]));
    h.service.poll_activity_once().await;
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    let threads = body["data"]["threads"].as_array().unwrap();
    assert_eq!(threads.len(), 1, "{body}");
    assert_eq!(threads[0]["profile"], "default");
    assert_eq!(threads[0]["sessionId"], "20261119_102103_345103bc");
    assert_eq!(threads[0]["state"], "working");
    assert_eq!(threads[0]["title"], "From Telegram");

    h.seen.lock().unwrap().active = Some(json!([]));
    let pushes_before = h.events.0.lock().unwrap().len();
    h.service.poll_activity_once().await;
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(body["data"]["threads"][0]["state"], "completed");
    {
        let events = h.events.0.lock().unwrap();
        let pushed: Vec<&(String, Value)> = events[pushes_before..]
            .iter()
            .filter(|(n, _)| n == "hermes.activityChanged")
            .collect();
        assert_eq!(pushed.len(), 1);
        assert_eq!(pushed[0].1["threads"][0]["state"], "completed");
        assert!(pushed[0].1["checkedAtMs"].is_i64());
    }
    // No change, no push.
    let pushes_before = h.events.0.lock().unwrap().len();
    h.service.poll_activity_once().await;
    assert!(
        !h.events.0.lock().unwrap()[pushes_before..]
            .iter()
            .any(|(n, _)| n == "hermes.activityChanged")
    );

    let (status, body) = call(&h.app, "POST", &format!("{THREAD}/seen"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["performed"], true);
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(body["data"]["threads"], json!([]));
    let (_, body) = call(&h.app, "POST", &format!("{THREAD}/seen"), None, false).await;
    assert_eq!(body["data"]["performed"], false);

    // Opening a finished thread clears it too.
    h.seen.lock().unwrap().active = Some(json!([{"id": "20261119_102103_345103bc", "status": "starting"}]));
    h.service.poll_activity_once().await;
    h.seen.lock().unwrap().active = Some(json!([]));
    h.service.poll_activity_once().await;
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(body["data"]["threads"][0]["state"], "completed");
    let (status, _) = call(&h.app, "POST", &format!("{THREAD}/open"), None, false).await;
    assert_eq!(status, StatusCode::OK);
    let (_, body) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(body["data"]["threads"], json!([]));
}

#[tokio::test]
async fn activity_is_readable_in_read_only_and_refused_when_off() {
    let h = harness(HermesAccessMode::ReadOnly).await;
    let (status, _) = call(&h.app, "GET", "/api/hermes/activity", None, false).await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = call(&h.app, "POST", &format!("{THREAD}/seen"), None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["performed"], false);

    let h = harness(HermesAccessMode::Off).await;
    for (method, uri) in [
        ("GET", "/api/hermes/activity".to_string()),
        ("POST", format!("{THREAD}/seen")),
    ] {
        let (status, body) = call(&h.app, method, &uri, None, false).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{uri}");
        assert!(body.to_string().contains("HERMES_DISABLED"), "{body}");
    }
}

#[tokio::test]
async fn the_link_switch_turns_every_route_off_and_back_on_at_runtime() {
    let h = harness(HermesAccessMode::Full).await;
    // Attach first, so there is a live gateway connection for the switch to close.
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let attached_calls = h.seen.lock().unwrap().calls.len();
    assert!(attached_calls > 0);

    h.service.set_enabled(false);
    let agents = "/api/hermes/agents/default";
    let routes: Vec<(&str, String)> = vec![
        ("GET", "/api/hermes/activity".into()),
        ("POST", format!("{agents}/start")),
        ("GET", format!("{agents}/commands")),
        ("GET", format!("{agents}/threads")),
        ("POST", format!("{agents}/threads")),
        ("POST", format!("{agents}/attachments")),
        ("GET", format!("{THREAD}/transcript")),
        ("POST", format!("{THREAD}/open")),
        ("GET", format!("{THREAD}/events")),
        ("POST", format!("{THREAD}/message")),
        ("POST", format!("{THREAD}/interrupt")),
        ("POST", format!("{THREAD}/respond")),
        ("POST", format!("{THREAD}/rename")),
        ("POST", format!("{THREAD}/archive")),
        ("POST", format!("{THREAD}/react")),
        ("POST", format!("{THREAD}/seen")),
        ("GET", format!("{THREAD}/handoff")),
        ("POST", format!("{THREAD}/handoff")),
        ("GET", format!("{THREAD}/media?path=/tmp/a.png")),
    ];
    for (method, uri) in &routes {
        // Even a body that would not parse is refused by the switch first.
        let body = (*method == "POST").then(|| json!({}));
        let (status, body) = call(&h.app, method, uri, body, false).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "HERMES_DISABLED", "{method} {uri}: {body}");
    }
    // The status route answers as `Off` mode does, without probing a gateway.
    let (status, body) = call(&h.app, "GET", "/api/hermes/status", None, false).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["mode"], "off");
    assert_eq!(body["data"]["agents"], json!([]));
    assert!(!h.service.tracks_activity());

    // Closing the gateway link pushes nothing to clients while off.
    let pushed = h.events.0.lock().unwrap().len();
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(h.events.0.lock().unwrap().len(), pushed, "nothing is pushed while off");
    assert_eq!(
        h.seen.lock().unwrap().calls.len(),
        attached_calls,
        "nothing reached Hermes while off"
    );

    // On again, without rebuilding anything.
    h.service.set_enabled(true);
    let (_, body) = call(&h.app, "GET", "/api/hermes/status", None, false).await;
    assert_eq!(body["data"]["mode"], "full");
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(h.service.tracks_activity());
}

/// Every Hermes route, the status route included.
fn every_route() -> Vec<(&'static str, String)> {
    let agents = "/api/hermes/agents/default";
    vec![
        ("GET", "/api/hermes/status".into()),
        ("GET", "/api/hermes/activity".into()),
        ("POST", format!("{agents}/start")),
        ("GET", format!("{agents}/commands")),
        ("GET", format!("{agents}/threads")),
        ("POST", format!("{agents}/threads")),
        ("POST", format!("{agents}/attachments")),
        ("GET", format!("{THREAD}/transcript")),
        ("POST", format!("{THREAD}/open")),
        ("GET", format!("{THREAD}/events")),
        ("POST", format!("{THREAD}/message")),
        ("POST", format!("{THREAD}/interrupt")),
        ("POST", format!("{THREAD}/respond")),
        ("POST", format!("{THREAD}/rename")),
        ("POST", format!("{THREAD}/archive")),
        ("POST", format!("{THREAD}/react")),
        ("POST", format!("{THREAD}/seen")),
        ("GET", format!("{THREAD}/handoff")),
        ("POST", format!("{THREAD}/handoff")),
        ("GET", format!("{THREAD}/media?path=/tmp/a.png")),
    ]
}

#[tokio::test]
async fn only_the_host_owner_may_use_hermes() {
    let h = harness(HermesAccessMode::Full).await;
    let other = routes_as(&h.service, other_user());
    for (method, uri) in every_route() {
        let body = (method == "POST").then(|| json!({"text": "hi"}));
        let (status, body) = call(&other, method, &uri, body, false).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
        assert_eq!(body["code"], "HERMES_OWNER_ONLY", "{method} {uri}: {body}");
    }
    assert!(h.seen.lock().unwrap().calls.is_empty(), "nothing reached Hermes");

    // A request with no signed-in user at all is refused too.
    let anonymous = hermes_routes(HermesRouterState {
        service: h.service.clone(),
        owner: Arc::new(FixedOwner(Some(CurrentUser::local_default().id))),
    });
    let (status, body) = call(&anonymous, "GET", "/api/hermes/status", None, false).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "HERMES_OWNER_ONLY");

    // The owner is served.
    let (status, body) = call(&h.app, "GET", "/api/hermes/agents/default/threads", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[derive(Default)]
struct FakeBus(Mutex<Vec<WebSocketMessage<Value>>>);

impl aionui_realtime::EventBroadcaster for FakeBus {
    fn broadcast(&self, event: WebSocketMessage<Value>) {
        self.0.lock().unwrap().push(event);
    }
}

#[tokio::test]
async fn a_refused_account_never_becomes_a_push_viewer() {
    let bus = Arc::new(FakeBus::default());
    let sink = Arc::new(BroadcastSink::new(bus.clone()));
    let service = Arc::new(HermesService::new(
        HermesAccessMode::Full,
        None,
        sink.clone(),
        Launcher::new("/nonexistent/hermes".into()),
    ));
    let owner = routes_as(&service, CurrentUser::local_default());
    let other = routes_as(&service, other_user());

    for (method, uri) in every_route() {
        let body = (method == "POST").then(|| json!({}));
        let (status, _) = call(&other, method, &uri, body, false).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
    }
    sink.emit("hermes.sessionEvent", json!({"profile": "default", "seq": 1}));
    assert!(bus.0.lock().unwrap().is_empty(), "no viewer yet, nothing is sent");

    let (status, body) = call(&owner, "GET", "/api/hermes/status", None, false).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    sink.emit("hermes.sessionEvent", json!({"profile": "default", "seq": 2}));
    let sent = bus.0.lock().unwrap();
    let users: Vec<&str> = sent.iter().map(|e| e.data["user_id"].as_str().unwrap()).collect();
    assert_eq!(users, vec![CurrentUser::local_default().id.as_str()]);
}
