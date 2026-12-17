use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use aionui_api_types::WebSocketMessage;
use dashmap::DashMap;
use serde::Serialize;
use serde_json::json;
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tracing::{debug, info, warn};

use crate::broadcaster::EventBroadcaster;
use crate::replay::{ReplayFrame, ReplayRead, UserReplayLog};
use crate::types::{
    ClientInfo, ConnectionId, HEARTBEAT_INTERVAL, HEARTBEAT_TIMEOUT, RealtimeError, WebSocketCloseCode, WsOutbound,
};

/// Validates whether a JWT token is still valid.
/// Returns `true` if the token is valid, `false` if expired or revoked.
pub type TokenValidator = Arc<dyn Fn(&str) -> bool + Send + Sync>;

/// Manages active WebSocket connections, heartbeat detection,
/// and provides broadcast/unicast messaging.
pub struct WebSocketManager {
    connections: Arc<DashMap<ConnectionId, ClientInfo>>,
    next_id: AtomicU64,
    /// Identifies this host process. A client resuming with another epoch
    /// missed a restart and must resync.
    epoch: Arc<str>,
    /// Sequenced recent frames per user, for gap-free resume.
    logs: Arc<DashMap<String, Arc<Mutex<UserReplayLog>>>>,
    /// Per-connection position in its user's sequenced stream.
    delivery: Arc<DashMap<ConnectionId, Delivery>>,
}

/// A client's request to continue its user's stream after a known frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResumeRequest {
    /// Epoch the client last saw, from a frame's `epoch` field.
    pub epoch: String,
    /// Sequence of the last frame the client applied.
    pub after_seq: u64,
}

/// Where a connection is in its user's sequenced stream.
#[derive(Debug, Clone, Copy)]
struct Delivery {
    /// Highest sequence queued to the connection.
    delivered_seq: u64,
    /// While true, a catch-up task owns delivery and live fan-out skips the connection.
    catching_up: bool,
}

/// Frames moved per catch-up step, so the user lock is held only briefly.
const CATCH_UP_BATCH: usize = 32;

/// Wire shape of a sequenced user frame. Clients that ignore `seq` and
/// `epoch` see the same `name` and `data` as before.
#[derive(Serialize)]
struct SequencedFrame<'a> {
    name: &'a str,
    data: &'a serde_json::Value,
    seq: u64,
    epoch: &'a str,
}

impl WebSocketManager {
    pub fn new() -> Self {
        Self {
            connections: Arc::new(DashMap::new()),
            next_id: AtomicU64::new(1),
            epoch: new_epoch(),
            logs: Arc::new(DashMap::new()),
            delivery: Arc::new(DashMap::new()),
        }
    }

    /// This host process's stream epoch.
    pub fn epoch(&self) -> &str {
        &self.epoch
    }

    /// Register a new client connection and return its assigned ID.
    pub fn add_client(&self, token: String, tx: mpsc::Sender<WsOutbound>) -> ConnectionId {
        self.add_client_for_user("system_default_user".to_owned(), token, tx)
    }

    /// Register a new authenticated client connection for an internal user ID.
    ///
    /// The connection receives live frames only, as before replay existed.
    pub fn add_client_for_user(&self, user_id: String, token: String, tx: mpsc::Sender<WsOutbound>) -> ConnectionId {
        let log = self.user_log(&user_id);
        let log = lock_log(&log);
        let id = self.insert_client(user_id, token, tx, log.head(), false);
        debug!(%id, "client added");
        id
    }

    /// Register a connection that opted in to replay.
    ///
    /// The first frame queued is `realtime.ready` with `{epoch, seq, resumed}`.
    /// When `resume` names this epoch and a cursor still in the replay window,
    /// `resumed` is true, `seq` is that cursor, and the missed frames follow in
    /// order before any newer frame. Otherwise `resumed` is false and `seq` is
    /// the current head: a client that held earlier state must resync it.
    pub fn add_client_with_replay(
        &self,
        user_id: String,
        token: String,
        tx: mpsc::Sender<WsOutbound>,
        resume: Option<ResumeRequest>,
    ) -> ConnectionId {
        let log_handle = self.user_log(&user_id);
        let log = lock_log(&log_handle);
        let head = log.head();
        let resumed_from = resume
            .as_ref()
            .filter(|request| request.epoch == *self.epoch && log.can_resume_from(request.after_seq))
            .map(|request| request.after_seq);
        let start = resumed_from.unwrap_or(head);

        // The channel is new and empty, so the ready frame is queued first.
        if tx
            .try_send(WsOutbound::Text(ready_frame(
                &self.epoch,
                start,
                resumed_from.is_some(),
            )))
            .is_err()
        {
            warn!(user_id = %user_id, "could not queue realtime.ready on a new connection");
        }
        let catching_up = start < head;
        let id = self.insert_client(user_id.clone(), token, tx, start, catching_up);
        drop(log);

        match (&resume, resumed_from) {
            (Some(_), Some(cursor)) => info!(%id, cursor, missed = head - cursor, "websocket stream resumed"),
            (Some(request), None) if request.epoch != *self.epoch => {
                info!(%id, "websocket resume from an earlier host epoch; client must resync");
            }
            (Some(request), None) => {
                warn!(%id, cursor = request.after_seq, head, "websocket resume outside the replay window; client must resync");
            }
            (None, _) => debug!(%id, "replay client added"),
        }
        if catching_up {
            self.spawn_catch_up(id, user_id, log_handle);
        }
        id
    }

    fn insert_client(
        &self,
        user_id: String,
        token: String,
        tx: mpsc::Sender<WsOutbound>,
        delivered_seq: u64,
        catching_up: bool,
    ) -> ConnectionId {
        let id = ConnectionId(self.next_id.fetch_add(1, Ordering::Relaxed));
        self.delivery.insert(
            id,
            Delivery {
                delivered_seq,
                catching_up,
            },
        );
        self.connections.insert(
            id,
            ClientInfo {
                user_id,
                token,
                last_ping: Instant::now(),
                tx,
            },
        );
        id
    }

    fn user_log(&self, user_id: &str) -> Arc<Mutex<UserReplayLog>> {
        Arc::clone(self.logs.entry(user_id.to_owned()).or_default().value())
    }

    /// Hand delivery for a connection to a background task that sends from the
    /// replay log until the connection is current again.
    fn spawn_catch_up(&self, conn_id: ConnectionId, user_id: String, log: Arc<Mutex<UserReplayLog>>) {
        let Ok(runtime) = tokio::runtime::Handle::try_current() else {
            warn!(%conn_id, "no async runtime for websocket catch-up; connection stays behind");
            return;
        };
        runtime.spawn(catch_up(
            conn_id,
            user_id,
            log,
            Arc::clone(&self.connections),
            Arc::clone(&self.delivery),
            Arc::clone(&self.epoch),
        ));
    }

    /// Remove a client connection by ID.
    pub fn remove_client(&self, conn_id: ConnectionId) {
        self.delivery.remove(&conn_id);
        if self.connections.remove(&conn_id).is_some() {
            debug!(%conn_id, "client removed");
        }
    }

    /// Update the last heartbeat timestamp for a connection.
    pub fn update_last_ping(&self, conn_id: ConnectionId) {
        if let Some(mut client) = self.connections.get_mut(&conn_id) {
            client.last_ping = Instant::now();
        }
    }

    /// Returns the number of active connections.
    pub fn client_count(&self) -> usize {
        self.connections.len()
    }

    /// Returns the number of active connections authenticated as `user_id`.
    pub fn client_count_for_user(&self, user_id: &str) -> usize {
        self.connections
            .iter()
            .filter(|entry| entry.value().user_id == user_id)
            .count()
    }

    /// Close and remove every active connection authenticated as `user_id`.
    ///
    /// Returns the number of connections removed. The close is best-effort:
    /// saturated or already-closed outbound queues are still removed from the
    /// manager so no future events are delivered to revoked sessions.
    pub fn disconnect_user(&self, user_id: &str, reason: &str) -> usize {
        let mut to_remove = Vec::new();

        for entry in self.connections.iter() {
            let conn_id = *entry.key();
            let client = entry.value();
            if client.user_id != user_id {
                continue;
            }

            let outbound = terminal_realtime_error(conn_id, RealtimeError::AuthExpired, reason);
            match client.tx.try_send(outbound) {
                Ok(()) | Err(mpsc::error::TrySendError::Closed(_)) => {
                    to_remove.push(conn_id);
                }
                Err(mpsc::error::TrySendError::Full(_)) => {
                    warn!(
                        %conn_id,
                        user_id = %user_id,
                        code = RealtimeError::Backpressure.code(),
                        "outbound channel full, user disconnect close dropped"
                    );
                    to_remove.push(conn_id);
                }
            }
        }

        for conn_id in &to_remove {
            self.remove_client(*conn_id);
        }

        let removed = to_remove.len();
        if removed > 0 {
            info!(user_id = %user_id, removed, "websocket user connections disconnected");
        }
        removed
    }

    /// Send a message to all connected clients.
    ///
    /// Uses `try_send` for backpressure. A saturated channel cannot reliably
    /// receive an additional `REALTIME_BACKPRESSURE` event on the same path, so
    /// broadcast backpressure is logged and the connection is left alive.
    /// Closed channels trigger client removal.
    pub fn broadcast_all(&self, msg: WebSocketMessage<serde_json::Value>) {
        let text = match serde_json::to_string(&msg) {
            Ok(t) => t,
            Err(e) => {
                warn!(error = %e, "failed to serialize broadcast message");
                return;
            }
        };

        let mut disconnected = Vec::new();
        for entry in self.connections.iter() {
            let conn_id = *entry.key();
            match entry.value().tx.try_send(WsOutbound::Text(text.clone())) {
                Ok(()) => {}
                Err(mpsc::error::TrySendError::Full(_)) => {
                    warn!(
                        %conn_id,
                        code = RealtimeError::Backpressure.code(),
                        "outbound channel full, broadcast message dropped"
                    );
                }
                Err(mpsc::error::TrySendError::Closed(_)) => {
                    disconnected.push(conn_id);
                }
            }
        }

        for conn_id in disconnected {
            self.remove_client(conn_id);
        }
    }

    /// Send a message to all connections authenticated as `user_id`.
    ///
    /// The frame gets the next sequence in the user's stream and is kept in the
    /// replay log. A connection whose channel is full is not skipped: it moves
    /// to catch-up and receives the frame, in order, from the log.
    pub fn broadcast_to_user(&self, user_id: &str, msg: WebSocketMessage<serde_json::Value>) {
        let log_handle = self.user_log(user_id);
        let mut log = lock_log(&log_handle);
        let frame = SequencedFrame {
            name: &msg.name,
            data: &msg.data,
            seq: log.next_seq(),
            epoch: &self.epoch,
        };
        let text = match serde_json::to_string(&frame) {
            Ok(t) => t,
            Err(e) => {
                warn!(user_id = %user_id, error = %e, "failed to serialize user broadcast message");
                return;
            }
        };
        let frame = log.push(Arc::from(text));

        let mut disconnected = Vec::new();
        let mut lagging = Vec::new();
        for entry in self.connections.iter() {
            let conn_id = *entry.key();
            let client = entry.value();
            if client.user_id != user_id {
                continue;
            }
            let Some(mut delivery) = self.delivery.get_mut(&conn_id) else {
                continue;
            };
            if delivery.catching_up {
                continue;
            }

            match client.tx.try_send(WsOutbound::Text(frame.text.to_string())) {
                Ok(()) => delivery.delivered_seq = frame.seq,
                Err(mpsc::error::TrySendError::Full(_)) => {
                    delivery.catching_up = true;
                    lagging.push(conn_id);
                }
                Err(mpsc::error::TrySendError::Closed(_)) => {
                    disconnected.push(conn_id);
                }
            }
        }
        drop(log);

        for conn_id in lagging {
            warn!(
                %conn_id,
                user_id = %user_id,
                code = RealtimeError::Backpressure.code(),
                "outbound channel full, connection catching up from the replay log"
            );
            self.spawn_catch_up(conn_id, user_id.to_owned(), Arc::clone(&log_handle));
        }
        for conn_id in disconnected {
            self.remove_client(conn_id);
        }
    }

    /// Send a message to a specific connection.
    pub fn send_to(&self, conn_id: ConnectionId, msg: WebSocketMessage<serde_json::Value>) {
        let text = match serde_json::to_string(&msg) {
            Ok(t) => t,
            Err(e) => {
                warn!(
                    %conn_id, error = %e,
                    "failed to serialize unicast message"
                );
                return;
            }
        };

        self.send_raw_to(conn_id, WsOutbound::Text(text));
    }

    /// Strict scoped delivery for **ordered** streams: on backpressure the
    /// connection is dropped rather than the frame.
    ///
    /// For a feed whose consumer applies frames in arrival order with no
    /// gap/version detection (the fs monitor protocol), silently dropping one
    /// frame on a full channel desyncs the client with no way to notice or
    /// recover. So a `Full` (or `Closed`) channel removes the client instead —
    /// the connection tears down and the client reconnects and re-declares its
    /// subscriptions, restoring consistency. Unlike [`Self::send_to`], which
    /// keeps the connection alive and logs the drop (fine for the fire-and-forget
    /// broadcast path, not for an ordered stream).
    pub fn send_to_or_disconnect(&self, conn_id: ConnectionId, msg: WebSocketMessage<serde_json::Value>) {
        let text = match serde_json::to_string(&msg) {
            Ok(t) => t,
            Err(e) => {
                warn!(%conn_id, error = %e, "failed to serialize ordered unicast message");
                return;
            }
        };

        // Determine the outcome without holding the map guard across removal.
        let drop_connection = match self.connections.get(&conn_id) {
            Some(client) => matches!(
                client.tx.try_send(WsOutbound::Text(text)),
                Err(mpsc::error::TrySendError::Full(_)) | Err(mpsc::error::TrySendError::Closed(_))
            ),
            None => false,
        };
        if drop_connection {
            warn!(
                %conn_id,
                code = RealtimeError::Backpressure.code(),
                "ordered stream backpressure, closing connection to force resync"
            );
            self.remove_client(conn_id);
        }
    }

    /// Send a raw outbound message to a specific connection.
    ///
    /// Used for non-`WebSocketMessage` payloads (e.g. error responses). A full
    /// channel cannot receive a send-failure event through the same queue, so
    /// backpressure is logged as the downgrade path.
    pub fn send_raw_to(&self, conn_id: ConnectionId, outbound: WsOutbound) {
        if let Some(client) = self.connections.get(&conn_id) {
            match client.tx.try_send(outbound) {
                Ok(()) => {}
                Err(mpsc::error::TrySendError::Full(_)) => {
                    warn!(
                        %conn_id,
                        code = RealtimeError::SendFailed.code(),
                        "outbound channel full, raw message dropped"
                    );
                }
                Err(mpsc::error::TrySendError::Closed(_)) => {
                    drop(client);
                    self.remove_client(conn_id);
                }
            }
        }
    }

    /// Start the heartbeat check loop.
    ///
    /// Every `HEARTBEAT_INTERVAL` (30s), iterates all connections:
    /// 1. Timeout check — closes connections with no pong for `HEARTBEAT_TIMEOUT`
    /// 2. Token expiry — validates token and sends `realtime.error` if invalid
    /// 3. Sends a `ping` message with current timestamp
    ///
    /// Returns a `JoinHandle` — abort it to stop the heartbeat loop.
    pub fn start_heartbeat(&self, token_validator: TokenValidator) -> JoinHandle<()> {
        let connections = Arc::clone(&self.connections);
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(HEARTBEAT_INTERVAL);
            loop {
                interval.tick().await;
                heartbeat_tick(&connections, &token_validator);
            }
        })
    }
}

impl Default for WebSocketManager {
    fn default() -> Self {
        Self::new()
    }
}

impl EventBroadcaster for WebSocketManager {
    fn broadcast(&self, event: WebSocketMessage<serde_json::Value>) {
        let Some(user_id) = event
            .data
            .get("user_id")
            .and_then(|value| value.as_str())
            .map(str::to_owned)
        else {
            warn!(
                event_name = %event.name,
                "dropping websocket manager event without user_id"
            );
            return;
        };
        self.broadcast_to_user(&user_id, event);
    }
}

/// Single heartbeat tick: check timeouts, token validity, send pings.
/// Generate an epoch unique to this host process.
fn new_epoch() -> Arc<str> {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_nanos())
        .unwrap_or_default();
    Arc::from(format!("{nanos:x}-{:x}", std::process::id()))
}

/// The replay log is plain data, so a panic elsewhere cannot leave it
/// inconsistent; recover the guard instead of propagating the poison.
fn lock_log(log: &Mutex<UserReplayLog>) -> MutexGuard<'_, UserReplayLog> {
    log.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// `realtime.ready` frame announcing where a replay connection's stream continues.
fn ready_frame(epoch: &str, seq: u64, resumed: bool) -> String {
    json!({
        "name": "realtime.ready",
        "data": { "epoch": epoch, "seq": seq, "resumed": resumed },
    })
    .to_string()
}

/// One step of catch-up, decided while holding the user's log lock.
enum CatchUpStep {
    /// Send these frames, then record the last one as delivered.
    Send(Vec<ReplayFrame>),
    /// The connection fell out of the replay window: announce a resync, then
    /// continue from the head recorded with it.
    Resync(String),
    /// The connection is current and back on live fan-out.
    Done,
}

/// Deliver a lagging or resuming connection's missed frames from the replay
/// log, in order, with backpressure, then return it to live fan-out.
///
/// Live fan-out skips the connection while `catching_up` is set, and the
/// switch back happens under the same lock live fan-out takes, so no frame is
/// skipped or duplicated.
async fn catch_up(
    conn_id: ConnectionId,
    user_id: String,
    log: Arc<Mutex<UserReplayLog>>,
    connections: Arc<DashMap<ConnectionId, ClientInfo>>,
    delivery: Arc<DashMap<ConnectionId, Delivery>>,
    epoch: Arc<str>,
) {
    let Some(tx) = connections.get(&conn_id).map(|client| client.tx.clone()) else {
        return;
    };
    loop {
        let step = {
            let log = lock_log(&log);
            let Some(mut state) = delivery.get_mut(&conn_id) else {
                return;
            };
            match log.read_after(state.delivered_seq, CATCH_UP_BATCH) {
                ReplayRead::Frames(frames) if frames.is_empty() => {
                    state.catching_up = false;
                    CatchUpStep::Done
                }
                ReplayRead::Frames(frames) => CatchUpStep::Send(frames),
                ReplayRead::Evicted => {
                    warn!(
                        %conn_id,
                        user_id = %user_id,
                        cursor = state.delivered_seq,
                        head = log.head(),
                        "websocket connection fell out of the replay window; client must resync"
                    );
                    state.delivered_seq = log.head();
                    CatchUpStep::Resync(ready_frame(&epoch, log.head(), false))
                }
            }
        };

        match step {
            CatchUpStep::Done => {
                debug!(%conn_id, "websocket catch-up complete");
                return;
            }
            CatchUpStep::Resync(text) => {
                if tx.send(WsOutbound::Text(text)).await.is_err() {
                    return;
                }
            }
            CatchUpStep::Send(frames) => {
                let Some(last) = frames.last().map(|frame| frame.seq) else {
                    continue;
                };
                for frame in frames {
                    if tx.send(WsOutbound::Text(frame.text.to_string())).await.is_err() {
                        return;
                    }
                }
                let _log = lock_log(&log);
                match delivery.get_mut(&conn_id) {
                    Some(mut state) => state.delivered_seq = last,
                    None => return,
                }
            }
        }
    }
}

fn heartbeat_tick(connections: &DashMap<ConnectionId, ClientInfo>, token_validator: &TokenValidator) {
    let now = Instant::now();
    let mut to_remove = Vec::new();

    for entry in connections.iter() {
        let conn_id = *entry.key();
        let client = entry.value();

        // 1. Heartbeat timeout
        if now.duration_since(client.last_ping) > HEARTBEAT_TIMEOUT {
            info!(%conn_id, "heartbeat timeout, closing connection");
            let _ = client.tx.try_send(terminal_realtime_error(
                conn_id,
                RealtimeError::HeartbeatTimeout,
                "heartbeat timeout",
            ));
            to_remove.push(conn_id);
            continue;
        }

        // 2. Token expiry
        if !token_validator(&client.token) {
            info!(%conn_id, "token expired, closing connection");
            let outbound = terminal_realtime_error(conn_id, RealtimeError::AuthExpired, "token expired");

            match client.tx.try_send(outbound) {
                Ok(()) | Err(mpsc::error::TrySendError::Closed(_)) => {
                    to_remove.push(conn_id);
                }
                Err(mpsc::error::TrySendError::Full(_)) => {
                    warn!(
                        %conn_id,
                        code = RealtimeError::Backpressure.code(),
                        "outbound channel full, terminal auth close dropped"
                    );
                    to_remove.push(conn_id);
                }
            }
            continue;
        }

        // 3. Send ping
        let duration = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let timestamp = duration.as_secs() * 1000 + u64::from(duration.subsec_millis());

        let ping = WebSocketMessage::new("ping", json!({"timestamp": timestamp}));
        if let Ok(text) = serde_json::to_string(&ping) {
            match client.tx.try_send(WsOutbound::Text(text)) {
                Ok(()) => {}
                Err(mpsc::error::TrySendError::Full(_)) => {
                    warn!(%conn_id, "outbound channel full, ping dropped");
                }
                Err(mpsc::error::TrySendError::Closed(_)) => {
                    to_remove.push(conn_id);
                }
            }
        }
    }

    for conn_id in to_remove {
        connections.remove(&conn_id);
        debug!(%conn_id, "connection removed by heartbeat");
    }
}

fn terminal_realtime_error(conn_id: ConnectionId, error: RealtimeError, reason: &str) -> WsOutbound {
    match serde_json::to_string(&error.into_event()) {
        Ok(text) => WsOutbound::TextThenClose(text, WebSocketCloseCode::PolicyViolation, reason.into()),
        Err(e) => {
            warn!(%conn_id, error = %e, code = error.code(), "failed to serialize terminal realtime error");
            WsOutbound::Close(WebSocketCloseCode::PolicyViolation, reason.into())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::PER_CONNECTION_BUFFER;

    fn always_valid() -> TokenValidator {
        Arc::new(|_| true)
    }

    fn always_expired() -> TokenValidator {
        Arc::new(|_| false)
    }

    fn new_client_tx() -> (mpsc::Sender<WsOutbound>, mpsc::Receiver<WsOutbound>) {
        mpsc::channel(PER_CONNECTION_BUFFER)
    }

    fn assert_realtime_auth_expired(text: &str) {
        let parsed: serde_json::Value = serde_json::from_str(text).unwrap();
        assert_eq!(parsed["name"], "realtime.error");
        assert_eq!(parsed["data"]["code"], "REALTIME_AUTH_EXPIRED");
        assert!(parsed["data"]["message"].is_string());
        assert_eq!(parsed["data"]["recoverable"], false);
        assert!(parsed["data"]["details"].is_object());
    }

    fn assert_realtime_heartbeat_timeout(text: &str) {
        let parsed: serde_json::Value = serde_json::from_str(text).unwrap();
        assert_eq!(parsed["name"], "realtime.error");
        assert_eq!(parsed["data"]["code"], "REALTIME_HEARTBEAT_TIMEOUT");
        assert!(parsed["data"]["message"].is_string());
        assert_eq!(parsed["data"]["recoverable"], false);
        assert!(parsed["data"]["details"].is_object());
    }

    #[test]
    fn add_client_assigns_sequential_ids() {
        let mgr = WebSocketManager::new();
        let (tx1, _rx1) = new_client_tx();
        let (tx2, _rx2) = new_client_tx();

        let id1 = mgr.add_client("token-a".into(), tx1);
        let id2 = mgr.add_client("token-b".into(), tx2);

        assert_eq!(id1, ConnectionId(1));
        assert_eq!(id2, ConnectionId(2));
        assert_eq!(mgr.client_count(), 2);
    }

    #[test]
    fn remove_client_decrements_count() {
        let mgr = WebSocketManager::new();
        let (tx, _rx) = new_client_tx();
        let id = mgr.add_client("token".into(), tx);

        assert_eq!(mgr.client_count(), 1);
        mgr.remove_client(id);
        assert_eq!(mgr.client_count(), 0);
    }

    #[test]
    fn remove_nonexistent_client_is_noop() {
        let mgr = WebSocketManager::new();
        mgr.remove_client(ConnectionId(999));
        assert_eq!(mgr.client_count(), 0);
    }

    #[test]
    fn update_last_ping_refreshes_timestamp() {
        let mgr = WebSocketManager::new();
        let (tx, _rx) = new_client_tx();
        let id = mgr.add_client("token".into(), tx);

        let before = mgr.connections.get(&id).map(|c| c.last_ping).unwrap();

        // Small busy-wait to ensure time advances
        std::thread::sleep(std::time::Duration::from_millis(5));

        mgr.update_last_ping(id);

        let after = mgr.connections.get(&id).map(|c| c.last_ping).unwrap();

        assert!(after > before);
    }

    #[test]
    fn update_last_ping_nonexistent_is_noop() {
        let mgr = WebSocketManager::new();
        mgr.update_last_ping(ConnectionId(999));
    }

    #[test]
    fn broadcast_all_delivers_to_all() {
        let mgr = WebSocketManager::new();
        let (tx1, mut rx1) = new_client_tx();
        let (tx2, mut rx2) = new_client_tx();

        mgr.add_client("t1".into(), tx1);
        mgr.add_client("t2".into(), tx2);

        let event = WebSocketMessage::new("test-event", json!({"key": "val"}));
        mgr.broadcast_all(event);

        let msg1 = rx1.try_recv().unwrap();
        let msg2 = rx2.try_recv().unwrap();

        match (&msg1, &msg2) {
            (WsOutbound::Text(t1), WsOutbound::Text(t2)) => {
                assert_eq!(t1, t2);
                assert!(t1.contains("test-event"));
            }
            _ => panic!("expected Text messages"),
        }
    }

    #[test]
    fn broadcast_to_user_delivers_only_matching_connections() {
        let mgr = WebSocketManager::new();
        let (tx1, mut rx1) = new_client_tx();
        let (tx2, mut rx2) = new_client_tx();
        let (tx3, mut rx3) = new_client_tx();

        mgr.add_client_for_user("user-a".into(), "t1".into(), tx1);
        mgr.add_client_for_user("user-b".into(), "t2".into(), tx2);
        mgr.add_client_for_user("user-a".into(), "t3".into(), tx3);

        assert_eq!(mgr.client_count_for_user("user-a"), 2);
        assert_eq!(mgr.client_count_for_user("user-b"), 1);

        let event = WebSocketMessage::new("scoped-event", json!({"user_id": "user-a"}));
        mgr.broadcast_to_user("user-a", event);

        assert!(rx1.try_recv().is_ok());
        assert!(rx2.try_recv().is_err());
        assert!(rx3.try_recv().is_ok());
    }

    #[test]
    fn disconnect_user_closes_and_removes_only_matching_connections() {
        let mgr = WebSocketManager::new();
        let (tx1, mut rx1) = new_client_tx();
        let (tx2, mut rx2) = new_client_tx();
        let (tx3, mut rx3) = new_client_tx();

        mgr.add_client_for_user("user-a".into(), "t1".into(), tx1);
        mgr.add_client_for_user("user-b".into(), "t2".into(), tx2);
        mgr.add_client_for_user("user-a".into(), "t3".into(), tx3);

        let removed = mgr.disconnect_user("user-a", "session revoked");

        assert_eq!(removed, 2);
        assert_eq!(mgr.client_count_for_user("user-a"), 0);
        assert_eq!(mgr.client_count_for_user("user-b"), 1);
        for msg in [rx1.try_recv().unwrap(), rx3.try_recv().unwrap()] {
            match msg {
                WsOutbound::TextThenClose(text, code, reason) => {
                    assert_realtime_auth_expired(&text);
                    assert_eq!(code, WebSocketCloseCode::PolicyViolation);
                    assert_eq!(reason, "session revoked");
                }
                other => panic!("expected terminal auth close, got {other:?}"),
            }
        }
        assert!(rx2.try_recv().is_err());
    }

    #[test]
    fn disconnect_user_removes_matching_connections_when_queue_is_full() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = mpsc::channel(1);
        tx.try_send(WsOutbound::Text("queued".into())).unwrap();
        mgr.add_client_for_user("user-a".into(), "token".into(), tx);

        let removed = mgr.disconnect_user("user-a", "session revoked");

        assert_eq!(removed, 1);
        assert_eq!(mgr.client_count(), 0);
        assert_eq!(rx.try_recv().unwrap(), WsOutbound::Text("queued".into()));
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn broadcast_all_removes_closed_channels() {
        let mgr = WebSocketManager::new();
        let (tx1, rx1) = new_client_tx();
        let (tx2, _rx2) = new_client_tx();

        mgr.add_client("t1".into(), tx1);
        mgr.add_client("t2".into(), tx2);

        // Drop rx1 to close the channel
        drop(rx1);

        let event = WebSocketMessage::new("test", json!(null));
        mgr.broadcast_all(event);

        // Client 1 should be removed
        assert_eq!(mgr.client_count(), 1);
    }

    #[test]
    fn broadcast_all_handles_full_channel() {
        let mgr = WebSocketManager::new();
        // Use a channel with capacity 1
        let (tx, _rx) = mpsc::channel(1);
        mgr.add_client("tok".into(), tx);

        // Fill the channel
        mgr.broadcast_all(WebSocketMessage::new("e1", json!(null)));
        // This should warn but not remove the client
        mgr.broadcast_all(WebSocketMessage::new("e2", json!(null)));

        assert_eq!(mgr.client_count(), 1);
    }

    #[test]
    fn send_to_delivers_to_target_only() {
        let mgr = WebSocketManager::new();
        let (tx1, mut rx1) = new_client_tx();
        let (tx2, mut rx2) = new_client_tx();

        let id1 = mgr.add_client("t1".into(), tx1);
        mgr.add_client("t2".into(), tx2);

        let msg = WebSocketMessage::new("unicast", json!({"for": "id1"}));
        mgr.send_to(id1, msg);

        assert!(rx1.try_recv().is_ok());
        assert!(rx2.try_recv().is_err());
    }

    #[test]
    fn send_to_nonexistent_is_noop() {
        let mgr = WebSocketManager::new();
        let msg = WebSocketMessage::new("ghost", json!(null));
        mgr.send_to(ConnectionId(999), msg);
    }

    #[test]
    fn send_to_removes_closed_channel() {
        let mgr = WebSocketManager::new();
        let (tx, rx) = new_client_tx();
        let id = mgr.add_client("tok".into(), tx);
        drop(rx);

        mgr.send_to(id, WebSocketMessage::new("test", json!(null)));
        assert_eq!(mgr.client_count(), 0);
    }

    #[test]
    fn send_to_or_disconnect_delivers_when_capacity_available() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = new_client_tx();
        let id = mgr.add_client("tok".into(), tx);

        mgr.send_to_or_disconnect(id, WebSocketMessage::new("fs", json!({"ok": true})));

        assert!(rx.try_recv().is_ok(), "frame delivered");
        assert_eq!(mgr.client_count(), 1, "connection kept when it fits");
    }

    #[test]
    fn send_to_or_disconnect_closes_connection_on_full() {
        let mgr = WebSocketManager::new();
        // Capacity 1 so the second send saturates the channel.
        let (tx, _rx) = mpsc::channel(1);
        let id = mgr.add_client("tok".into(), tx);

        mgr.send_to_or_disconnect(id, WebSocketMessage::new("fs", json!({})));
        assert_eq!(mgr.client_count(), 1, "first send fills the buffer, connection alive");

        // Second send hits a full channel → backpressure close (no silent drop).
        mgr.send_to_or_disconnect(id, WebSocketMessage::new("fs", json!({})));
        assert_eq!(
            mgr.client_count(),
            0,
            "ordered-stream backpressure closes the connection"
        );
    }

    #[test]
    fn send_to_or_disconnect_removes_on_closed() {
        let mgr = WebSocketManager::new();
        let (tx, rx) = new_client_tx();
        let id = mgr.add_client("tok".into(), tx);
        drop(rx);

        mgr.send_to_or_disconnect(id, WebSocketMessage::new("fs", json!({})));
        assert_eq!(mgr.client_count(), 0);
    }

    #[test]
    fn heartbeat_tick_sends_ping_to_healthy_connection() {
        let connections = Arc::new(DashMap::new());
        let (tx, mut rx) = new_client_tx();

        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "valid".into(),
                last_ping: Instant::now(),
                tx,
            },
        );

        heartbeat_tick(&connections, &always_valid());

        // Should still be connected
        assert_eq!(connections.len(), 1);

        // Should have received a ping
        let msg = rx.try_recv().unwrap();
        match msg {
            WsOutbound::Text(text) => {
                let parsed: serde_json::Value = serde_json::from_str(&text).unwrap();
                assert_eq!(parsed["name"], "ping");
                assert!(parsed["data"]["timestamp"].is_u64());
            }
            _ => panic!("expected Text ping"),
        }
    }

    #[test]
    fn heartbeat_tick_removes_timed_out_connection() {
        let connections = Arc::new(DashMap::new());
        let (tx, mut rx) = new_client_tx();

        // Set last_ping to well past the timeout
        let old_ping = Instant::now() - (HEARTBEAT_TIMEOUT * 2);

        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "valid".into(),
                last_ping: old_ping,
                tx,
            },
        );

        heartbeat_tick(&connections, &always_valid());

        // Connection should be removed
        assert_eq!(connections.len(), 0);

        // Should have received realtime heartbeat-timeout event and close as one terminal outbound.
        let msg = rx.try_recv().unwrap();
        match msg {
            WsOutbound::TextThenClose(text, code, reason) => {
                assert_realtime_heartbeat_timeout(&text);
                assert_eq!(code, WebSocketCloseCode::PolicyViolation);
                assert_eq!(reason, "heartbeat timeout");
            }
            other => panic!("expected realtime heartbeat-timeout terminal message, got {other:?}"),
        }
    }

    #[test]
    fn heartbeat_tick_removes_expired_token_connection() {
        let connections = Arc::new(DashMap::new());
        let (tx, mut rx) = new_client_tx();

        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "expired-token".into(),
                last_ping: Instant::now(),
                tx,
            },
        );

        heartbeat_tick(&connections, &always_expired());

        // Connection should be removed
        assert_eq!(connections.len(), 0);

        // Should have received realtime auth-expired event and close as one terminal outbound.
        let msg1 = rx.try_recv().unwrap();
        match msg1 {
            WsOutbound::TextThenClose(text, code, reason) => {
                assert_realtime_auth_expired(&text);
                assert_eq!(code, WebSocketCloseCode::PolicyViolation);
                assert_eq!(reason, "token expired");
            }
            _ => panic!("expected realtime auth-expired terminal message"),
        }
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn heartbeat_tick_removes_expired_token_connection_when_terminal_queue_is_full() {
        let connections = Arc::new(DashMap::new());
        let (tx, mut rx) = mpsc::channel(1);

        tx.try_send(WsOutbound::Text("queued".into())).unwrap();
        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "expired-token".into(),
                last_ping: Instant::now(),
                tx,
            },
        );

        heartbeat_tick(&connections, &always_expired());

        assert_eq!(connections.len(), 0);
        assert_eq!(rx.try_recv().unwrap(), WsOutbound::Text("queued".into()));
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn heartbeat_tick_timeout_takes_priority_over_token_check() {
        let connections = Arc::new(DashMap::new());
        let (tx, mut rx) = new_client_tx();

        // Both timed out AND expired token
        let old_ping = Instant::now() - (HEARTBEAT_TIMEOUT * 2);
        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "expired".into(),
                last_ping: old_ping,
                tx,
            },
        );

        heartbeat_tick(&connections, &always_expired());

        assert_eq!(connections.len(), 0);

        // Only heartbeat timeout terminal message (no auth-expired event)
        let msg = rx.try_recv().unwrap();
        match msg {
            WsOutbound::TextThenClose(text, code, reason) => {
                assert_realtime_heartbeat_timeout(&text);
                assert_eq!(code, WebSocketCloseCode::PolicyViolation);
                assert_eq!(reason, "heartbeat timeout");
            }
            other => panic!("expected realtime heartbeat-timeout terminal message, got {other:?}"),
        }
        // No more messages
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn heartbeat_tick_mixed_connections() {
        let connections = Arc::new(DashMap::new());

        // Healthy connection
        let (tx1, _rx1) = new_client_tx();
        connections.insert(
            ConnectionId(1),
            ClientInfo {
                user_id: "user-a".into(),
                token: "good".into(),
                last_ping: Instant::now(),
                tx: tx1,
            },
        );

        // Timed-out connection
        let (tx2, _rx2) = new_client_tx();
        connections.insert(
            ConnectionId(2),
            ClientInfo {
                user_id: "user-a".into(),
                token: "good".into(),
                last_ping: Instant::now() - (HEARTBEAT_TIMEOUT * 2),
                tx: tx2,
            },
        );

        let selective_validator: TokenValidator = Arc::new(|_| true);
        heartbeat_tick(&connections, &selective_validator);

        // Only healthy connection remains
        assert_eq!(connections.len(), 1);
        assert!(connections.contains_key(&ConnectionId(1)));
    }

    #[test]
    fn event_broadcaster_impl_routes_to_event_user() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = new_client_tx();
        mgr.add_client_for_user("user-a".into(), "tok".into(), tx);
        let (tx_other, mut rx_other) = new_client_tx();
        mgr.add_client_for_user("user-b".into(), "tok-other".into(), tx_other);

        let broadcaster: &dyn EventBroadcaster = &mgr;
        broadcaster.broadcast(WebSocketMessage::new("via-trait", json!({"user_id": "user-a"})));

        let msg = rx.try_recv().unwrap();
        match msg {
            WsOutbound::Text(text) => {
                assert!(text.contains("via-trait"));
            }
            _ => panic!("expected Text"),
        }
        assert!(rx_other.try_recv().is_err());
    }

    #[test]
    fn event_broadcaster_impl_drops_unscoped_events() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = new_client_tx();
        mgr.add_client_for_user("user-a".into(), "tok".into(), tx);

        let broadcaster: &dyn EventBroadcaster = &mgr;
        broadcaster.broadcast(WebSocketMessage::new("via-trait", json!({})));

        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn default_creates_empty_manager() {
        let mgr = WebSocketManager::default();
        assert_eq!(mgr.client_count(), 0);
    }
}

#[cfg(test)]
mod replay_tests {
    use super::*;
    use crate::replay::MAX_REPLAY_FRAMES;
    use crate::types::PER_CONNECTION_BUFFER;
    use std::time::Duration;

    fn event(n: u64) -> WebSocketMessage<serde_json::Value> {
        WebSocketMessage::new("conversation.message", json!({"user_id": "user-a", "n": n}))
    }

    fn text(outbound: WsOutbound) -> serde_json::Value {
        match outbound {
            WsOutbound::Text(text) => serde_json::from_str(&text).unwrap(),
            other => panic!("expected a text frame, got {other:?}"),
        }
    }

    fn drain(rx: &mut mpsc::Receiver<WsOutbound>) -> Vec<serde_json::Value> {
        let mut frames = Vec::new();
        while let Ok(outbound) = rx.try_recv() {
            frames.push(text(outbound));
        }
        frames
    }

    fn seqs(frames: &[serde_json::Value]) -> Vec<u64> {
        frames.iter().filter_map(|frame| frame["seq"].as_u64()).collect()
    }

    /// Receive until `count` sequenced frames arrive, failing after a short wait.
    async fn recv_sequenced(rx: &mut mpsc::Receiver<WsOutbound>, count: usize) -> Vec<serde_json::Value> {
        let mut frames = Vec::new();
        while seqs(&frames).len() < count {
            let outbound = tokio::time::timeout(Duration::from_secs(5), rx.recv())
                .await
                .expect("timed out waiting for frames")
                .expect("channel closed");
            frames.push(text(outbound));
        }
        frames
    }

    #[test]
    fn user_frames_carry_contiguous_seq_and_epoch_without_changing_name_or_data() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_for_user("user-a".into(), "t".into(), tx);

        mgr.broadcast_to_user("user-a", event(1));
        mgr.broadcast_to_user("user-a", event(2));

        let frames = drain(&mut rx);
        assert_eq!(seqs(&frames), vec![1, 2]);
        assert_eq!(frames[0]["name"], "conversation.message");
        assert_eq!(frames[0]["data"], json!({"user_id": "user-a", "n": 1}));
        assert_eq!(frames[0]["epoch"], mgr.epoch());
        assert_eq!(frames[1]["epoch"], mgr.epoch());
    }

    #[test]
    fn sequences_are_independent_per_user_and_not_leaked_across_users() {
        let mgr = WebSocketManager::new();
        let (tx_a, mut rx_a) = mpsc::channel(PER_CONNECTION_BUFFER);
        let (tx_b, mut rx_b) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_for_user("user-a".into(), "a".into(), tx_a);
        mgr.add_client_for_user("user-b".into(), "b".into(), tx_b);

        mgr.broadcast_to_user("user-a", event(1));
        mgr.broadcast_to_user(
            "user-b",
            WebSocketMessage::new("conversation.message", json!({"user_id": "user-b"})),
        );
        mgr.broadcast_to_user("user-a", event(2));

        assert_eq!(seqs(&drain(&mut rx_a)), vec![1, 2]);
        let frames_b = drain(&mut rx_b);
        assert_eq!(seqs(&frames_b), vec![1]);
        assert_eq!(frames_b[0]["data"]["user_id"], "user-b");

        // A user-b client cannot resume into user-a's stream: its cursor is
        // checked against user-b's log only.
        let (tx_b2, mut rx_b2) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay(
            "user-b".into(),
            "b2".into(),
            tx_b2,
            Some(ResumeRequest {
                epoch: mgr.epoch().to_owned(),
                after_seq: 0,
            }),
        );
        let frames_b2 = drain(&mut rx_b2);
        assert_eq!(frames_b2[0]["name"], "realtime.ready");
        assert!(frames_b2.iter().all(|frame| frame["data"]["user_id"] != "user-a"));
    }

    #[test]
    fn fresh_replay_client_gets_ready_at_head_then_live_frames() {
        let mgr = WebSocketManager::new();
        mgr.broadcast_to_user("user-a", event(1));
        mgr.broadcast_to_user("user-a", event(2));

        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay("user-a".into(), "t".into(), tx, None);
        mgr.broadcast_to_user("user-a", event(3));

        let frames = drain(&mut rx);
        assert_eq!(frames[0]["name"], "realtime.ready");
        assert_eq!(
            frames[0]["data"],
            json!({"epoch": mgr.epoch(), "seq": 2, "resumed": false})
        );
        assert_eq!(seqs(&frames[1..]), vec![3]);
    }

    #[tokio::test]
    async fn resume_replays_missed_frames_in_order_before_newer_ones() {
        let mgr = WebSocketManager::new();
        for n in 1..=5 {
            mgr.broadcast_to_user("user-a", event(n));
        }

        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay(
            "user-a".into(),
            "t".into(),
            tx,
            Some(ResumeRequest {
                epoch: mgr.epoch().to_owned(),
                after_seq: 2,
            }),
        );
        // A frame published while catch-up is still running must arrive after
        // the replayed ones, exactly once.
        mgr.broadcast_to_user("user-a", event(6));

        let frames = recv_sequenced(&mut rx, 4).await;
        assert_eq!(frames[0]["name"], "realtime.ready");
        assert_eq!(frames[0]["data"]["seq"], 2);
        assert_eq!(frames[0]["data"]["resumed"], true);
        assert_eq!(seqs(&frames), vec![3, 4, 5, 6]);

        tokio::time::sleep(Duration::from_millis(50)).await;
        assert!(drain(&mut rx).is_empty(), "no frame may be delivered twice");
    }

    #[test]
    fn resume_from_another_epoch_requires_resync() {
        let mgr = WebSocketManager::new();
        mgr.broadcast_to_user("user-a", event(1));

        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay(
            "user-a".into(),
            "t".into(),
            tx,
            Some(ResumeRequest {
                epoch: "0-0".into(),
                after_seq: 0,
            }),
        );

        let frames = drain(&mut rx);
        assert_eq!(frames.len(), 1);
        assert_eq!(
            frames[0]["data"],
            json!({"epoch": mgr.epoch(), "seq": 1, "resumed": false})
        );
    }

    #[test]
    fn resume_outside_the_replay_window_requires_resync() {
        let mgr = WebSocketManager::new();
        let total = MAX_REPLAY_FRAMES as u64 + 10;
        for n in 1..=total {
            mgr.broadcast_to_user("user-a", event(n));
        }

        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay(
            "user-a".into(),
            "t".into(),
            tx,
            Some(ResumeRequest {
                epoch: mgr.epoch().to_owned(),
                after_seq: 1,
            }),
        );

        let frames = drain(&mut rx);
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0]["data"]["resumed"], false);
        assert_eq!(frames[0]["data"]["seq"], total);
    }

    #[test]
    fn resume_ahead_of_head_requires_resync() {
        let mgr = WebSocketManager::new();
        mgr.broadcast_to_user("user-a", event(1));

        let (tx, mut rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        mgr.add_client_with_replay(
            "user-a".into(),
            "t".into(),
            tx,
            Some(ResumeRequest {
                epoch: mgr.epoch().to_owned(),
                after_seq: 9,
            }),
        );

        let frames = drain(&mut rx);
        assert_eq!(
            frames[0]["data"],
            json!({"epoch": mgr.epoch(), "seq": 1, "resumed": false})
        );
    }

    #[tokio::test]
    async fn full_channel_catches_up_instead_of_dropping_frames() {
        let mgr = WebSocketManager::new();
        // A tiny channel stands in for a slow client.
        let (tx, mut rx) = mpsc::channel(2);
        mgr.add_client_for_user("user-a".into(), "t".into(), tx);

        let total = 50;
        for n in 1..=total {
            mgr.broadcast_to_user("user-a", event(n));
        }

        let frames = recv_sequenced(&mut rx, total as usize).await;
        assert_eq!(seqs(&frames), (1..=total).collect::<Vec<_>>());

        // Back on live fan-out: the next frame arrives directly.
        mgr.broadcast_to_user("user-a", event(total + 1));
        let next = recv_sequenced(&mut rx, 1).await;
        assert_eq!(seqs(&next), vec![total + 1]);
    }

    #[tokio::test]
    async fn lagging_past_the_replay_window_announces_a_resync() {
        let mgr = WebSocketManager::new();
        let (tx, mut rx) = mpsc::channel(1);
        mgr.add_client_for_user("user-a".into(), "t".into(), tx);

        // Frame 1 fills the channel; the rest overflow the replay window before
        // the client reads anything.
        let total = MAX_REPLAY_FRAMES as u64 + 20;
        for n in 1..=total {
            mgr.broadcast_to_user("user-a", event(n));
        }

        let first = text(rx.recv().await.unwrap());
        assert_eq!(first["seq"], 1);
        let mut resync = None;
        for _ in 0..(MAX_REPLAY_FRAMES + 50) {
            let frame = text(
                tokio::time::timeout(Duration::from_secs(5), rx.recv())
                    .await
                    .unwrap()
                    .unwrap(),
            );
            if frame["name"] == "realtime.ready" {
                resync = Some(frame);
                break;
            }
        }
        let resync = resync.expect("expected a realtime.ready resync frame");
        assert_eq!(resync["data"]["resumed"], false);
        assert_eq!(resync["data"]["seq"], total);
    }

    #[test]
    fn remove_client_forgets_delivery_state() {
        let mgr = WebSocketManager::new();
        let (tx, _rx) = mpsc::channel(PER_CONNECTION_BUFFER);
        let id = mgr.add_client_with_replay("user-a".into(), "t".into(), tx, None);
        assert!(mgr.delivery.contains_key(&id));
        mgr.remove_client(id);
        assert!(!mgr.delivery.contains_key(&id));
    }
}
