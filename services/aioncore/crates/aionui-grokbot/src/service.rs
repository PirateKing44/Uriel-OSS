//! Read-side service.
//!
//! Pure projection: reads Grok Bot's store, joins what the sidebar needs, and
//! hands back owned values. No caching, no table, no writes — a `roster()` call
//! is a handful of small file reads, which is why no cache is worth the
//! invalidation risk yet.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::Value;

use crate::control::{self, CdpClient, ControlError, MessageLocator, PageTarget};
use crate::domain::{
    Agent, FileDownload, GrokBotError, ReactOutcome, Reaction, ReplyMode, RosterSnapshot, Section, SendOutcome,
    Transcript, TranscriptMessage, UNASSIGNED_SECTION_ID, role_for_kind,
};
use crate::events::{EventSink, NoSink};
use crate::files::{self, ReadPath};
use crate::status::{ControlBlocker, ControlStatus, probe_control};
use crate::store::{Leaf, Store, keys};
use crate::trust;

/// Grok Bot caps a transcript replica; at the cap the head has been dropped.
const REPLICA_ENTRY_CAP: usize = 200;
/// Previews are one line in the sidebar, so trim here rather than in every client.
const PREVIEW_CHARS: usize = 160;
const UNASSIGNED_SECTION_NAME: &str = "Unassigned";
/// A send is confirmed by the app's own write to disk. Generous, because a busy
/// app flushes late; short enough that a wedged send still answers.
const SEND_CONFIRM_TIMEOUT: Duration = Duration::from_secs(12);
const SEND_POLL: Duration = Duration::from_millis(250);
/// How long to wait for the app to actually exit before relaunching it.
const QUIT_WAIT: Duration = Duration::from_secs(10);

/// Where the human-readable body of an entry can live. Grok Bot uses `content`
/// for chat turns and `secondaryText` for call rows; the rest are belt-and-braces.
const BODY_KEYS: [&str; 4] = ["content", "text", "message", "secondaryText"];
/// Timestamp aliases, newest naming first.
const TIME_KEYS: [&str; 4] = ["timestampMs", "ts", "at", "createdAt"];
/// How much of the target a quoted reply carries when the app's Reply is out of reach.
const REPLY_QUOTE_CHARS: usize = 200;

/// The emoji Uriel offers, each with the name Grok Bot's emoji picker finds it
/// by. The first five are Grok Bot's own quick-bar defaults (`ZEn` in the app's
/// renderer bundle); anything else is refused rather than typed into the app.
pub const REACTIONS: &[(&str, &str)] = &[
    ("👍", "thumbs up"),
    ("👎", "thumbs down"),
    ("❤️", "red heart"),
    ("😂", "face with tears of joy"),
    ("🎉", "party popper"),
    ("😮", "face with open mouth"),
    ("😢", "crying face"),
    ("🙏", "folded hands"),
    ("👏", "clapping hands"),
    ("🔥", "fire"),
    ("✅", "check mark button"),
    ("👀", "eyes"),
    ("💯", "hundred points"),
    ("🚀", "rocket"),
    ("🤔", "thinking face"),
    ("😍", "smiling face with heart-eyes"),
];

#[derive(Clone)]
pub struct GrokBotService {
    store: Store,
    /// Where the replica watcher's `grokbot.*` events go.
    pub(crate) sink: Arc<dyn EventSink>,
    /// The watcher is running, so clients may rely on pushes.
    pub(crate) watching: Arc<AtomicBool>,
    /// Bumped to stop the running watcher; a watcher task exits once its
    /// generation is no longer current.
    pub(crate) watch_generation: Arc<AtomicU64>,
    /// The host's "Link Grok Bot" switch. While off the routes refuse
    /// (`GROKBOT_DISABLED`), the watcher is stopped and nothing is pushed.
    enabled: Arc<AtomicBool>,
    /// The switch has been applied once: the first application is the host
    /// starting up, which never touches the user's running app.
    switch_applied: Arc<AtomicBool>,
    /// The app process Uriel last relaunched with a debugger socket, and the
    /// port it chose: `(pid, port)`.
    launched: Arc<Mutex<Option<(u32, u16)>>>,
    /// The `(pid, port)` last confirmed as Grok Bot's; re-checked when either changes.
    trusted: Arc<Mutex<Option<(u32, u16)>>>,
}

impl std::fmt::Debug for GrokBotService {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GrokBotService")
            .field("store", &self.store)
            .field("watching", &self.pushes_events())
            .finish_non_exhaustive()
    }
}

impl GrokBotService {
    /// No push channel: reads and commands only (the examples use this).
    pub fn new(store: Store) -> Self {
        Self::with_sink(store, Arc::new(NoSink))
    }

    /// Changes found by [`GrokBotService::start_watcher`] are pushed to `sink`.
    pub fn with_sink(store: Store, sink: Arc<dyn EventSink>) -> Self {
        Self {
            store,
            sink,
            watching: Arc::new(AtomicBool::new(false)),
            watch_generation: Arc::new(AtomicU64::new(0)),
            enabled: Arc::new(AtomicBool::new(true)),
            switch_applied: Arc::new(AtomicBool::new(false)),
            launched: Arc::new(Mutex::new(None)),
            trusted: Arc::new(Mutex::new(None)),
        }
    }

    /// Default wiring: Grok Bot's standard per-user location.
    pub fn from_env() -> Self {
        Self::new(Store::locate())
    }

    /// Default location, pushing changes through `sink`.
    pub fn from_env_with_sink(sink: Arc<dyn EventSink>) -> Self {
        Self::with_sink(Store::locate(), sink)
    }

    pub fn store(&self) -> &Store {
        &self.store
    }

    /// A signed-in user called a Grok Bot route: changes are pushed to them.
    pub fn note_viewer(&self, user_id: &str) {
        self.sink.note_viewer(user_id);
    }

    /// The replica watcher runs, so the `grokbot.*` events are being sent.
    pub fn pushes_events(&self) -> bool {
        self.watching.load(Ordering::SeqCst)
    }

    /// The host's "Link Grok Bot" switch is on. A service starts switched on;
    /// the host applies its switch through [`Self::set_enabled`] before
    /// serving a request.
    pub fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::SeqCst)
    }

    /// Apply the host's "Link Grok Bot" switch, at runtime.
    ///
    /// On: the watcher starts and the mirror behaves as before. Off: the
    /// watcher stops, nothing more is pushed, and if the app is running with a
    /// debugger socket, it is quit and reopened without one, in the background
    /// (so the switch flips at once). The first call is the host applying its
    /// saved switch at startup; it never quits the user's app.
    pub fn set_enabled(self: &Arc<Self>, enabled: bool) {
        let was = self.enabled.swap(enabled, Ordering::SeqCst);
        let startup = !self.switch_applied.swap(true, Ordering::SeqCst);
        if enabled {
            if !was || startup {
                tracing::info!("grokbot: integration switched on");
            }
            self.start_watcher();
            return;
        }
        self.stop_watcher();
        if startup || !was {
            return;
        }
        tracing::info!("grokbot: integration switched off");
        let Ok(runtime) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let service = self.clone();
        runtime.spawn(async move {
            match service.shutdown_control().await {
                Ok(true) => tracing::info!("grokbot: debugger socket closed (integration off)"),
                Ok(false) => {}
                Err(error) => {
                    tracing::warn!(code = error.code(), %error, "grokbot: could not close the debugger socket")
                }
            }
        });
    }

    pub fn control(&self) -> ControlStatus {
        probe_control(&self.store)
    }

    /// The whole mirrored sidebar: sections, then bots, plus how to reach the app.
    pub fn roster(&self) -> Result<RosterSnapshot, GrokBotError> {
        let control = self.control();

        let Some((roster_leaf, roster)) = self.store.read_key(keys::ROSTER)? else {
            return Err(GrokBotError::EntryMissing(keys::ROSTER.to_string()));
        };

        let removed: Vec<String> = roster
            .get("removedIds")
            .and_then(Value::as_array)
            .map(|ids| ids.iter().filter_map(Value::as_str).map(str::to_string).collect())
            .unwrap_or_default();

        // Section membership, and the named sections in Grok Bot's own order.
        // Grok Bot persists its own catch-all (`__agents__`) too; we drop it and
        // re-synthesise it last so unassigned bots can never be double-listed.
        let mut sections: Vec<Section> = Vec::new();
        let mut section_of: Vec<(String, String)> = Vec::new();
        if let Some((_, sidebar)) = self.store.read_key(keys::SECTIONS)? {
            for item in sidebar.get("sections").and_then(Value::as_array).into_iter().flatten() {
                let Some(id) = text(item.get("id")) else {
                    continue;
                };
                let agent_ids: Vec<String> = item
                    .get("agentIds")
                    .and_then(Value::as_array)
                    .map(|ids| ids.iter().filter_map(Value::as_str).map(str::to_string).collect())
                    .unwrap_or_default();
                if id == UNASSIGNED_SECTION_ID {
                    continue;
                }
                if let Some(existing) = sections.iter_mut().find(|section| section.id == id) {
                    existing.agent_count = agent_ids.len() as u32;
                    continue;
                }
                for agent_id in &agent_ids {
                    section_of.push((agent_id.clone(), id.clone()));
                }
                sections.push(Section {
                    id,
                    name: text(item.get("name")).unwrap_or_else(|| "Section".to_string()),
                    agent_count: agent_ids.len() as u32,
                    unread_count: 0,
                });
            }
        }

        let mut agents: Vec<Agent> = Vec::new();
        for row in roster.get("rows").and_then(Value::as_array).into_iter().flatten() {
            let Some(id) = text(row.get("id")) else {
                continue;
            };
            if removed.contains(&id) {
                continue;
            }
            let section_id = section_of
                .iter()
                .find(|(agent_id, _)| agent_id == &id)
                .map(|(_, section)| section.clone())
                .unwrap_or_else(|| UNASSIGNED_SECTION_ID.to_string());
            agents.push(Agent {
                name: text(row.get("name")).unwrap_or_else(|| "Untitled bot".to_string()),
                description: text(row.get("description")).unwrap_or_default(),
                avatar_shape: text(row.get("avatarShape")),
                avatar_color: text(row.get("avatarColor")),
                has_unread: row.get("hasUnread").and_then(Value::as_bool).unwrap_or(false),
                unread_count: int(row.get("unreadCount")).unwrap_or(0).clamp(0, u32::MAX as i64) as u32,
                last_message_preview: row
                    .get("lastEntry")
                    .and_then(|entry| text(entry.get("text")))
                    .map(|text| preview(&text)),
                last_activity_at_ms: int(row.get("lastActivityAt")),
                awaiting_user_response: row
                    .get("awaitingUserResponse")
                    .and_then(Value::as_bool)
                    .unwrap_or(false),
                harness: text(row.get("harness")),
                visibility: text(row.get("visibility")),
                section_id,
                id,
            });
        }

        // Only sections that actually hold a listed bot, then the catch-all last.
        sections.retain(|section| agents.iter().any(|agent| agent.section_id == section.id));
        let unassigned: Vec<&Agent> = agents
            .iter()
            .filter(|agent| agent.section_id == UNASSIGNED_SECTION_ID)
            .collect();
        if !unassigned.is_empty() {
            sections.push(Section {
                id: UNASSIGNED_SECTION_ID.to_string(),
                name: UNASSIGNED_SECTION_NAME.to_string(),
                agent_count: unassigned.len() as u32,
                unread_count: 0,
            });
        }

        let unread_total = agents.iter().map(|agent| agent.unread_count).sum();
        for section in &mut sections {
            section.unread_count = agents
                .iter()
                .filter(|agent| agent.section_id == section.id)
                .map(|agent| agent.unread_count)
                .sum();
        }

        let selected_agent_id = self
            .store
            .read_key(keys::SELECTION)?
            .and_then(|(_, value)| text(value.get("agentId")));

        Ok(RosterSnapshot {
            fingerprint: roster_leaf.identity(),
            sections,
            agents,
            selected_agent_id,
            unread_total,
            live: control.controllable,
        })
    }

    /// One bot's conversation. A bot that exists but has never been messaged has
    /// no replica — that is an empty thread, not an error.
    pub fn transcript(&self, agent_id: &str) -> Result<Transcript, GrokBotError> {
        let marker = format!("{}{}", keys::TRANSCRIPT_PREFIX, agent_id);
        if let Some((leaf, value)) = self.store.read_key(&marker)? {
            let raw = value.get("entries").and_then(Value::as_array);
            let viewer = self.viewer();
            // `send-message` rows are the bot's replies, not an echo of the user's
            // turn, so keep every entry — dropping "acked" rows hid the replies.
            let entries: Vec<TranscriptMessage> = raw
                .into_iter()
                .flatten()
                .map(|entry| normalize_entry(entry, viewer.as_deref()))
                .collect();
            return Ok(Transcript {
                agent_id: agent_id.to_string(),
                fingerprint: leaf.identity(),
                // The cap applies to what Grok Bot stored, not what we kept.
                truncated: raw.map(|entries| entries.len() >= REPLICA_ENTRY_CAP).unwrap_or(false),
                entries,
            });
        }

        if self.roster()?.agent(agent_id).is_none() {
            return Err(GrokBotError::UnknownAgent(agent_id.to_string()));
        }
        Ok(Transcript {
            agent_id: agent_id.to_string(),
            entries: Vec::new(),
            truncated: false,
            fingerprint: "empty".to_string(),
        })
    }

    /// Store entry backing the roster, for change detection by a watcher.
    pub fn roster_leaf(&self) -> Result<Option<Leaf>, GrokBotError> {
        self.store.find(keys::ROSTER)
    }

    /// The signed-in account as the app's bridge spells it (`auth0|user_…`):
    /// the `viewSlot` its file reads are scoped to, and the `by` a teammate-shared
    /// reaction carries for the owner.
    pub fn viewer(&self) -> Option<String> {
        let slot = self.store.account_slot().ok().flatten()?;
        files::percent_decode(&slot)
    }

    /// One entry of a bot's thread, by Grok Bot's entry id.
    pub fn entry(&self, agent_id: &str, entry_id: &str) -> Result<TranscriptMessage, ControlError> {
        self.transcript(agent_id)?
            .entries
            .into_iter()
            .find(|entry| entry.id.as_deref() == Some(entry_id))
            .ok_or_else(|| ControlError::EntryNotFound(entry_id.to_string()))
    }

    /// The app's window target, asking for a window when it has none. The
    /// debugger socket is confirmed as Grok Bot's first ([`Self::confirm_socket`]).
    async fn command_target(&self) -> Result<PageTarget, ControlError> {
        let status = self.control();
        let Some(port) = status.control_port else {
            let blocker = status.blocked_reason.unwrap_or(ControlBlocker::NoControlPort);
            return Err(ControlError::NotCommandable(blocker.code().into()));
        };
        self.confirm_socket(status.app_pid, port).await?;
        match control::page_target(port) {
            Some(target) => Ok(target),
            None => {
                self.open_window()?;
                control::wait_for_page_target(port)
                    .await
                    .ok_or(ControlError::NoPageTarget)
            }
        }
    }

    /// Ask the app for a window. Grok Bot happily runs with zero windows, and
    /// with no window it exposes no page target to type into. Idempotent, and
    /// unlike `enable_control` it never interrupts a running run.
    pub fn open_window(&self) -> Result<(), ControlError> {
        if !self.control().app_running {
            return Err(ControlError::NotCommandable(ControlBlocker::NotRunning.code().into()));
        }
        run("open", &["-a", "Grok Bot"])?;
        Ok(())
    }

    /// Confirm that the debugger socket on `port` is the Grok Bot app's before
    /// anything is sent to it: every listener on the port is the app's pid,
    /// that pid runs the Grok Bot executable (`trust.rs`), and when Uriel
    /// launched this very process, the port is the one Uriel chose. Cached per
    /// `(pid, port)`; a process cannot change its debugger port.
    async fn confirm_socket(&self, app_pid: Option<u32>, port: u16) -> Result<(), ControlError> {
        let Some(pid) = app_pid else {
            return Err(ControlError::NotCommandable(ControlBlocker::NotRunning.code().into()));
        };
        if let Some((launched_pid, launched_port)) = *lock(&self.launched)
            && launched_pid == pid
            && launched_port != port
        {
            return Err(ControlError::Untrusted(format!(
                "Grok Bot advertises port {port}, not the port Uriel launched it with"
            )));
        }
        if *lock(&self.trusted) == Some((pid, port)) {
            return Ok(());
        }
        trust::verify_listener(pid, port).await?;
        *lock(&self.trusted) = Some((pid, port));
        Ok(())
    }

    /// Quit the app and wait until it is gone. Failure to ask is ignored:
    /// "not running" is the state wanted anyway.
    async fn quit_app(&self) {
        let _ = run("osascript", &["-e", "quit app \"Grok Bot\""]);
        let deadline = tokio::time::Instant::now() + QUIT_WAIT;
        while self.control().app_running && tokio::time::Instant::now() < deadline {
            tokio::time::sleep(SEND_POLL).await;
        }
    }

    /// Relaunch Grok Bot so Electron opens a debugger socket.
    ///
    /// Only needed when the app was launched plainly, since the flag cannot be
    /// added to a running process. Bots are cloud-side, so the ~5s interruption
    /// costs nothing but the window.
    ///
    /// The socket is a random free loopback port, and it is confirmed as the
    /// relaunched app's before this returns. It has no authentication: while
    /// it is open, any local process can attach to Grok Bot (see `trust.rs`).
    pub async fn enable_control(&self) -> Result<(), ControlError> {
        let status = self.control();
        if status.controllable
            && let Some(port) = status.control_port
            && self.confirm_socket(status.app_pid, port).await.is_ok()
        {
            return Ok(());
        }

        if self.control().app_running {
            self.quit_app().await;
        }

        let port = trust::pick_control_port()?;
        run(
            "open",
            &["-na", "Grok Bot", "--args", &format!("--remote-debugging-port={port}")],
        )?;
        tracing::info!(port, "grokbot: relaunched with a debugger socket");

        if control::wait_for_page_target(port).await.is_none() {
            return Err(ControlError::NoPageTarget);
        }
        let status = self.control();
        if status.control_port != Some(port) {
            return Err(ControlError::Untrusted(
                "Grok Bot came back on a different debugger port than requested".into(),
            ));
        }
        *lock(&self.launched) = status.app_pid.map(|pid| (pid, port));
        self.confirm_socket(status.app_pid, port).await
    }

    /// Close the debugger socket: when the app is running with one, quit it
    /// and reopen it plainly. Returns whether the app was relaunched. Used
    /// when the integration is switched off; acts only on a socket confirmed
    /// as Grok Bot's, so it never quits anything else.
    pub async fn shutdown_control(&self) -> Result<bool, ControlError> {
        let status = self.control();
        let closing = match status.control_port {
            Some(port) => self.confirm_socket(status.app_pid, port).await.is_ok(),
            None => false,
        };
        *lock(&self.launched) = None;
        *lock(&self.trusted) = None;
        if !closing {
            return Ok(false);
        }
        self.quit_app().await;
        if self.control().app_running {
            return Err(ControlError::Protocol("Grok Bot did not quit".into()));
        }
        run("open", &["-a", "Grok Bot"])?;
        Ok(true)
    }

    /// Send `text` to a bot by driving the app's own composer.
    ///
    /// Never trusts the keystroke: the send is confirmed by watching this bot's
    /// transcript replica for a new user turn, so `landed` is evidence-backed.
    pub async fn send_message(&self, agent_id: &str, text: &str) -> Result<SendOutcome, ControlError> {
        self.send(agent_id, text, None).await
    }

    /// Send `text` as a reply to one of the thread's entries.
    ///
    /// Goes through the app's own Reply (the message's menu, then the composer's
    /// reply bar), so Grok Bot links the new turn to its target exactly as when a
    /// person replies. When the target cannot be reached in the app's window, the
    /// text carries a short quote of it instead, and the outcome says so.
    pub async fn send_reply(&self, agent_id: &str, text: &str, reply_to: &str) -> Result<SendOutcome, ControlError> {
        self.send(agent_id, text, Some(reply_to)).await
    }

    async fn send(&self, agent_id: &str, text: &str, reply_to: Option<&str>) -> Result<SendOutcome, ControlError> {
        if text.trim().is_empty() {
            return Ok(SendOutcome {
                agent_id: agent_id.to_string(),
                landed: false,
                seq: None,
                opened_agent: false,
                waited_ms: 0,
                reply_mode: None,
            });
        }

        let target_entry = match reply_to {
            Some(entry_id) => {
                let entry = self.entry(agent_id, entry_id)?;
                if !entry.replyable() {
                    return Err(ControlError::NotActionable(entry_id.to_string()));
                }
                Some(entry)
            }
            None => None,
        };
        let target = self.command_target().await?;

        // Record where we are before typing, so an older identical message cannot
        // be mistaken for this one.
        let before = self
            .transcript(agent_id)?
            .entries
            .iter()
            .map(|e| e.seq)
            .max()
            .unwrap_or(0);

        let mut client = CdpClient::attach(&target).await?;
        let opened_agent = client.open_agent(agent_id).await?;

        let mut body = text.to_string();
        let mut reply_mode = None;
        if let Some(entry) = &target_entry {
            if client.start_reply(&locator(entry)).await? {
                reply_mode = Some(ReplyMode::Native);
            } else {
                body = quoted_reply(entry, text);
                reply_mode = Some(ReplyMode::Quoted);
            }
        }

        client.focus_composer().await?;
        client.insert_text(&body).await?;
        client.press_enter().await?;

        let started = tokio::time::Instant::now();
        loop {
            if let Ok(transcript) = self.transcript(agent_id) {
                let confirmed = transcript
                    .entries
                    .iter()
                    .filter(|entry| entry.role == "user" && entry.seq > before)
                    .max_by_key(|entry| entry.seq);
                if let Some(entry) = confirmed {
                    let linked = target_entry.as_ref().and_then(|target| target.id.as_deref());
                    let reply_mode = match reply_mode {
                        Some(ReplyMode::Native) if entry.reply_to.as_deref() != linked => Some(ReplyMode::Unlinked),
                        other => other,
                    };
                    return Ok(SendOutcome {
                        agent_id: agent_id.to_string(),
                        landed: true,
                        seq: Some(entry.seq),
                        opened_agent,
                        waited_ms: started.elapsed().as_millis() as i64,
                        reply_mode,
                    });
                }
            }
            if started.elapsed() >= SEND_CONFIRM_TIMEOUT {
                return Ok(SendOutcome {
                    agent_id: agent_id.to_string(),
                    landed: false,
                    seq: None,
                    opened_agent,
                    waited_ms: started.elapsed().as_millis() as i64,
                    reply_mode,
                });
            }
            tokio::time::sleep(SEND_POLL).await;
        }
    }

    /// Toggle the user's reaction on an entry through the app's own message menu,
    /// then wait for the replica to show it. Grok Bot keeps one reaction per
    /// person, so a different emoji replaces the old one and the same emoji takes
    /// it back.
    pub async fn react(&self, agent_id: &str, entry_id: &str, emoji: &str) -> Result<ReactOutcome, ControlError> {
        let Some(&(emoji, search)) = REACTIONS.iter().find(|(offered, _)| *offered == emoji) else {
            return Err(ControlError::InvalidInput(format!("unsupported reaction {emoji}")));
        };
        let entry = self.entry(agent_id, entry_id)?;
        if !entry.reactable() {
            return Err(ControlError::NotActionable(entry_id.to_string()));
        }
        let was_mine = has_my_reaction(&entry, emoji);

        let target = self.command_target().await?;
        let mut client = CdpClient::attach(&target).await?;
        client.open_agent(agent_id).await?;
        client.react(&locator(&entry), emoji, search).await?;

        let started = tokio::time::Instant::now();
        loop {
            if let Ok(current) = self.entry(agent_id, entry_id) {
                let now_mine = has_my_reaction(&current, emoji);
                if now_mine != was_mine {
                    return Ok(ReactOutcome {
                        agent_id: agent_id.to_string(),
                        entry_id: entry_id.to_string(),
                        emoji: emoji.to_string(),
                        now_mine,
                        landed: true,
                        waited_ms: started.elapsed().as_millis() as i64,
                    });
                }
            }
            if started.elapsed() >= SEND_CONFIRM_TIMEOUT {
                return Ok(ReactOutcome {
                    agent_id: agent_id.to_string(),
                    entry_id: entry_id.to_string(),
                    emoji: emoji.to_string(),
                    now_mine: !was_mine,
                    landed: false,
                    waited_ms: started.elapsed().as_millis() as i64,
                });
            }
            tokio::time::sleep(SEND_POLL).await;
        }
    }

    /// A file one of the thread's entries carries, fetched through the app.
    ///
    /// The caller names the entry and the file's position on it, never a path, so
    /// only files Grok Bot itself lists for this conversation can be read; the
    /// path the replica gives is still checked to sit in this bot's box. Grok Bot
    /// keeps no local copy, so the bytes come from the app's own read path:
    /// images, video and audio through its `sand-media:` scheme, documents through
    /// its preview read. Other kinds have no bridge and are refused.
    pub async fn file(&self, agent_id: &str, entry_id: &str, index: u32) -> Result<FileDownload, ControlError> {
        let entry = self.entry(agent_id, entry_id)?;
        let attachment = entry
            .attachments
            .iter()
            .find(|attachment| attachment.index == index)
            .cloned()
            .ok_or(ControlError::FileRefused)?;
        let path = files::validate_source(&attachment.source, agent_id).map_err(|_| ControlError::FileRefused)?;
        let read = attachment.kind.read_path();
        if read == ReadPath::None {
            return Err(ControlError::FileUnavailable(format!(
                "Grok Bot only previews {} files in the app",
                attachment.kind.as_str()
            )));
        }
        let view_slot = self
            .viewer()
            .ok_or_else(|| ControlError::FileUnavailable("no signed-in Grok Bot account".into()))?;

        let target = self.command_target().await?;
        let mut client = CdpClient::attach(&target).await?;
        let bytes = match read {
            ReadPath::Media => {
                let src = client
                    .resolve_media(&attachment.source, &view_slot)
                    .await?
                    .filter(|src| src.starts_with("sand-media:"))
                    .ok_or_else(|| ControlError::FileUnavailable("the app could not resolve it".into()))?;
                client.load_resource(&src, files::MEDIA_READ_CAP).await?.1
            }
            ReadPath::Bytes => {
                client
                    .read_bytes(&attachment.source, agent_id, &view_slot, files::BYTES_READ_CAP)
                    .await?
            }
            ReadPath::None => unreachable!("refused above"),
        };
        Ok(FileDownload {
            name: files::base_name(&attachment.name),
            content_type: files::content_type(&path).to_string(),
            bytes,
        })
    }

    /// Create a bot by driving the app's own "New Bot" dialog, then read the new
    /// row back out of the replica so the caller gets Grok Bot's own id.
    ///
    /// We drive the dialog rather than writing the replica because creation is the
    /// one write the app keeps off its IPC surface; going through the UI means the
    /// app still owns the record and its validation.
    pub async fn create_agent(&self, name: &str, section_id: Option<&str>) -> Result<Agent, ControlError> {
        let name = name.trim();
        if name.is_empty() {
            return Err(ControlError::CreateFailed("a bot needs a name".into()));
        }

        let target = self.command_target().await?;
        let mut client = CdpClient::attach(&target).await?;
        let agent_id = client.create_agent(name).await?;

        // Grok Bot writes the new bot to its own replica; wait for it to land so we
        // return a fully-populated row rather than a bare id.
        let created = self.await_agent(&agent_id).await?;

        // Moving to a non-default section is best-effort: creation always lands in
        // the catch-all, so anything else needs a second trip through the menu.
        let wanted = section_id.map(str::trim).filter(|s| !s.is_empty());
        if let Some(section) = wanted
            && section != created.section_id
            && let Some(name) = self.section_name(section)
        {
            let _ = client.move_agent_to_section(&agent_id, &name).await;
            if let Ok(refreshed) = self.await_agent(&agent_id).await {
                return Ok(refreshed);
            }
        }
        Ok(created)
    }

    /// Clear a bot's unread badge by bringing its thread to the front.
    ///
    /// Read state belongs to Grok Bot: opening the thread is what marks it read, so
    /// we click the row and wait for the replica to agree. Returns whether the app
    /// ended up with nothing unread.
    pub async fn mark_read(&self, agent_id: &str) -> Result<bool, ControlError> {
        if self.roster()?.agent(agent_id).is_none() {
            return Err(ControlError::AgentNotInSidebar(agent_id.to_string()));
        }

        let target = self.command_target().await?;
        let mut client = CdpClient::attach(&target).await?;
        client.select_agent(agent_id).await?;

        let started = tokio::time::Instant::now();
        loop {
            if let Ok(roster) = self.roster() {
                let nothing_unread = roster
                    .agent(agent_id)
                    .is_none_or(|agent| agent.unread_count == 0 && !agent.has_unread);
                if nothing_unread {
                    return Ok(true);
                }
            }
            if started.elapsed() >= SEND_CONFIRM_TIMEOUT {
                return Ok(false);
            }
            tokio::time::sleep(SEND_POLL).await;
        }
    }

    /// Resolve a section id to the display name the context menu shows.
    fn section_name(&self, section_id: &str) -> Option<String> {
        let roster = self.roster().ok()?;
        roster
            .sections
            .iter()
            .find(|section| section.id == section_id)
            .map(|section| section.name.clone())
    }

    /// Poll the replica until `agent_id` appears, or give up.
    async fn await_agent(&self, agent_id: &str) -> Result<Agent, ControlError> {
        let started = tokio::time::Instant::now();
        loop {
            if let Ok(roster) = self.roster()
                && let Some(agent) = roster.agent(agent_id)
            {
                return Ok(agent.clone());
            }
            if started.elapsed() >= SEND_CONFIRM_TIMEOUT {
                return Err(ControlError::CreateFailed(format!(
                    "bot {agent_id} was created but never reached the replica"
                )));
            }
            tokio::time::sleep(SEND_POLL).await;
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn run(program: &str, args: &[&str]) -> Result<(), ControlError> {
    let output = std::process::Command::new(program).args(args).output()?;
    if output.status.success() {
        return Ok(());
    }
    Err(ControlError::Protocol(format!(
        "{program} exited {}: {}",
        output.status,
        String::from_utf8_lossy(&output.stderr).trim()
    )))
}

fn normalize_entry(entry: &Value, viewer: Option<&str>) -> TranscriptMessage {
    let kind = text(entry.get("kind")).unwrap_or_else(|| "message".to_string());
    // Grok Bot reads these per kind; reading them only where it does keeps a
    // future field of the same name on another kind from being misread.
    let chat = matches!(kind.as_str(), "message" | "send-message");
    let reply_to = text(entry.get("replyTo"))
        .or_else(|| entry.get("message").and_then(|message| text(message.get("reply_to"))))
        .filter(|_| chat || kind == "user-attachment");
    // An empty body is legitimate: a streaming entry before the first token.
    let body = BODY_KEYS
        .iter()
        .find_map(|key| flatten_text(entry.get(*key)))
        .unwrap_or_default();
    TranscriptMessage {
        seq: int(entry.get("seq")).unwrap_or(0),
        role: role_of(entry, &kind).to_string(),
        text: body,
        at_ms: TIME_KEYS.iter().find_map(|key| int(entry.get(*key))),
        streaming: entry.get("isStreaming").and_then(Value::as_bool).unwrap_or(false),
        id: text(entry.get("id")),
        request_id: text(entry.get("requestId")).filter(|_| chat),
        client_nonce: text(entry.get("clientNonce")),
        reply_to,
        reply_quote: text(entry.get("replyQuote")).filter(|_| kind == "message" || kind == "user-attachment"),
        reactions: reactions_of(entry, viewer),
        attachments: files::attachments_of(entry),
        kind,
    }
}

/// Grok Bot's reaction grouping (`hTn` + `_X` in its renderer): one reaction per
/// reactor with the latest winning, then one chip per emoji in first-seen order.
/// The user is `me`, or their own auth id when a teammate's view wrote it.
fn reactions_of(entry: &Value, viewer: Option<&str>) -> Vec<Reaction> {
    let is_mine = |by: &str| by == "me" || viewer.is_some_and(|viewer| viewer == by);
    let mut latest: Vec<(String, String, String)> = Vec::new();
    for item in entry.get("reactions").and_then(Value::as_array).into_iter().flatten() {
        let (Some(emoji), Some(by)) = (text(item.get("emoji")), text(item.get("by"))) else {
            continue;
        };
        let reactor = if is_mine(&by) {
            "\0viewer".to_string()
        } else {
            by.clone()
        };
        latest.retain(|(key, _, _)| key != &reactor);
        latest.push((reactor, by, emoji));
    }

    let mut groups: Vec<Reaction> = Vec::new();
    for (_, by, emoji) in latest {
        let mine = is_mine(&by);
        match groups.iter_mut().find(|group| group.emoji == emoji) {
            Some(group) => {
                group.count += 1;
                group.mine |= mine;
                if !group.reactor_ids.contains(&by) {
                    group.reactor_ids.push(by);
                }
            }
            None => groups.push(Reaction {
                emoji,
                count: 1,
                mine,
                reactor_ids: vec![by],
            }),
        }
    }
    groups
}

fn has_my_reaction(entry: &TranscriptMessage, emoji: &str) -> bool {
    entry
        .reactions
        .iter()
        .any(|reaction| reaction.emoji == emoji && reaction.mine)
}

fn locator(entry: &TranscriptMessage) -> MessageLocator {
    MessageLocator {
        row_keys: entry.row_keys(),
        id: entry.id.clone().unwrap_or_default(),
        seq: entry.seq,
    }
}

/// The fallback reply: a short, one-line quote of the target ahead of the text.
/// One line on purpose — the app's composer is a rich editor, and a leading `>`
/// or a newline would be reinterpreted as it is typed in.
fn quoted_reply(target: &TranscriptMessage, text: &str) -> String {
    let source = if target.text.trim().is_empty() {
        target
            .attachments
            .first()
            .map(|file| file.name.clone())
            .unwrap_or_default()
    } else {
        target.text.clone()
    };
    let one_line = source.split_whitespace().collect::<Vec<_>>().join(" ");
    if one_line.is_empty() {
        return text.to_string();
    }
    let quote = if one_line.chars().count() > REPLY_QUOTE_CHARS {
        let mut clipped: String = one_line.chars().take(REPLY_QUOTE_CHARS - 1).collect();
        clipped.push('…');
        clipped
    } else {
        one_line
    };
    format!("[Replying to \"{quote}\"] {text}")
}

/// Grok Bot stamps chat turns with an explicit `role`; everything else is
/// labelled from its kind. Unknown kinds stay `system` so a future entry type
/// renders rather than disappearing.
fn role_of(entry: &Value, kind: &str) -> &'static str {
    match text(entry.get("role")).as_deref() {
        Some("user") => "user",
        Some("assistant") | Some("agent") => "agent",
        _ => role_for_kind(kind),
    }
}

/// Grok Bot stores rich content as a string, an array of parts, or an object.
/// Flatten all three so a future part type renders instead of vanishing.
fn flatten_text(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(raw) => Some(raw.clone()),
        Value::Array(parts) => {
            let joined: Vec<String> = parts.iter().filter_map(|part| flatten_text(Some(part))).collect();
            Some(joined.join(""))
        }
        Value::Object(map) => map
            .get("text")
            .or_else(|| map.get("content"))
            .or_else(|| map.get("value"))
            .and_then(|inner| flatten_text(Some(inner))),
        Value::Number(number) => Some(number.to_string()),
        Value::Bool(flag) => Some(flag.to_string()),
        Value::Null => None,
    }
}

fn text(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(raw) if !raw.is_empty() => Some(raw.clone()),
        Value::String(_) => None,
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

fn int(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number(number) => number.as_i64().or_else(|| number.as_f64().map(|f| f as i64)),
        Value::String(raw) => raw.parse().ok(),
        _ => None,
    }
}

fn preview(text: &str) -> String {
    let one_line = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if one_line.chars().count() <= PREVIEW_CHARS {
        return one_line;
    }
    let mut trimmed: String = one_line.chars().take(PREVIEW_CHARS - 1).collect();
    trimmed.push('…');
    trimmed
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    /// Fixture store: base32-named files, exactly as Grok Bot writes them.
    /// `name` keeps parallel tests off each other's directory.
    fn fixture(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("grokbot-service-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store_dir = root.join("sand-client-persistence");
        std::fs::create_dir_all(&store_dir).unwrap();

        let account = "sand.client.slice.account.auth0%7Cuser_test";
        let write = |key: &str, body: Value| {
            let encoded = crate::store::encode_base32(&format!("{account}.{key}"));
            std::fs::write(store_dir.join(format!("{encoded}.blob")), body.to_string()).unwrap();
        };

        write(
            keys::ROSTER,
            serde_json::json!({
                "schemaVersion": 4,
                "value": {
                    "rows": [
                        {"id":"a1","name":"SampleAgent","description":"SampleWorkspace Social",
                         "avatarShape":"blob","avatarColor":"cyan",
                         "hasUnread":true,"unreadCount":2,"lastActivityAt":10,
                         "lastEntry":{"text":"  shipped   the\nthing "}},
                        {"id":"a2","name":"Olive","description":"Example Marketing",
                         "unreadCount":0,"lastActivityAt":20}
                    ],
                    "removedIds":["a3"]
                }
            }),
        );
        // The persisted catch-all must not double-list alongside our synthesis.
        write(
            keys::SECTIONS,
            serde_json::json!({
                "schemaVersion": 3,
                "value": {"sections":[
                    {"id":"s1","name":"SampleWorkspace","agentIds":["a2"]},
                    {"id":"__agents__","name":"Unassigned","agentIds":[]}
                ]}
            }),
        );
        write(keys::SELECTION, serde_json::json!({ "value": {"agentId":"a2"} }));
        write(
            &format!("{}a2", keys::TRANSCRIPT_PREFIX),
            serde_json::json!({
                "value": {"entries":[
                    {"seq":1,"kind":"message","role":"user","content":"hello there",
                     "timestampMs":100,"requestId":"r1"},
                    {"seq":2,"kind":"send-message","content":"on it","requestId":"r1"},
                    {"seq":3,"kind":"send-message","content":"still pending","requestId":"r9"},
                    {"seq":4,"kind":"message","role":"assistant",
                     "content":[{"text":"hi "},{"text":"back"}],"timestampMs":200},
                    {"seq":5,"kind":"something_new","content":"future","ts":300},
                    {"seq":6,"kind":"voice-call","secondaryText":"call summary","timestampMs":400},
                    {"seq":7,"id":"t7s0","kind":"send-message","requestId":"r7",
                     "message":{"type":"attachment",
                        "url":"file:///home/box/agent-data/agents/a2/assets/x.md","file_name":"plan.md"},
                     "reactions":[{"emoji":"👍","by":"a2"},{"emoji":"🎉","by":"me"},{"emoji":"👍","by":"me"},
                                  {"emoji":"🔥","by":"auth0|user_mate"}]},
                    {"seq":8,"id":"t8u","kind":"message","role":"user","content":"ship it",
                     "replyTo":"t7s0","replyQuote":"plan","clientNonce":"n8","requestId":"r8",
                     "reactions":[{"emoji":"✅","by":"a2"}]},
                    {"seq":9,"id":"t9s1","kind":"send-message",
                     "message":{"type":"text","content":"on it","reply_to":"t8u"},
                     "reactions":[{"emoji":"❤️","by":"auth0|user_test"}]},
                    {"seq":10,"id":"t10s0","kind":"send-message",
                     "message":{"type":"attachment",
                        "url":"file:///home/box/agent-data/agents/a2/assets/y.zip","file_name":"site.zip"}},
                    {"seq":11,"id":"t11s0","kind":"send-message",
                     "message":{"type":"attachment",
                        "url":"file:///home/box/agent-data/agents/a9/assets/z.md","file_name":"other.md"}}
                ]}
            }),
        );
        root
    }

    fn service(name: &str) -> GrokBotService {
        GrokBotService::new(Store::at(fixture(name).join("sand-client-persistence")))
    }

    /// A local process posing as Grok Bot: it answers `/json/version` with the
    /// app's User-Agent and lists a window whose debugger URL is on its own
    /// port. The store says the app runs as this test's pid on that port.
    fn squatter(name: &str) -> (GrokBotService, u16) {
        use std::io::{Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut request = [0u8; 1024];
                let read = stream.read(&mut request).unwrap_or(0);
                let body = if String::from_utf8_lossy(&request[..read]).contains("/json/list") {
                    format!(
                        r#"[{{"type":"page","title":"Grok Bot","url":"file:///x","webSocketDebuggerUrl":"ws://127.0.0.1:{port}/devtools/page/A"}}]"#
                    )
                } else {
                    r#"{"User-Agent":"Mozilla/5.0 GrokBot/1.0 Electron"}"#.to_string()
                };
                let _ = write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{body}"
                );
            }
        });
        let root = fixture(name);
        std::os::unix::fs::symlink(format!("host-{}", std::process::id()), root.join("SingletonLock")).unwrap();
        std::fs::write(
            root.join("DevToolsActivePort"),
            format!("{port}\n/devtools/browser/x\n"),
        )
        .unwrap();
        (
            GrokBotService::new(Store::at(root.join("sand-client-persistence"))),
            port,
        )
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_squatter_answering_as_grok_bot_is_never_sent_anything() {
        let (service, port) = squatter("squatter-send");
        let status = service.control();
        assert!(
            status.controllable,
            "the probe alone is fooled: it is not a trust decision"
        );
        assert_eq!(status.control_port, Some(port));

        let error = service.command_target().await.unwrap_err();
        assert_eq!(error.code(), "GROKBOT_CONTROL_UNTRUSTED");
        let error = service.send_message("a2", "secret text").await.unwrap_err();
        assert_eq!(error.code(), "GROKBOT_CONTROL_UNTRUSTED");
        assert!(lock(&service.trusted).is_none());
    }

    /// Switching off quits the app only when its socket is confirmed as Grok
    /// Bot's; a squatter (or nothing at all) is left alone.
    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn shutting_control_down_never_quits_an_unconfirmed_process() {
        let (posing, _port) = squatter("squatter-shutdown");
        assert!(!posing.shutdown_control().await.unwrap());
        let idle = service("idle-shutdown");
        assert!(!idle.shutdown_control().await.unwrap());
    }

    #[test]
    fn the_port_uriel_launched_with_is_the_only_one_it_trusts_for_that_process() {
        let service = service("launched-port");
        *lock(&service.launched) = Some((4390, 41000));
        *lock(&service.trusted) = Some((4390, 42000));
        let runtime = tokio::runtime::Builder::new_current_thread().build().unwrap();
        let error = runtime.block_on(service.confirm_socket(Some(4390), 42000)).unwrap_err();
        assert_eq!(error.code(), "GROKBOT_CONTROL_UNTRUSTED");
        // A process Uriel did not launch is judged by its socket alone.
        *lock(&service.trusted) = Some((5000, 42000));
        runtime.block_on(service.confirm_socket(Some(5000), 42000)).unwrap();
        // No app, nothing to trust.
        let error = runtime.block_on(service.confirm_socket(None, 42000)).unwrap_err();
        assert_eq!(error.code(), "GROKBOT_NOT_COMMANDABLE");
    }

    #[test]
    fn roster_joins_sections_and_buckets_the_rest() {
        let roster = service("roster").roster().unwrap();
        assert_eq!(roster.selected_agent_id.as_deref(), Some("a2"));
        assert_eq!(roster.unread_total, 2);
        assert!(roster.agent("a1").is_some(), "unassigned bot still listed");

        let sample_agent = roster.agents.iter().find(|a| a.id == "a1").unwrap();
        assert_eq!(sample_agent.section_id, UNASSIGNED_SECTION_ID);
        assert_eq!(sample_agent.last_message_preview.as_deref(), Some("shipped the thing"));
        assert_eq!(sample_agent.avatar_color.as_deref(), Some("cyan"));

        let unassigned = roster
            .sections
            .iter()
            .filter(|s| s.id == UNASSIGNED_SECTION_ID)
            .collect::<Vec<_>>();
        assert_eq!(unassigned.len(), 1, "catch-all synthesised exactly once");
        assert_eq!(unassigned[0].agent_count, 1);
        assert_eq!(unassigned[0].unread_count, 2);

        let sample_workspace = roster.sections.iter().find(|s| s.id == "s1").unwrap();
        assert_eq!(sample_workspace.name, "SampleWorkspace");
        assert_eq!(sample_workspace.unread_count, 0);
        assert_eq!(roster.sections.iter().filter(|s| s.agent_count == 0).count(), 0);
    }

    #[test]
    fn transcript_keeps_bot_replies_and_unknown_kinds() {
        let transcript = service("transcript").transcript("a2").unwrap();
        let seqs: Vec<i64> = transcript.entries.iter().map(|e| e.seq).collect();
        assert_eq!(seqs, (1..=11).collect::<Vec<_>>(), "no rows are dropped");

        assert_eq!(transcript.entries[0].role, "user");
        assert_eq!(transcript.entries[0].text, "hello there");
        assert_eq!(
            transcript.entries[1].role, "agent",
            "send-message is the bot's reply, not the user's echo"
        );
        assert_eq!(transcript.entries[1].text, "on it");
        assert_eq!(transcript.entries[2].role, "agent", "bot-initiated send is agent too");
        assert_eq!(transcript.entries[3].role, "agent");
        assert_eq!(transcript.entries[3].text, "hi back");
        assert_eq!(transcript.entries[4].role, "system", "unknown kinds survive");
        assert_eq!(
            transcript.entries[5].text, "call summary",
            "call rows carry secondaryText"
        );
        assert_eq!(transcript.entries[0].at_ms, Some(100), "timestampMs is read");
        assert!(!transcript.truncated);
    }

    #[test]
    fn reactions_group_like_grok_bot() {
        let transcript = service("reactions").transcript("a2").unwrap();
        let file = &transcript.entries[6];
        // One reaction per person, the latest winning: "me" moved from 🎉 to 👍.
        assert_eq!(file.reactions.len(), 2);
        assert_eq!(file.reactions[0].emoji, "👍");
        assert_eq!(file.reactions[0].count, 2);
        assert!(file.reactions[0].mine);
        assert_eq!(file.reactions[0].reactor_ids, vec!["a2", "me"]);
        assert_eq!(file.reactions[1].emoji, "🔥");
        assert!(!file.reactions[1].mine, "a teammate's reaction is not mine");

        // The owner's own auth id (decoded from the account slot) is mine too.
        let answer = &transcript.entries[8];
        assert!(answer.reactions[0].mine);
        assert!(has_my_reaction(answer, "❤️"));
        assert!(
            !has_my_reaction(&transcript.entries[7], "✅"),
            "the bot's reaction is not mine"
        );
    }

    #[test]
    fn replies_request_ids_and_row_keys_are_read() {
        let transcript = service("replies").transcript("a2").unwrap();
        let file = &transcript.entries[6];
        assert_eq!(file.id.as_deref(), Some("t7s0"));
        assert_eq!(file.request_id.as_deref(), Some("r7"));
        assert_eq!(file.row_keys(), vec!["t7s0@7"]);
        assert!(file.reactable() && file.replyable());
        assert_eq!(file.attachments.len(), 1);
        assert_eq!(file.attachments[0].name, "plan.md");
        assert!(file.attachments[0].downloadable());

        let ask = &transcript.entries[7];
        assert_eq!(ask.reply_to.as_deref(), Some("t7s0"));
        assert_eq!(ask.reply_quote.as_deref(), Some("plan"));
        assert_eq!(ask.row_keys(), vec!["t8u@8", "nonce:n8"]);
        assert!(ask.replyable());
        assert!(!ask.reactable(), "Grok Bot offers no reactions on your own turn");

        let answer = &transcript.entries[8];
        assert_eq!(
            answer.reply_to.as_deref(),
            Some("t8u"),
            "a bot reply carries message.reply_to"
        );
        assert!(answer.request_id.is_none());

        let call = &transcript.entries[5];
        assert!(
            call.id.is_none() && !call.replyable(),
            "rows without ids take no actions"
        );
    }

    #[test]
    fn quoted_reply_is_one_short_line() {
        let transcript = service("quoted").transcript("a2").unwrap();
        assert_eq!(
            quoted_reply(&transcript.entries[7], "and the tests"),
            "[Replying to \"ship it\"] and the tests"
        );
        assert_eq!(
            quoted_reply(&transcript.entries[6], "looks good"),
            "[Replying to \"plan.md\"] looks good",
            "a file message is quoted by its name"
        );
        let mut long = transcript.entries[7].clone();
        long.text = format!("first\nsecond {}", "x".repeat(400));
        let quoted = quoted_reply(&long, "ok");
        assert!(quoted.starts_with("[Replying to \"first second "));
        assert!(!quoted.contains('\n'));
        assert!(quoted.contains("…\"] ok"));
    }

    #[tokio::test]
    async fn actions_are_validated_before_the_app_is_touched() {
        let service = service("validate");
        assert!(matches!(
            service.react("a2", "t7s0", "🦀").await,
            Err(ControlError::InvalidInput(_))
        ));
        assert!(matches!(
            service.react("a2", "t8u", "👍").await,
            Err(ControlError::NotActionable(_))
        ));
        assert!(matches!(
            service.react("a2", "nope", "👍").await,
            Err(ControlError::EntryNotFound(_))
        ));
        assert!(matches!(
            service.send_reply("a2", "hi", "nope").await,
            Err(ControlError::EntryNotFound(_))
        ));
        assert!(matches!(
            service.file("a2", "t7s0", 3).await,
            Err(ControlError::FileRefused)
        ));
        assert!(
            matches!(service.file("a2", "t11s0", 0).await, Err(ControlError::FileRefused)),
            "a path in another bot's box is refused"
        );
        assert!(
            matches!(
                service.file("a2", "t10s0", 0).await,
                Err(ControlError::FileUnavailable(_))
            ),
            "a zip has no bridge that hands bytes out"
        );
        assert!(matches!(
            service.file("a2", "t8u", 0).await,
            Err(ControlError::FileRefused)
        ));
    }

    #[test]
    fn offered_reactions_start_with_grok_bots_defaults() {
        let defaults: Vec<&str> = REACTIONS.iter().take(5).map(|(emoji, _)| *emoji).collect();
        assert_eq!(defaults, vec!["👍", "👎", "\u{2764}\u{FE0F}", "😂", "🎉"]);
        assert!(REACTIONS.iter().all(|(_, name)| !name.is_empty()));
    }

    #[test]
    fn known_bot_without_replica_is_an_empty_thread() {
        let transcript = service("empty").transcript("a1").unwrap();
        assert!(transcript.entries.is_empty());
        assert_eq!(transcript.fingerprint, "empty");
    }

    #[test]
    fn unknown_bot_errors() {
        assert!(matches!(
            service("unknown").transcript("nope"),
            Err(GrokBotError::UnknownAgent(_))
        ));
    }
}
