//! Grok Bot mirror wire contract.
//!
//! Grok Bot is a third-party app the user runs next to Uriel; its bots and runs
//! live in Grok Bot's own cloud. Uriel stores nothing for it — these payloads are
//! projections of Grok Bot's on-disk replica, re-read per request. See
//! `docs/grokbot-mirror.md`.

use aionui_common::TimestampMs;
use serde::{Deserialize, Serialize};

/// Broadcast when the mirrored roster (or a section) changes on disk.
/// Payload: [`GrokBotRosterChangedEvent`].
pub const GROKBOT_ROSTER_CHANGED_EVENT: &str = "grokbot.roster_changed";
/// Broadcast when the mirrored transcript of a bot grows.
/// Payload: [`GrokBotTranscriptChangedEvent`].
pub const GROKBOT_TRANSCRIPT_CHANGED_EVENT: &str = "grokbot.transcript_changed";
/// Broadcast when Grok Bot starts/stops or its debugger socket appears.
/// Payload: [`GrokBotControlChangedEvent`].
pub const GROKBOT_CONTROL_CHANGED_EVENT: &str = "grokbot.control_changed";

/// [`GROKBOT_ROSTER_CHANGED_EVENT`]: the roster as `GET /api/grokbot/roster`
/// returns it at the moment the replica changed, so a client applies it without
/// a refetch. Sent when the roster, section or selection entry is rewritten.
/// `roster.live` is as of that moment; control changes have their own event.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotRosterChangedEvent {
    pub roster: GrokBotRosterResponse,
}

/// [`GROKBOT_TRANSCRIPT_CHANGED_EVENT`]: one bot's replica was rewritten.
/// Entries are not carried (a replica holds up to ~200); `fingerprint` is the
/// value `GET /api/grokbot/agents/{id}/transcript` now returns, so a client that
/// already holds it skips the refetch.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotTranscriptChangedEvent {
    pub agent_id: String,
    pub fingerprint: String,
}

/// [`GROKBOT_CONTROL_CHANGED_EVENT`]: whether the app can be commanded changed
/// (started, quit, debugger socket, window). The same value `GET /status` carries.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotControlChangedEvent {
    pub control: GrokBotControlDto,
}

/// Whether the real app can currently be commanded, and why not when it can't.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotControlDto {
    /// Grok Bot's app process is up.
    pub app_running: bool,
    /// A debugger socket answered *as Grok Bot* and a window exists, so a send
    /// will land now.
    pub controllable: bool,
    /// The debugger port, when one is live.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub control_port: Option<u16>,
    /// The app has a window to type into. Grok Bot runs happily with none, and
    /// with no window it exposes no page target, so this is separately actionable.
    pub window_present: bool,
    /// Stable code when control is unavailable (`GROKBOT_NOT_RUNNING`, …).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub blocked_reason: Option<String>,
    /// The one-click fix a client should offer:
    /// `launch` | `relaunch_with_control` | `open_window`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remedy: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotStatusResponse {
    /// Grok Bot has written its replica store on this machine.
    pub store_present: bool,
    /// Where the mirror reads from, surfaced so a wrong box is obvious.
    pub store_dir: String,
    /// Signed-in slice, e.g. `auth0%7Cuser_01JK…`. Drift here means a different bot set.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub account_slot: Option<String>,
    pub control: GrokBotControlDto,
    pub checked_at_ms: TimestampMs,
    /// This host broadcasts the `grokbot.*` events on its WebSocket, so a client
    /// with the socket up can stop polling. Absent (false) on older hosts.
    #[serde(default)]
    pub push_events: bool,
}

/// A sidebar section in Grok Bot's own order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotSectionDto {
    pub id: String,
    pub name: String,
    pub agent_count: u32,
    pub unread_count: u32,
}

/// One bot, laid out the way Grok Bot's sidebar lists it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotAgentDto {
    pub id: String,
    pub name: String,
    pub description: String,
    /// Section this bot sits in, or `__agents__` for Grok Bot's catch-all.
    pub section_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub avatar_shape: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub avatar_color: Option<String>,
    pub has_unread: bool,
    pub unread_count: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_message_preview: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_activity_at_ms: Option<TimestampMs>,
    pub awaiting_user_response: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub harness: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub visibility: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotRosterResponse {
    pub sections: Vec<GrokBotSectionDto>,
    pub agents: Vec<GrokBotAgentDto>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selected_agent_id: Option<String>,
    pub unread_total: u32,
    /// Opaque change token; a client re-renders only when it differs.
    pub fingerprint: String,
    /// True when a live command path exists right now.
    pub live: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotMessageDto {
    pub seq: i64,
    /// Grok Bot's own entry kind, passed through verbatim.
    pub kind: String,
    /// `user` | `agent` | `system`, derived server-side.
    pub role: String,
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub at_ms: Option<TimestampMs>,
    pub streaming: bool,
    /// Grok Bot's entry id, which replies and reactions point at.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    /// The run the entry belongs to (Grok Bot's "Copy request ID").
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub request_id: Option<String>,
    /// The entry this one answers, when it was sent as a reply.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<String>,
    /// The part of the target the reply quoted, when it quoted a part.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_quote: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub reactions: Vec<GrokBotReactionDto>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attachments: Vec<GrokBotAttachmentDto>,
    /// Grok Bot offers Reply on this entry.
    #[serde(default)]
    pub can_reply: bool,
    /// Grok Bot offers reactions on this entry (not on the user's own turns).
    #[serde(default)]
    pub can_react: bool,
}

/// One emoji on a message, grouped the way Grok Bot groups them: one reaction
/// per reactor, the latest winning.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotReactionDto {
    pub emoji: String,
    pub count: u32,
    /// The signed-in user is among the reactors.
    pub mine: bool,
    /// Bot ids, `me`, or teammates' auth ids.
    pub reactor_ids: Vec<String>,
}

/// A file a message carries. Downloaded through
/// `GET /api/grokbot/agents/{id}/messages/{entry}/files/{index}`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotAttachmentDto {
    pub index: u32,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size_bytes: Option<i64>,
    /// Grok Bot's preview kind: `image`, `video`, `pdf`, `markdown`, … or `unknown`.
    pub kind: String,
    /// Grok Bot hands this file's bytes out; `false` means download it in Grok Bot.
    pub downloadable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotTranscriptResponse {
    pub agent_id: String,
    pub entries: Vec<GrokBotMessageDto>,
    /// Grok Bot drops the oldest entries past its ~200 entry replica cap.
    pub truncated: bool,
    pub fingerprint: String,
}

/// Body of `POST /api/grokbot/agents/{id}/message`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotSendMessageRequest {
    pub text: String,
    /// Entry id to reply to, through the app's own Reply when it can be reached.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<String>,
}

/// Command result. `landed` is evidence-backed: the send is confirmed against
/// Grok Bot's transcript before it counts, because a keystroke into a window we
/// cannot see is otherwise unfalsifiable.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotSendResultDto {
    pub agent_id: String,
    pub landed: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seq: Option<i64>,
    /// The command had to switch Grok Bot's view to reach this bot.
    pub opened_agent: bool,
    pub waited_ms: i64,
    /// For a reply: `native` (the app's Reply, linked in the replica), `unlinked`
    /// (the app's Reply, not linked yet) or `quoted` (the target could not be
    /// reached, so the text carries a quote instead).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_mode: Option<String>,
}

/// Body of `POST /api/grokbot/agents/{id}/messages/{entry}/reaction`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotReactRequest {
    pub emoji: String,
}

/// Result of toggling the user's reaction through the app. Like a send, `landed`
/// is confirmed against the replica.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotReactResultDto {
    pub agent_id: String,
    pub entry_id: String,
    pub emoji: String,
    /// Whether the user's reaction is (or should now be) on the message.
    pub now_mine: bool,
    pub landed: bool,
    pub waited_ms: i64,
}

/// Result of a control action (`enable`, `open-window`), with the refreshed state
/// so a client never has to poll to learn whether it worked.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotControlActionResponse {
    /// False when the app was already in the requested state and nothing was done.
    pub performed: bool,
    pub detail: String,
    pub control: GrokBotControlDto,
}

/// Body of `POST /api/grokbot/agents`.
///
/// Creation drives Grok Bot's own "New Bot" dialog, so the app (not Uriel) owns
/// the record. Only the name is required; Grok Bot defaults the avatar.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotCreateAgentRequest {
    pub name: String,
    /// Target section id, or `__agents__`/absent for Grok Bot's catch-all.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub section_id: Option<String>,
}

/// The freshly created bot, resolved back out of the replica so the caller gets
/// the id Grok Bot minted rather than one we guessed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotCreateAgentResponse {
    pub agent: GrokBotAgentDto,
    pub detail: String,
}

/// Result of `POST /api/grokbot/agents/{id}/read`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrokBotReadResponse {
    pub agent_id: String,
    /// False when the bot was already read and nothing had to be done.
    pub performed: bool,
    pub detail: String,
}
