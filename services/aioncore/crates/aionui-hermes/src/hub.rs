//! Live state per profile: the gateway connection, the threads Uriel is
//! attached to, their event buffers, and the questions Hermes is waiting on.
//!
//! Nothing here is persisted. Buffers exist so a client that missed a pushed
//! event (iOS polling, a WebSocket reconnect) can fill the gap; the transcript
//! itself always comes from Hermes.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use aionui_api_types::{
    HERMES_AGENTS_CHANGED_EVENT, HERMES_PROMPT_OPENED_EVENT, HERMES_PROMPT_SETTLED_EVENT, HERMES_SESSION_EVENT,
    HERMES_THREADS_CHANGED_EVENT, HermesClarifyQuestionDto, HermesPromptDto, HermesPromptSettledDto,
    HermesSessionEventDto, WebSocketMessage,
};
use aionui_common::now_ms;
use aionui_realtime::EventBroadcaster;
use serde_json::{Value, json};
use tokio::sync::{Mutex, Notify, mpsc};

use crate::connection::{Connection, Inbound, METHOD_NOT_FOUND};
use crate::control::{self, REQUIRED_CAPABILITY};
use crate::domain::{ALLOWED_APPROVAL_CHOICES, HermesError};
use crate::media;
use crate::notice;

/// Events kept per thread for gap-filling.
const BUFFER_CAP: usize = 2000;
/// Threads one profile connection stays attached to; the oldest is detached.
const ATTACH_CAP: usize = 64;
const RECONNECT_ATTEMPTS: u32 = 20;

/// Push channel to Uriel clients. Implemented over [`EventBroadcaster`] in
/// production and by a recorder in tests.
pub trait EventSink: Send + Sync {
    fn emit(&self, name: &str, data: Value);

    /// A signed-in user is using the Hermes tab: pushes go to them from now on.
    fn note_viewer(&self, _user_id: &str) {}
}

/// The production sink: Uriel's realtime event bus.
///
/// The bus delivers an event to WebSocket clients only when it names a
/// `user_id` (anything else is dropped unless it is an allowlisted global
/// event), and only the per-user path is sequenced and replayed after a
/// reconnect or a full send queue. So every push is sent once per user who has
/// used the Hermes routes since the host started, with that user's id added.
pub struct BroadcastSink {
    bus: Arc<dyn EventBroadcaster>,
    viewers: std::sync::Mutex<HashSet<String>>,
}

impl BroadcastSink {
    pub fn new(bus: Arc<dyn EventBroadcaster>) -> Self {
        Self {
            bus,
            viewers: std::sync::Mutex::new(HashSet::new()),
        }
    }
}

impl EventSink for BroadcastSink {
    fn emit(&self, name: &str, data: Value) {
        let viewers: Vec<String> = self
            .viewers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .iter()
            .cloned()
            .collect();
        for user_id in viewers {
            let mut scoped = data.clone();
            if let Some(object) = scoped.as_object_mut() {
                object.insert("user_id".into(), Value::String(user_id));
                self.bus.broadcast(WebSocketMessage::new(name, scoped));
            }
        }
    }

    fn note_viewer(&self, user_id: &str) {
        let mut viewers = self.viewers.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if !viewers.contains(user_id) {
            viewers.insert(user_id.to_string());
        }
    }
}

#[derive(Debug, Default)]
struct EventBuffer {
    events: VecDeque<HermesSessionEventDto>,
    last_seq: u64,
}

impl EventBuffer {
    fn push(&mut self, profile: &str, session_id: &str, event_type: &str, payload: Value) -> HermesSessionEventDto {
        self.last_seq += 1;
        let event = HermesSessionEventDto {
            profile: profile.to_string(),
            session_id: session_id.to_string(),
            seq: self.last_seq,
            event_type: event_type.to_string(),
            payload,
            at_ms: now_ms(),
        };
        self.events.push_back(event.clone());
        while self.events.len() > BUFFER_CAP {
            self.events.pop_front();
        }
        event
    }

    /// Events after `after`, and whether some were already dropped.
    fn since(&self, after: u64) -> (Vec<HermesSessionEventDto>, bool) {
        let first = self.events.front().map_or(self.last_seq + 1, |e| e.seq);
        let truncated = after + 1 < first && after < self.last_seq;
        (
            self.events.iter().filter(|e| e.seq > after).cloned().collect(),
            truncated,
        )
    }
}

/// How an open question is answered.
#[derive(Debug, Clone)]
struct OpenPrompt {
    dto: HermesPromptDto,
    /// A server→client request id: answered with a JSON-RPC response.
    srq_id: Option<Value>,
    /// The execution generation: answered with `approval.respond` / `clarify.respond`.
    generation: Option<i64>,
}

#[derive(Default)]
struct LinkState {
    /// Attached threads, least recently used first, with their subscription ids.
    attached: Vec<(String, String)>,
    buffers: HashMap<String, EventBuffer>,
    prompts: HashMap<String, OpenPrompt>,
    /// Event-prompt ids folded into a server-request prompt (same clarify).
    aliases: HashMap<String, String>,
    /// Paths the agent delivered (`MEDIA:` tags) per thread: the only files
    /// the media route will serve for that thread.
    delivered: HashMap<String, HashSet<String>>,
    reconnecting: bool,
}

/// One Hermes profile and Uriel's live link to its gateway.
pub struct ProfileLink {
    pub name: String,
    pub home: PathBuf,
    root: PathBuf,
    sink: Arc<dyn EventSink>,
    conn: Mutex<Option<Arc<Connection>>>,
    state: std::sync::Mutex<LinkState>,
    /// Woken when this gateway reports that its sessions changed, so the
    /// activity tracker polls sooner than its interval.
    wake: Arc<Notify>,
    /// Set by [`Self::disconnect`]: the link never dials again.
    retired: std::sync::atomic::AtomicBool,
}

fn str_field(value: &Value, key: &str) -> Option<String> {
    value.get(key).and_then(Value::as_str).map(str::to_string)
}

fn string_list(value: &Value, key: &str) -> Vec<String> {
    value
        .get(key)
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(Value::as_str).map(str::to_string).collect())
        .unwrap_or_default()
}

fn approval_choices(offered: Vec<String>) -> Vec<String> {
    let offered = if offered.is_empty() {
        vec!["once".to_string(), "deny".to_string()]
    } else {
        offered
    };
    offered
        .into_iter()
        .filter(|c| ALLOWED_APPROVAL_CHOICES.contains(&c.as_str()))
        .collect()
}

impl ProfileLink {
    pub fn new(name: String, home: PathBuf, root: PathBuf, sink: Arc<dyn EventSink>) -> Arc<Self> {
        Self::with_wake(name, home, root, sink, Arc::new(Notify::new()))
    }

    /// As [`Self::new`], signalling `wake` on `sessions.changed` and on turn
    /// starts and ends.
    pub fn with_wake(
        name: String,
        home: PathBuf,
        root: PathBuf,
        sink: Arc<dyn EventSink>,
        wake: Arc<Notify>,
    ) -> Arc<Self> {
        Arc::new(Self {
            name,
            home,
            root,
            sink,
            conn: Mutex::new(None),
            state: std::sync::Mutex::new(LinkState::default()),
            wake,
            retired: std::sync::atomic::AtomicBool::new(false),
        })
    }

    /// Close the gateway connection for good (the Hermes integration was
    /// switched off): attached threads are forgotten and the link neither
    /// reconnects nor dials again.
    pub async fn disconnect(&self) {
        self.retired.store(true, std::sync::atomic::Ordering::SeqCst);
        self.lock().attached.clear();
        let conn = self.conn.lock().await.take();
        if let Some(conn) = conn {
            conn.close();
            tracing::info!(profile = %self.name, "hermes: gateway link closed (integration off)");
        }
    }

    fn is_retired(&self) -> bool {
        self.retired.load(std::sync::atomic::Ordering::SeqCst)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, LinkState> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn emit_profile(&self, name: &str) {
        self.sink.emit(name, json!({"profile": self.name}));
    }

    /// A live connection, if one is open right now (no dialling).
    pub async fn current(&self) -> Option<Arc<Connection>> {
        self.conn.lock().await.as_ref().filter(|c| !c.is_closed()).cloned()
    }

    /// The live connection, dialling the gateway when none is open.
    pub async fn connection(self: &Arc<Self>) -> Result<Arc<Connection>, HermesError> {
        if self.is_retired() {
            return Err(HermesError::Disabled);
        }
        let mut guard = self.conn.lock().await;
        if let Some(conn) = guard.as_ref().filter(|c| !c.is_closed()) {
            return Ok(conn.clone());
        }
        let resolution = control::resolve(&self.root, &self.home).await?.ok_or_else(|| {
            HermesError::GatewayUnavailable(format!("no Hermes gateway is running for {}", self.name))
        })?;
        let verdict = &resolution.verdict;
        if !verdict.attachable {
            let reason = verdict
                .message
                .clone()
                .or_else(|| verdict.detail.clone())
                .unwrap_or_else(|| format!("gateway {}", verdict.state));
            return Err(HermesError::GatewayUnavailable(reason));
        }
        let endpoint = verdict
            .endpoint
            .clone()
            .ok_or_else(|| HermesError::Protocol("attachable verdict without an endpoint".into()))?;
        if !endpoint.capabilities.iter().any(|c| c == REQUIRED_CAPABILITY) {
            return Err(HermesError::Protocol(
                "gateway lacks session authority; update Hermes".into(),
            ));
        }
        let ticket = control::mint_ticket(&resolution.socket, &endpoint).await?;
        let (tx, rx) = mpsc::unbounded_channel();
        let conn = Connection::connect(&endpoint, ticket, tx).await?;
        *guard = Some(conn.clone());
        drop(guard);
        self.lock().attached.clear(); // a new connection has no subscriptions yet
        tracing::info!(profile = %self.name, "hermes: attached to gateway");
        self.emit_profile(HERMES_AGENTS_CHANGED_EVENT);
        let link = self.clone();
        let pump_conn = conn.clone();
        tokio::spawn(async move { link.pump(pump_conn, rx).await });
        Ok(conn)
    }

    async fn pump(self: Arc<Self>, conn: Arc<Connection>, mut rx: mpsc::UnboundedReceiver<Inbound>) {
        while let Some(inbound) = rx.recv().await {
            match inbound {
                Inbound::Event {
                    event_type,
                    session_id,
                    payload,
                } => self.on_event(&event_type, session_id.as_deref(), payload),
                Inbound::ServerRequest { id, method, params } => self.on_server_request(&conn, id, &method, params),
                Inbound::Closed => break,
            }
        }
        self.on_closed(&conn).await;
    }

    async fn on_closed(self: &Arc<Self>, conn: &Arc<Connection>) {
        {
            let mut guard = self.conn.lock().await;
            if guard.as_ref().is_some_and(|c| Arc::ptr_eq(c, conn)) {
                *guard = None;
            }
        }
        tracing::info!(profile = %self.name, "hermes: gateway connection closed");
        // A server request dies with its connection; Hermes re-sends still-open
        // ones in the next resume's `open_requests`.
        let withdrawn: Vec<HermesPromptDto> = {
            let mut state = self.lock();
            let ids: Vec<String> = state
                .prompts
                .iter()
                .filter(|(_, p)| p.srq_id.is_some())
                .map(|(id, _)| id.clone())
                .collect();
            ids.iter()
                .filter_map(|id| state.prompts.remove(id))
                .map(|p| p.dto)
                .collect()
        };
        for dto in withdrawn {
            self.emit_settled(&dto.session_id, &dto.prompt_id, "withdrawn");
        }
        self.emit_profile(HERMES_AGENTS_CHANGED_EVENT);
        let should_reconnect = {
            let mut state = self.lock();
            let wanted = !state.attached.is_empty() && !state.reconnecting;
            if wanted {
                state.reconnecting = true;
            }
            wanted
        };
        if should_reconnect {
            tokio::spawn(self.clone().reconnect());
        }
    }

    /// Re-dial with backoff and re-attach the threads clients were watching.
    ///
    /// Boxed with an explicit `Send` bound: connect → pump → reconnect → connect
    /// is a cycle, and naming the future type breaks it for the compiler.
    fn reconnect(self: Arc<Self>) -> Pin<Box<dyn Future<Output = ()> + Send>> {
        Box::pin(async move {
            let sessions: Vec<String> = self.lock().attached.iter().map(|(s, _)| s.clone()).collect();
            let mut delay = Duration::from_secs(1);
            for _ in 0..RECONNECT_ATTEMPTS {
                tokio::time::sleep(delay).await;
                if self.is_retired() {
                    break;
                }
                if self.connection().await.is_ok() {
                    for session_id in &sessions {
                        if self.attach(session_id).await.is_ok() {
                            self.push_event(session_id, "uriel.resync", json!({"reason": "reconnected"}));
                        }
                    }
                    break;
                }
                delay = (delay * 2).min(Duration::from_secs(60));
            }
            self.lock().reconnecting = false;
        })
    }

    fn push_event(&self, session_id: &str, event_type: &str, payload: Value) {
        let event = {
            let mut state = self.lock();
            state
                .buffers
                .entry(session_id.to_string())
                .or_default()
                .push(&self.name, session_id, event_type, payload)
        };
        self.sink
            .emit(HERMES_SESSION_EVENT, serde_json::to_value(event).unwrap_or(Value::Null));
    }

    fn emit_settled(&self, session_id: &str, prompt_id: &str, outcome: &str) {
        let dto = HermesPromptSettledDto {
            profile: self.name.clone(),
            session_id: session_id.to_string(),
            prompt_id: prompt_id.to_string(),
            outcome: outcome.to_string(),
        };
        let data = serde_json::to_value(dto).unwrap_or(Value::Null);
        // Pollers (iOS) read questions from the thread's event stream.
        self.push_event(session_id, "uriel.promptSettled", data.clone());
        self.sink.emit(HERMES_PROMPT_SETTLED_EVENT, data);
    }

    /// Register (or merge) an open question and announce it once.
    fn open_prompt(&self, prompt: OpenPrompt) {
        let announce = {
            let mut state = self.lock();
            match state.prompts.get_mut(&prompt.dto.prompt_id) {
                Some(existing) => {
                    existing.srq_id = existing.srq_id.clone().or(prompt.srq_id);
                    existing.generation = existing.generation.or(prompt.generation);
                    None
                }
                None => {
                    let dto = prompt.dto.clone();
                    state.prompts.insert(dto.prompt_id.clone(), prompt);
                    Some(dto)
                }
            }
        };
        if let Some(dto) = announce {
            let session_id = dto.session_id.clone();
            let data = serde_json::to_value(dto).unwrap_or(Value::Null);
            self.push_event(&session_id, "uriel.promptOpened", data.clone());
            self.sink.emit(HERMES_PROMPT_OPENED_EVENT, data);
        }
    }

    fn settle_prompt(&self, prompt_id: &str, outcome: &str) {
        let removed = {
            let mut state = self.lock();
            let key = state.aliases.remove(prompt_id).unwrap_or_else(|| prompt_id.to_string());
            state.aliases.retain(|_, target| target != &key);
            state.prompts.remove(&key)
        };
        if let Some(prompt) = removed {
            self.emit_settled(&prompt.dto.session_id, &prompt.dto.prompt_id, outcome);
        }
    }

    fn event_prompt(&self, session_id: &str, kind: &str, payload: &Value) -> Option<OpenPrompt> {
        let prompt_id = str_field(payload, "prompt_id")?;
        let generation = payload.get("execution_generation").and_then(Value::as_i64);
        let timeout_s = payload.get("timeout_s").and_then(Value::as_f64);
        let dto = match kind {
            "approval" => HermesPromptDto {
                profile: self.name.clone(),
                session_id: session_id.to_string(),
                prompt_id,
                kind: "approval".into(),
                command: str_field(payload, "command"),
                description: str_field(payload, "description"),
                choices: approval_choices(string_list(payload, "choices")),
                questions: Vec::new(),
                timeout_s,
                opened_at_ms: now_ms(),
            },
            _ => HermesPromptDto {
                profile: self.name.clone(),
                session_id: session_id.to_string(),
                questions: vec![HermesClarifyQuestionDto {
                    qid: prompt_id.clone(),
                    question: str_field(payload, "question").unwrap_or_default(),
                    choices: string_list(payload, "choices"),
                    multi_select: payload.get("multi_select").and_then(Value::as_bool).unwrap_or(false),
                }],
                prompt_id,
                kind: "clarify".into(),
                command: None,
                description: None,
                choices: Vec::new(),
                timeout_s,
                opened_at_ms: now_ms(),
            },
        };
        Some(OpenPrompt {
            dto,
            srq_id: None,
            generation,
        })
    }

    /// A clarify event whose question an open server-request clarify already
    /// carries: fold it in instead of showing the question twice.
    fn fold_clarify_event(&self, session_id: &str, prompt: &OpenPrompt) -> bool {
        let question = prompt
            .dto
            .questions
            .first()
            .map(|q| q.question.clone())
            .unwrap_or_default();
        let mut state = self.lock();
        let target = state
            .prompts
            .values()
            .find(|p| {
                p.srq_id.is_some()
                    && p.dto.kind == "clarify"
                    && p.dto.session_id == session_id
                    && p.dto.questions.iter().any(|q| q.question == question)
            })
            .map(|p| p.dto.prompt_id.clone());
        match target {
            Some(target) => {
                state.aliases.insert(prompt.dto.prompt_id.clone(), target);
                true
            }
            None => false,
        }
    }

    pub(crate) fn on_event(&self, event_type: &str, session_id: Option<&str>, payload: Value) {
        match (event_type, session_id) {
            ("approval.request", Some(session)) => {
                if let Some(prompt) = self.event_prompt(session, "approval", &payload) {
                    self.open_prompt(prompt);
                }
            }
            ("clarify.request", Some(session)) => {
                if let Some(prompt) = self.event_prompt(session, "clarify", &payload)
                    && !self.fold_clarify_event(session, &prompt)
                {
                    self.open_prompt(prompt);
                }
            }
            ("approval.settled" | "clarify.settled" | "approval.cancelled", _) => {
                if let Some(prompt_id) = str_field(&payload, "prompt_id").or_else(|| str_field(&payload, "request_id"))
                {
                    self.settle_prompt(&prompt_id, "answered");
                }
            }
            ("request.cancel", _) => {
                let srq = payload.get("id").cloned();
                let key = {
                    let state = self.lock();
                    state
                        .prompts
                        .iter()
                        .find(|(_, p)| p.srq_id.is_some() && p.srq_id == srq)
                        .map(|(id, _)| id.clone())
                };
                if let Some(key) = key {
                    self.settle_prompt(&key, "withdrawn");
                }
            }
            ("sessions.changed", _) | (_, None) => {
                if event_type == "sessions.changed" {
                    self.emit_profile(HERMES_THREADS_CHANGED_EVENT);
                    self.wake.notify_one();
                }
            }
            // Everything else on a thread, `message.reaction` included, is
            // forwarded with Hermes's payload unchanged.
            (_, Some(session)) => {
                let changes_list = matches!(event_type, "session.title" | "message.complete" | "message.start");
                if matches!(event_type, "message.complete" | "message.start") {
                    self.wake.notify_one();
                }
                let payload = if event_type == "message.complete" {
                    self.render_complete(session, payload)
                } else {
                    payload
                };
                self.push_event(session, event_type, payload);
                if changes_list {
                    self.emit_profile(HERMES_THREADS_CHANGED_EVENT);
                }
            }
        }
    }

    pub(crate) fn on_server_request(&self, conn: &Connection, id: Value, method: &str, params: Value) {
        let session_id = str_field(&params, "session_id").unwrap_or_default();
        match method {
            "approval" if !session_id.is_empty() => {
                let Some(prompt_id) = str_field(&params, "request_id") else {
                    let _ = conn.respond_error(id, -32602, "approval request without request_id");
                    return;
                };
                self.open_prompt(OpenPrompt {
                    dto: HermesPromptDto {
                        profile: self.name.clone(),
                        session_id,
                        prompt_id,
                        kind: "approval".into(),
                        command: str_field(&params, "command"),
                        description: str_field(&params, "description"),
                        choices: approval_choices(string_list(&params, "choices")),
                        questions: Vec::new(),
                        timeout_s: None,
                        opened_at_ms: now_ms(),
                    },
                    srq_id: Some(id),
                    generation: None,
                });
            }
            "clarify" if !session_id.is_empty() => {
                let questions: Vec<HermesClarifyQuestionDto> = params
                    .get("questions")
                    .and_then(Value::as_array)
                    .map(|items| {
                        items
                            .iter()
                            .filter_map(|q| {
                                Some(HermesClarifyQuestionDto {
                                    qid: str_field(q, "qid")?,
                                    question: str_field(q, "question").unwrap_or_default(),
                                    choices: string_list(q, "choices"),
                                    multi_select: q.get("multi_select").and_then(Value::as_bool).unwrap_or(false),
                                })
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                let prompt_id = format!("srq:{}", id.as_str().map_or_else(|| id.to_string(), str::to_string));
                // Fold event-path cards for the same questions into this one.
                let folded: Vec<String> = {
                    let state = self.lock();
                    state
                        .prompts
                        .values()
                        .filter(|p| {
                            p.srq_id.is_none()
                                && p.dto.kind == "clarify"
                                && p.dto.session_id == session_id
                                && p.dto
                                    .questions
                                    .iter()
                                    .any(|q| questions.iter().any(|n| n.question == q.question))
                        })
                        .map(|p| p.dto.prompt_id.clone())
                        .collect()
                };
                for old in &folded {
                    let removed = self.lock().prompts.remove(old);
                    if let Some(p) = removed {
                        self.emit_settled(&p.dto.session_id, &p.dto.prompt_id, "withdrawn");
                    }
                    self.lock().aliases.insert(old.clone(), prompt_id.clone());
                }
                self.open_prompt(OpenPrompt {
                    dto: HermesPromptDto {
                        profile: self.name.clone(),
                        session_id,
                        prompt_id,
                        kind: "clarify".into(),
                        command: None,
                        description: None,
                        choices: Vec::new(),
                        questions,
                        timeout_s: None,
                        opened_at_ms: now_ms(),
                    },
                    srq_id: Some(id),
                    generation: None,
                });
            }
            other => {
                // sudo, secret, vault.*, terminal.read, preview.act, …: Uriel never
                // collects passwords or secrets and has no desktop bridges. Failing
                // fast lets the agent move on instead of waiting out a timeout.
                tracing::info!(profile = %self.name, method = other, "hermes: declined a server request Uriel does not serve");
                let _ = conn.respond_error(id, METHOD_NOT_FOUND, "Uriel does not answer this request");
            }
        }
    }

    /// Attach (or refresh the attachment to) a thread: subscribe this
    /// connection to its live events and return Hermes's snapshot.
    pub async fn attach(self: &Arc<Self>, session_id: &str) -> Result<Value, HermesError> {
        let conn = self.connection().await?;
        let snapshot = conn
            .call(
                "session.resume",
                json!({"session_id": session_id, "omit_messages": true}),
            )
            .await?;
        let subscription = str_field(&snapshot, "subscription_id").unwrap_or_default();
        let evicted = {
            let mut state = self.lock();
            state.attached.retain(|(s, _)| s != session_id);
            state.attached.push((session_id.to_string(), subscription));
            if state.attached.len() > ATTACH_CAP {
                Some(state.attached.remove(0))
            } else {
                None
            }
        };
        if let Some((old, subscription)) = evicted {
            let _ = conn
                .call(
                    "session.detach",
                    json!({"session_id": old, "subscription_id": subscription}),
                )
                .await;
        }
        let generation = snapshot.get("execution_generation").and_then(Value::as_i64);
        for prompt in snapshot
            .get("prompts")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default()
        {
            let kind = prompt
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("approval")
                .to_string();
            if let Some(mut open) = self.event_prompt(session_id, &kind, &prompt) {
                open.generation = open.generation.or(generation);
                if kind == "clarify" && self.fold_clarify_event(session_id, &open) {
                    continue;
                }
                self.open_prompt(open);
            }
        }
        for request in snapshot
            .get("open_requests")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default()
        {
            if let (Some(id), Some(method)) = (
                request.get("id").cloned(),
                request.get("method").and_then(Value::as_str),
            ) {
                let params = request.get("params").cloned().unwrap_or(Value::Null);
                self.on_server_request(&conn, id, method, params);
            }
        }
        Ok(snapshot)
    }

    /// Record files the agent delivered on a thread.
    pub fn record_delivered<'a>(&self, session_id: &str, paths: impl IntoIterator<Item = &'a str>) {
        let mut state = self.lock();
        let set = state.delivered.entry(session_id.to_string()).or_default();
        set.extend(paths.into_iter().map(str::to_string));
    }

    pub fn is_delivered(&self, session_id: &str, path: &str) -> bool {
        self.lock()
            .delivered
            .get(session_id)
            .is_some_and(|set| set.contains(path))
    }

    /// Add `urielText` / `urielMedia` to a `message.complete` payload, so a
    /// client can show delivered files the moment the turn ends.
    fn render_complete(&self, session_id: &str, mut payload: Value) -> Value {
        let Some(text) = payload.get("text").and_then(Value::as_str).map(str::to_string) else {
            return payload;
        };
        // A reply that is only Hermes's no-reply marker is not text to show.
        if notice::is_silence(&text) {
            if let Some(object) = payload.as_object_mut() {
                object.insert("urielText".into(), Value::String(String::new()));
                object.insert("urielMedia".into(), Value::Array(Vec::new()));
                object.insert("urielSilent".into(), Value::Bool(true));
            }
            return payload;
        }
        let rendered = media::render(notice::strip_trailing_silence(&text));
        self.record_delivered(session_id, rendered.media.iter().map(|m| m.path.as_str()));
        let dtos = media::to_dtos(&rendered.media, &self.name, session_id);
        if let Some(object) = payload.as_object_mut() {
            object.insert("urielText".into(), Value::String(rendered.text));
            object.insert("urielMedia".into(), serde_json::to_value(dtos).unwrap_or(Value::Null));
        }
        payload
    }

    pub fn last_seq(&self, session_id: &str) -> u64 {
        self.lock().buffers.get(session_id).map_or(0, |b| b.last_seq)
    }

    pub fn events_since(&self, session_id: &str, after: u64) -> (Vec<HermesSessionEventDto>, u64, bool) {
        let state = self.lock();
        match state.buffers.get(session_id) {
            Some(buffer) => {
                let (events, truncated) = buffer.since(after);
                (events, buffer.last_seq, truncated)
            }
            None => (Vec::new(), 0, false),
        }
    }

    pub fn prompts_for(&self, session_id: &str) -> Vec<HermesPromptDto> {
        let mut prompts: Vec<HermesPromptDto> = self
            .lock()
            .prompts
            .values()
            .filter(|p| p.dto.session_id == session_id)
            .map(|p| p.dto.clone())
            .collect();
        prompts.sort_by_key(|p| p.opened_at_ms);
        prompts
    }

    /// Answer an open question on `session_id`.
    pub async fn respond(
        self: &Arc<Self>,
        session_id: &str,
        prompt_id: &str,
        choice: Option<&str>,
        answers: Option<&BTreeMap<String, Option<String>>>,
    ) -> Result<(), HermesError> {
        let prompt = {
            let state = self.lock();
            let key = state
                .aliases
                .get(prompt_id)
                .cloned()
                .unwrap_or_else(|| prompt_id.to_string());
            state.prompts.get(&key).cloned()
        }
        .filter(|p| p.dto.session_id == session_id)
        .ok_or(HermesError::UnknownPrompt)?;
        let conn = self.connection().await?;

        match prompt.dto.kind.as_str() {
            "approval" => {
                let choice = choice.ok_or_else(|| HermesError::InvalidInput("choice is required".into()))?;
                if !prompt.dto.choices.iter().any(|c| c == choice) {
                    return Err(HermesError::InvalidInput(format!("'{choice}' is not offered here")));
                }
                match (&prompt.srq_id, prompt.generation) {
                    (Some(id), _) => conn.respond(id.clone(), json!({"choice": choice}))?,
                    (None, generation) => {
                        let generation = match generation {
                            Some(g) => g,
                            None => self.generation(session_id).await?,
                        };
                        conn.call(
                            "approval.respond",
                            json!({"session_id": session_id, "execution_generation": generation,
                                   "prompt_id": prompt.dto.prompt_id, "choice": choice}),
                        )
                        .await?;
                    }
                }
            }
            _ => match (&prompt.srq_id, answers) {
                (Some(id), Some(answers)) => {
                    conn.respond(id.clone(), json!({"answers": answers, "outcome": "submitted"}))?
                }
                (Some(id), None) => conn.respond(id.clone(), json!({"outcome": "cancelled"}))?,
                (None, answers) => {
                    let answer = answers
                        .and_then(|a| {
                            a.get(&prompt.dto.prompt_id)
                                .cloned()
                                .or_else(|| a.values().next().cloned())
                        })
                        .flatten()
                        .ok_or_else(|| HermesError::InvalidInput("an answer is required".into()))?;
                    let generation = match prompt.generation {
                        Some(g) => g,
                        None => self.generation(session_id).await?,
                    };
                    conn.call(
                        "clarify.respond",
                        json!({"session_id": session_id, "execution_generation": generation,
                               "prompt_id": prompt.dto.prompt_id, "answer": answer}),
                    )
                    .await?;
                }
            },
        }
        self.settle_prompt(&prompt.dto.prompt_id, "answered");
        Ok(())
    }

    /// The thread's current execution generation (a fresh snapshot poll).
    pub async fn generation(self: &Arc<Self>, session_id: &str) -> Result<i64, HermesError> {
        self.attach(session_id)
            .await?
            .get("execution_generation")
            .and_then(Value::as_i64)
            .ok_or_else(|| HermesError::Protocol("snapshot without execution_generation".into()))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[derive(Default)]
    pub struct Recorder(pub std::sync::Mutex<Vec<(String, Value)>>);

    impl EventSink for Recorder {
        fn emit(&self, name: &str, data: Value) {
            self.0.lock().unwrap().push((name.to_string(), data));
        }
    }

    impl Recorder {
        pub fn names(&self) -> Vec<String> {
            self.0.lock().unwrap().iter().map(|(n, _)| n.clone()).collect()
        }
    }

    fn link() -> (Arc<ProfileLink>, Arc<Recorder>) {
        let recorder = Arc::new(Recorder::default());
        let link = ProfileLink::new("demo-agent".into(), "/h".into(), "/r".into(), recorder.clone());
        (link, recorder)
    }

    #[derive(Default)]
    struct FakeBus(std::sync::Mutex<Vec<WebSocketMessage<Value>>>);

    impl EventBroadcaster for FakeBus {
        fn broadcast(&self, event: WebSocketMessage<Value>) {
            self.0.lock().unwrap().push(event);
        }
    }

    #[test]
    fn pushes_reach_each_hermes_viewer_with_their_user_id() {
        let bus = Arc::new(FakeBus::default());
        let sink = BroadcastSink::new(bus.clone());
        // Nobody has opened Hermes yet: an event without a `user_id` would only be
        // dropped by the WebSocket bridge, so none is sent.
        sink.emit(HERMES_SESSION_EVENT, json!({"profile": "demo-agent", "seq": 1}));
        assert!(bus.0.lock().unwrap().is_empty());

        sink.note_viewer("user-a");
        sink.note_viewer("user-a");
        sink.note_viewer("user-b");
        sink.emit(HERMES_SESSION_EVENT, json!({"profile": "demo-agent", "seq": 2}));
        let sent = bus.0.lock().unwrap();
        let mut users: Vec<&str> = sent.iter().map(|e| e.data["user_id"].as_str().unwrap()).collect();
        users.sort_unstable();
        assert_eq!(users, vec!["user-a", "user-b"]);
        assert!(
            sent.iter()
                .all(|e| e.name == HERMES_SESSION_EVENT && e.data["seq"] == 2)
        );
    }

    #[test]
    fn buffer_reports_truncation_only_for_dropped_events() {
        let mut buffer = EventBuffer::default();
        for _ in 0..(BUFFER_CAP + 5) {
            buffer.push("p", "s", "message.delta", json!({}));
        }
        let (events, truncated) = buffer.since(0);
        assert!(truncated);
        assert_eq!(events.len(), BUFFER_CAP);
        let (events, truncated) = buffer.since(buffer.last_seq - 1);
        assert!(!truncated);
        assert_eq!(events.len(), 1);
        let (events, truncated) = buffer.since(buffer.last_seq);
        assert!(!truncated && events.is_empty());
    }

    #[test]
    fn session_events_are_sequenced_and_pushed() {
        let (link, recorder) = link();
        link.on_event("message.delta", Some("s1"), json!({"text": "hi"}));
        link.on_event("message.complete", Some("s1"), json!({"text": "hi"}));
        let (events, last, truncated) = link.events_since("s1", 0);
        assert_eq!((events.len(), last, truncated), (2, 2, false));
        assert_eq!(events[0].event_type, "message.delta");
        assert_eq!(
            recorder.names(),
            vec![HERMES_SESSION_EVENT, HERMES_SESSION_EVENT, HERMES_THREADS_CHANGED_EVENT]
        );
        let (_, data) = recorder.0.lock().unwrap()[0].clone();
        assert_eq!(data["profile"], "demo-agent");
        assert_eq!(data["sessionId"], "s1");
        assert_eq!(data["seq"], 1);
        assert_eq!(data["type"], "message.delta");
    }

    #[test]
    fn approval_events_open_once_and_never_offer_always() {
        let (link, recorder) = link();
        let payload = json!({"kind": "approval", "prompt_id": "p1", "execution_generation": 3,
                             "command": "rm -rf build", "choices": ["once", "deny", "session", "always"]});
        link.on_event("approval.request", Some("s1"), payload.clone());
        link.on_event("approval.request", Some("s1"), payload);
        let prompts = link.prompts_for("s1");
        assert_eq!(prompts.len(), 1);
        assert_eq!(prompts[0].choices, vec!["once", "deny", "session"]);
        assert_eq!(recorder.names(), vec![HERMES_SESSION_EVENT, HERMES_PROMPT_OPENED_EVENT]);
        link.on_event("approval.settled", Some("s1"), json!({"prompt_id": "p1"}));
        assert!(link.prompts_for("s1").is_empty());
        assert_eq!(recorder.names().last().unwrap(), HERMES_PROMPT_SETTLED_EVENT);
        // The buffer carries both for pollers.
        let (events, _, _) = link.events_since("s1", 0);
        let types: Vec<&str> = events.iter().map(|e| e.event_type.as_str()).collect();
        assert_eq!(types, vec!["uriel.promptOpened", "uriel.promptSettled"]);
        assert_eq!(events[0].payload["promptId"], "p1");
    }

    #[test]
    fn message_complete_gains_rendered_media_and_allowlists_it() {
        let (link, _recorder) = link();
        link.on_event(
            "message.complete",
            Some("s1"),
            json!({"text": "Here:\nMEDIA:/tmp/out/a.png", "status": "complete"}),
        );
        let (events, _, _) = link.events_since("s1", 0);
        let payload = &events[0].payload;
        assert_eq!(payload["urielText"], "Here:\n![a.png](media:0)");
        assert_eq!(payload["urielMedia"][0]["kind"], "image");
        assert_eq!(
            payload["text"], "Here:\nMEDIA:/tmp/out/a.png",
            "Hermes's own text is untouched"
        );
        assert!(link.is_delivered("s1", "/tmp/out/a.png"));
        assert!(!link.is_delivered("s2", "/tmp/out/a.png"));
    }

    #[test]
    fn a_no_reply_marker_is_flagged_silent_instead_of_shown() {
        let (link, _recorder) = link();
        link.on_event(
            "message.complete",
            Some("s1"),
            json!({"text": "[SILENT]", "status": "complete"}),
        );
        link.on_event(
            "message.complete",
            Some("s1"),
            json!({"text": "Done.\n\nNO_REPLY", "status": "complete"}),
        );
        let (events, _, _) = link.events_since("s1", 0);
        assert_eq!(events[0].payload["urielSilent"], true);
        assert_eq!(events[0].payload["urielText"], "");
        assert_eq!(events[0].payload["text"], "[SILENT]", "Hermes's own text is untouched");
        assert!(events[1].payload.get("urielSilent").is_none());
        assert_eq!(events[1].payload["urielText"], "Done.");
    }

    #[tokio::test]
    async fn sessions_changed_maps_to_threads_changed_and_wakes_the_tracker() {
        let recorder = Arc::new(Recorder::default());
        let wake = Arc::new(Notify::new());
        let link = ProfileLink::with_wake(
            "demo-agent".into(),
            "/h".into(),
            "/r".into(),
            recorder.clone(),
            wake.clone(),
        );
        link.on_event("sessions.changed", None, json!({}));
        link.on_event("skills.changed", None, json!({}));
        assert_eq!(recorder.names(), vec![HERMES_THREADS_CHANGED_EVENT]);
        tokio::time::timeout(Duration::from_millis(100), wake.notified())
            .await
            .expect("woken");
    }

    #[test]
    fn agent_reactions_are_forwarded_unchanged() {
        // Payload shape: `tools/react_to_message_tool.py` (`MessageReactionPayload`).
        let (link, recorder) = link();
        let payload = json!({"row_id": 42, "role": "user",
                             "reactions": [{"emoji": "👍", "author": "agent", "at": 1795199504.5}]});
        link.on_event("message.reaction", Some("s1"), payload.clone());
        let (events, _, _) = link.events_since("s1", 0);
        assert_eq!(events[0].event_type, "message.reaction");
        assert_eq!(events[0].payload, payload);
        assert_eq!(recorder.names(), vec![HERMES_SESSION_EVENT]);
    }

    #[test]
    fn clarify_event_folds_into_matching_server_request() {
        let (link, _recorder) = link();
        link.open_prompt(OpenPrompt {
            dto: HermesPromptDto {
                profile: "demo-agent".into(),
                session_id: "s1".into(),
                prompt_id: "srq:srq-1".into(),
                kind: "clarify".into(),
                command: None,
                description: None,
                choices: vec![],
                questions: vec![HermesClarifyQuestionDto {
                    qid: "q1".into(),
                    question: "Which repo?".into(),
                    choices: vec![],
                    multi_select: false,
                }],
                timeout_s: None,
                opened_at_ms: 0,
            },
            srq_id: Some(json!("srq-1")),
            generation: None,
        });
        link.on_event(
            "clarify.request",
            Some("s1"),
            json!({"prompt_id": "c9", "question": "Which repo?", "execution_generation": 1}),
        );
        assert_eq!(link.prompts_for("s1").len(), 1);
        // Settling through the event id settles the folded server-request prompt.
        link.on_event("clarify.settled", Some("s1"), json!({"prompt_id": "c9"}));
        assert!(link.prompts_for("s1").is_empty());
    }
}
