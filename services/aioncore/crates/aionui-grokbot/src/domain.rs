//! Crate-owned domain types for the Grok Bot mirror.
//!
//! These are shapes lifted out of Grok Bot's replica store and joined for
//! rendering. They are never persisted: `roster` is a join of two store entries,
//! and a transcript is one store entry as-is.

use thiserror::Error;

/// Section id Grok Bot uses for bots that belong to no section.
pub const UNASSIGNED_SECTION_ID: &str = "__agents__";

#[derive(Debug, Error)]
pub enum GrokBotError {
    #[error("Grok Bot store not found at {0}")]
    StoreMissing(String),
    #[error("Grok Bot is installed but has not written `{0}` yet")]
    EntryMissing(String),
    #[error("Grok Bot has no bot called `{0}`")]
    UnknownAgent(String),
    #[error("malformed store entry {path}: {source}")]
    Malformed { path: String, source: serde_json::Error },
    #[error("store io: {0}")]
    Io(#[from] std::io::Error),
}

impl GrokBotError {
    /// Stable code, kept in the API message like the sibling crates do.
    pub const fn code(&self) -> &'static str {
        match self {
            Self::StoreMissing(_) => "GROKBOT_STORE_MISSING",
            Self::EntryMissing(_) => "GROKBOT_ENTRY_MISSING",
            Self::UnknownAgent(_) => "GROKBOT_UNKNOWN_AGENT",
            Self::Malformed { .. } => "GROKBOT_MALFORMED_STORE",
            Self::Io(_) => "GROKBOT_IO",
        }
    }
}

/// One bot, as Grok Bot's roster describes it, plus the section it sits in.
#[derive(Debug, Clone)]
pub struct Agent {
    pub id: String,
    pub name: String,
    pub description: String,
    pub section_id: String,
    pub avatar_shape: Option<String>,
    pub avatar_color: Option<String>,
    pub has_unread: bool,
    pub unread_count: u32,
    pub last_message_preview: Option<String>,
    pub last_activity_at_ms: Option<i64>,
    pub awaiting_user_response: bool,
    pub harness: Option<String>,
    pub visibility: Option<String>,
}

/// A sidebar section. Bots with no section land in [`UNASSIGNED_SECTION_ID`].
#[derive(Debug, Clone)]
pub struct Section {
    pub id: String,
    pub name: String,
    pub agent_count: u32,
    pub unread_count: u32,
}

/// The whole mirrored sidebar: sections first, then bots, as the app draws it.
#[derive(Debug, Clone)]
pub struct RosterSnapshot {
    pub sections: Vec<Section>,
    pub agents: Vec<Agent>,
    pub selected_agent_id: Option<String>,
    pub unread_total: u32,
    /// Cheap change token (source file identity). Clients re-render only on change.
    pub fingerprint: String,
    /// True when Grok Bot's own app is up, so commands can land immediately.
    pub live: bool,
}

impl RosterSnapshot {
    pub fn agent(&self, id: &str) -> Option<&Agent> {
        self.agents.iter().find(|agent| agent.id == id)
    }
}

/// A transcript entry, normalised just enough to render.
#[derive(Debug, Clone)]
pub struct TranscriptMessage {
    pub seq: i64,
    /// Grok Bot's own kind: `send-message`, `agent_message`, `user-attachment`, ...
    pub kind: String,
    /// `user` | `agent` | `system`, derived from `kind`.
    pub role: String,
    pub text: String,
    pub at_ms: Option<i64>,
    pub streaming: bool,
    /// Grok Bot's entry id (`t9s3`), which replies and reactions point at.
    pub id: Option<String>,
    /// The run the entry belongs to; Grok Bot's "Copy request ID".
    pub request_id: Option<String>,
    /// Grok Bot keys a user turn's row by this nonce rather than by id.
    pub client_nonce: Option<String>,
    /// The entry this one answers, when it was sent as a reply.
    pub reply_to: Option<String>,
    /// The part of the target that was quoted, when the reply quoted a part.
    pub reply_quote: Option<String>,
    pub reactions: Vec<Reaction>,
    pub attachments: Vec<Attachment>,
}

impl TranscriptMessage {
    /// Grok Bot offers Reply on chat turns and uploads (its `bY` check).
    pub fn replyable(&self) -> bool {
        self.id.is_some() && matches!(self.kind.as_str(), "message" | "send-message" | "user-attachment")
    }

    /// Grok Bot offers reactions on everything that is not the user's own turn.
    pub fn reactable(&self) -> bool {
        self.replyable() && self.role != "user"
    }

    /// Row keys the app's virtualised transcript uses for this entry
    /// (`<id>@<seq>`, and `nonce:<clientNonce>` for the user's own turns).
    pub fn row_keys(&self) -> Vec<String> {
        let mut keys = Vec::new();
        if let Some(id) = &self.id {
            keys.push(format!("{id}@{}", self.seq));
        }
        if let Some(nonce) = &self.client_nonce {
            keys.push(format!("nonce:{nonce}"));
        }
        keys
    }
}

/// One emoji on an entry, grouped the way Grok Bot groups them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reaction {
    pub emoji: String,
    pub count: u32,
    /// The signed-in user is among the reactors.
    pub mine: bool,
    /// Who reacted: a bot id, `me`, or a teammate's auth id.
    pub reactor_ids: Vec<String>,
}

pub use crate::files::Attachment;

/// One bot's conversation, straight off the replica.
#[derive(Debug, Clone)]
pub struct Transcript {
    pub agent_id: String,
    pub entries: Vec<TranscriptMessage>,
    /// Grok Bot caps a replica at ~200 entries, so long threads start mid-way.
    pub truncated: bool,
    pub fingerprint: String,
}

/// Result of commanding a bot.
///
/// `landed` is the only field a caller should gate on: a keystroke into a window
/// we cannot see is unfalsifiable, so a send is confirmed against the transcript
/// before it counts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SendOutcome {
    pub agent_id: String,
    pub landed: bool,
    /// Transcript seq of the confirmed user message, when it landed.
    pub seq: Option<i64>,
    /// The command had to switch Grok Bot's view to reach this bot.
    pub opened_agent: bool,
    /// How long confirmation took. Useful when the app is busy.
    pub waited_ms: i64,
    /// How a reply was delivered, when the send was one.
    pub reply_mode: Option<ReplyMode>,
}

/// How a reply reached Grok Bot.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReplyMode {
    /// Through the app's own Reply, and the replica links the new turn to its target.
    Native,
    /// The app's Reply was armed but the replica does not link the turn (yet).
    Unlinked,
    /// The target could not be reached in the app, so the text carries a quote.
    Quoted,
}

impl ReplyMode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Native => "native",
            Self::Unlinked => "unlinked",
            Self::Quoted => "quoted",
        }
    }
}

/// Result of toggling a reaction through the app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReactOutcome {
    pub agent_id: String,
    pub entry_id: String,
    pub emoji: String,
    /// What the user's reaction should be after the toggle.
    pub now_mine: bool,
    /// The replica shows the toggle.
    pub landed: bool,
    pub waited_ms: i64,
}

/// A file's bytes, fetched through the app.
#[derive(Debug, Clone)]
pub struct FileDownload {
    pub name: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

/// Derive the render role from Grok Bot's entry kind. Unknown kinds stay `system`
/// so a future entry type renders instead of disappearing.
pub fn role_for_kind(kind: &str) -> &'static str {
    match kind {
        // `send-message` is the *bot's* reply turn (the client-side outbound
        // journal lives under a separate `send-journal` key). Verified against
        // the live store: none of 879 `send-message` rows repeat the user's text.
        "send-message" | "agent_message" | "assistant_message" | "agent-text" => "agent",
        // An attachment always rides along with a user turn.
        "user-attachment" | "user_message" => "user",
        _ => "system",
    }
}
