//! One `hermes-gateway-v1` WebSocket to a profile gateway.
//!
//! Wire: newline-delimited JSON-RPC 2.0 both ways; the first frame is the
//! `gateway.ready` event; `client.capabilities {server_requests: true}` must be
//! sent once so approvals and clarify questions reach this client; a
//! `gateway.ping` every 15 s keeps it alive, and 45 s of silence drops it.
//! Verified in the Hermes checkout: `tui_gateway/ws.py`,
//! `apps/shared/src/json-rpc-channel.ts` (`startHeartbeat`, 15 s / 45 s),
//! `website/docs/developer-guide/programmatic-integration.md` §"Server→client requests".

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::sync::{Mutex, Notify, mpsc, oneshot, watch};
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;

use crate::control::{Endpoint, Ticket};
use crate::domain::HermesError;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
pub const CALL_TIMEOUT: Duration = Duration::from_secs(30);
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(15);
const HEARTBEAT_DEADLINE_MS: i64 = 45_000;
/// JSON-RPC "method not found": the answer for server requests Uriel does not serve.
pub const METHOD_NOT_FOUND: i64 = -32601;

/// Something the gateway sent that is not a reply to our own call.
#[derive(Debug, Clone, PartialEq)]
pub enum Inbound {
    Event {
        event_type: String,
        session_id: Option<String>,
        payload: Value,
    },
    ServerRequest {
        id: Value,
        method: String,
        params: Value,
    },
    Closed,
}

type Pending = Arc<Mutex<HashMap<u64, oneshot::Sender<Result<Value, HermesError>>>>>;

pub struct Connection {
    out: mpsc::UnboundedSender<String>,
    pending: Pending,
    next_id: AtomicU64,
    closed: Arc<AtomicBool>,
    closed_rx: watch::Receiver<bool>,
    shutdown: Arc<Notify>,
    /// The `gateway.ready` payload (`replay_epoch`, `heartbeat`, …).
    pub ready: Value,
}

/// Only loopback endpoints are dialled: the ticket rides in the handshake, so
/// a discovery reply naming another host must never receive it.
pub fn is_loopback_ws_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("ws://") else {
        return false;
    };
    let authority = rest.split('/').next().unwrap_or("");
    let host = match authority.rsplit_once(':') {
        Some((host, port)) if port.parse::<u16>().is_ok() => host,
        _ => return false,
    };
    matches!(host, "127.0.0.1" | "[::1]" | "localhost")
}

fn now_ms() -> i64 {
    aionui_common::now_ms()
}

fn rpc_error(error: &Value) -> HermesError {
    let code = error.get("code").and_then(Value::as_i64).unwrap_or(0);
    let message = error
        .get("message")
        .and_then(Value::as_str)
        .unwrap_or("Hermes refused the request")
        .to_string();
    if code == METHOD_NOT_FOUND {
        HermesError::Protocol(format!("Hermes does not serve this call: {message}"))
    } else {
        HermesError::Refused(message)
    }
}

impl Connection {
    /// Dial `/api/ws`, wait for `gateway.ready`, advertise server requests.
    pub async fn connect(
        endpoint: &Endpoint,
        ticket: Ticket,
        inbound: mpsc::UnboundedSender<Inbound>,
    ) -> Result<Arc<Self>, HermesError> {
        if !is_loopback_ws_url(&endpoint.ws_url) {
            return Err(HermesError::Rendezvous("gateway endpoint is not loopback".into()));
        }
        let mut request = endpoint
            .ws_url
            .as_str()
            .into_client_request()
            .map_err(|e| HermesError::Protocol(format!("bad gateway url: {e}")))?;
        let offered = format!(
            "{}, {}{}",
            endpoint.ws_protocol,
            endpoint.ticket_protocol_prefix,
            ticket.expose()
        );
        let header = HeaderValue::from_str(&offered).map_err(|_| HermesError::Protocol("bad ticket".into()))?;
        // tungstenite sends no Origin header unless told to, which the gateway requires.
        request.headers_mut().insert("Sec-WebSocket-Protocol", header);
        drop(ticket);

        let (stream, response) = tokio::time::timeout(CONNECT_TIMEOUT, tokio_tungstenite::connect_async(request))
            .await
            .map_err(|_| HermesError::Timeout)?
            .map_err(|_| HermesError::GatewayUnavailable("Hermes gateway refused the connection".into()))?;
        let selected = response
            .headers()
            .get("sec-websocket-protocol")
            .and_then(|v| v.to_str().ok());
        if selected != Some(endpoint.ws_protocol.as_str()) {
            return Err(HermesError::Protocol("gateway selected another protocol".into()));
        }

        let (mut sink, mut source) = stream.split();
        let (out_tx, mut out_rx) = mpsc::unbounded_channel::<String>();
        let pending: Pending = Arc::new(Mutex::new(HashMap::new()));
        let closed = Arc::new(AtomicBool::new(false));
        let (closed_tx, closed_rx) = watch::channel(false);
        let last_inbound = Arc::new(AtomicI64::new(now_ms()));
        let (ready_tx, ready_rx) = oneshot::channel::<Value>();

        // Writer. Ends on a send failure or `close()`, sending a close frame.
        let shutdown = Arc::new(Notify::new());
        let writer_shutdown = shutdown.clone();
        let writer_closed = closed.clone();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    line = out_rx.recv() => {
                        let Some(line) = line else { break };
                        if sink.send(Message::Text(line.into())).await.is_err() {
                            break;
                        }
                    }
                    () = writer_shutdown.notified() => break,
                }
            }
            writer_closed.store(true, Ordering::SeqCst);
            let _ = sink.close().await;
        });

        // Reader.
        let reader_pending = pending.clone();
        let reader_closed = closed.clone();
        let reader_last = last_inbound.clone();
        tokio::spawn(async move {
            let mut ready_tx = Some(ready_tx);
            while let Some(frame) = source.next().await {
                let text = match frame {
                    Ok(Message::Text(text)) => text.to_string(),
                    Ok(Message::Binary(_)) | Ok(Message::Ping(_)) | Ok(Message::Pong(_)) | Ok(Message::Frame(_)) => {
                        reader_last.store(now_ms(), Ordering::SeqCst);
                        continue;
                    }
                    Ok(Message::Close(_)) | Err(_) => break,
                };
                reader_last.store(now_ms(), Ordering::SeqCst);
                for line in text.split('\n').filter(|l| !l.trim().is_empty()) {
                    let Ok(frame) = serde_json::from_str::<Value>(line) else {
                        tracing::warn!("hermes: dropped a frame that is not JSON");
                        continue;
                    };
                    dispatch(frame, &reader_pending, &inbound, &mut ready_tx).await;
                }
            }
            reader_closed.store(true, Ordering::SeqCst);
            for (_, waiter) in reader_pending.lock().await.drain() {
                let _ = waiter.send(Err(HermesError::GatewayUnavailable("Hermes connection closed".into())));
            }
            let _ = closed_tx.send(true);
            let _ = inbound.send(Inbound::Closed);
        });

        let ready = tokio::time::timeout(CONNECT_TIMEOUT, ready_rx)
            .await
            .map_err(|_| HermesError::Timeout)?
            .map_err(|_| HermesError::GatewayUnavailable("Hermes closed before ready".into()))?;

        let connection = Arc::new(Self {
            out: out_tx,
            pending,
            next_id: AtomicU64::new(1),
            closed,
            closed_rx,
            shutdown,
            ready,
        });

        connection
            .call("client.capabilities", json!({"server_requests": true}))
            .await?;

        // Heartbeat: ping on an interval, drop after a silent deadline.
        let weak = Arc::downgrade(&connection);
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(HEARTBEAT_INTERVAL);
            tick.tick().await;
            loop {
                tick.tick().await;
                let Some(conn) = weak.upgrade() else { break };
                if conn.is_closed() {
                    break;
                }
                if now_ms() - last_inbound.load(Ordering::SeqCst) > HEARTBEAT_DEADLINE_MS {
                    tracing::warn!("hermes: gateway went silent past the heartbeat deadline; dropping");
                    conn.close();
                    break;
                }
                let id = conn.next_id.fetch_add(1, Ordering::SeqCst);
                let _ = conn.send_line(json!({"jsonrpc": "2.0", "id": id, "method": "gateway.ping", "params": {}}));
            }
        });

        Ok(connection)
    }

    fn send_line(&self, frame: Value) -> Result<(), HermesError> {
        let mut line = frame.to_string();
        line.push('\n');
        self.out
            .send(line)
            .map_err(|_| HermesError::GatewayUnavailable("Hermes connection closed".into()))
    }

    pub async fn call(&self, method: &str, params: Value) -> Result<Value, HermesError> {
        self.call_with_timeout(method, params, CALL_TIMEOUT).await
    }

    pub async fn call_with_timeout(
        &self,
        method: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Value, HermesError> {
        if self.is_closed() {
            return Err(HermesError::GatewayUnavailable("Hermes connection closed".into()));
        }
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = oneshot::channel();
        self.pending.lock().await.insert(id, tx);
        if let Err(err) = self.send_line(json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})) {
            self.pending.lock().await.remove(&id);
            return Err(err);
        }
        match tokio::time::timeout(timeout, rx).await {
            Ok(Ok(result)) => result,
            Ok(Err(_)) => Err(HermesError::GatewayUnavailable("Hermes connection closed".into())),
            Err(_) => {
                self.pending.lock().await.remove(&id);
                Err(HermesError::Timeout)
            }
        }
    }

    /// Answer a server→client request.
    pub fn respond(&self, id: Value, result: Value) -> Result<(), HermesError> {
        self.send_line(json!({"jsonrpc": "2.0", "id": id, "result": result}))
    }

    pub fn respond_error(&self, id: Value, code: i64, message: &str) -> Result<(), HermesError> {
        self.send_line(json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}))
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst) || *self.closed_rx.borrow()
    }

    /// Resolves once the connection is gone.
    pub async fn wait_closed(&self) {
        let mut rx = self.closed_rx.clone();
        while !*rx.borrow() {
            if rx.changed().await.is_err() {
                break;
            }
        }
    }

    pub fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        self.shutdown.notify_one();
    }
}

async fn dispatch(
    frame: Value,
    pending: &Pending,
    inbound: &mpsc::UnboundedSender<Inbound>,
    ready_tx: &mut Option<oneshot::Sender<Value>>,
) {
    let method = frame.get("method").and_then(Value::as_str);
    let id = frame.get("id").cloned().filter(|id| !id.is_null());
    match (method, id) {
        // A reply to one of our calls.
        (None, Some(id)) => {
            let Some(id) = id.as_u64() else { return };
            let Some(waiter) = pending.lock().await.remove(&id) else {
                return; // a ping reply or a call that already timed out
            };
            let outcome = match frame.get("error") {
                Some(error) if !error.is_null() => Err(rpc_error(error)),
                _ => Ok(frame.get("result").cloned().unwrap_or(Value::Null)),
            };
            let _ = waiter.send(outcome);
        }
        // An event notification.
        (Some("event"), None) => {
            let params = frame.get("params").cloned().unwrap_or(Value::Null);
            let event_type = params.get("type").and_then(Value::as_str).unwrap_or("").to_string();
            let payload = params.get("payload").cloned().unwrap_or(Value::Null);
            if event_type == "gateway.ready" {
                if let Some(tx) = ready_tx.take() {
                    let _ = tx.send(payload);
                }
                return;
            }
            let session_id = params.get("session_id").and_then(Value::as_str).map(str::to_string);
            let _ = inbound.send(Inbound::Event {
                event_type,
                session_id,
                payload,
            });
        }
        // A server→client request.
        (Some(method), Some(id)) => {
            let _ = inbound.send(Inbound::ServerRequest {
                id,
                method: method.to_string(),
                params: frame.get("params").cloned().unwrap_or(Value::Null),
            });
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_loopback_urls_are_dialled() {
        assert!(is_loopback_ws_url("ws://127.0.0.1:51137/api/ws"));
        assert!(is_loopback_ws_url("ws://[::1]:9/api/ws"));
        assert!(!is_loopback_ws_url("ws://10.0.0.5:51137/api/ws"));
        assert!(!is_loopback_ws_url("wss://127.0.0.1:1/api/ws"));
        assert!(!is_loopback_ws_url("ws://127.0.0.1.evil.com:80/api/ws"));
        assert!(!is_loopback_ws_url("ws://127.0.0.1/api/ws"));
    }

    #[test]
    fn rpc_errors_keep_hermes_reason() {
        let err = rpc_error(&json!({"code": 4009, "message": "session busy"}));
        assert!(matches!(err, HermesError::Refused(ref m) if m == "session busy"));
        let err = rpc_error(&json!({"code": -32601, "message": "nope"}));
        assert!(matches!(err, HermesError::Protocol(_)));
    }
}
