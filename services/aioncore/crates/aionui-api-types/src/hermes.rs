//! Hermes Agent command-center wire contract.
//!
//! Hermes Agent (Nous Research) runs on this host as one gateway per profile.
//! Uriel attaches to each gateway's session WebSocket the way Hermes Desktop
//! does, and stores nothing: profiles, threads and transcripts are Hermes's own,
//! read per request. Live turns are pushed as [`HERMES_SESSION_EVENT`]. See
//! `docs/hermes-command-center.md`.

use std::collections::BTreeMap;

use aionui_common::TimestampMs;
use serde::{Deserialize, Serialize};

/// One Hermes session event (stream delta, tool call, turn end, …) on a thread
/// Uriel is attached to. Data: [`HermesSessionEventDto`].
pub const HERMES_SESSION_EVENT: &str = "hermes.sessionEvent";
/// An approval or clarify question opened on a thread. Data: [`HermesPromptDto`].
pub const HERMES_PROMPT_OPENED_EVENT: &str = "hermes.promptOpened";
/// An open question was answered (here or in Telegram), withdrawn or timed out.
/// Data: [`HermesPromptSettledDto`].
pub const HERMES_PROMPT_SETTLED_EVENT: &str = "hermes.promptSettled";
/// A profile's thread list changed (new thread, title, activity). Data:
/// [`HermesProfileRefDto`].
pub const HERMES_THREADS_CHANGED_EVENT: &str = "hermes.threadsChanged";
/// A profile's gateway connected, dropped, started or stopped. Data:
/// [`HermesProfileRefDto`].
pub const HERMES_AGENTS_CHANGED_EVENT: &str = "hermes.agentsChanged";
/// The set of threads working, waiting on a question, or finished unseen
/// changed, on any profile. Data: the full [`HermesActivityResponse`].
pub const HERMES_ACTIVITY_CHANGED_EVENT: &str = "hermes.activityChanged";

/// What the host lets clients do with Hermes (`AION_HERMES_MODE`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HermesAccessMode {
    /// The tab is hidden and every route answers `HERMES_DISABLED`.
    Off,
    /// Agents and threads are visible; nothing can be sent, started or answered.
    ReadOnly,
    /// Full control.
    Full,
}

/// One Hermes profile, shown as one agent.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesAgentDto {
    /// Profile name: `default` for the root home, otherwise the directory name
    /// under `~/.hermes/profiles/`. The stable id in every route.
    pub profile: String,
    /// Gateway verdict from Hermes discovery: `ready`, `draining`, `starting`,
    /// `absent`, `inaccessible`, `incompatible`, `conflict`, or Uriel's own
    /// `unreachable` when no socket answered.
    pub state: String,
    /// A WebSocket can be opened now.
    pub attachable: bool,
    /// Uriel holds a live connection to this profile's gateway.
    pub connected: bool,
    /// A `hermes update` owns the install; starting is refused until it ends.
    pub update_fenced: bool,
    /// The running gateway predates the installed code (restart recommended).
    pub code_skew: bool,
    /// No gateway is running and the Start button applies.
    pub can_start: bool,
    /// Stable reason code when not attachable.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason_code: Option<String>,
    /// Hermes's own human remedy text when not attachable.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesStatusResponse {
    pub mode: HermesAccessMode,
    /// `~/.hermes` exists on this host.
    pub installed: bool,
    pub agents: Vec<HermesAgentDto>,
    pub checked_at_ms: TimestampMs,
}

/// One Hermes session, shown as one thread of an agent.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesThreadDto {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Where the thread started: `telegram`, `cron`, `cli`, `gui`, `acp`, …
    pub source: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub started_at_ms: Option<TimestampMs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_active_at_ms: Option<TimestampMs>,
    pub message_count: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    /// A turn is running right now (from Hermes's live `session.active_list`;
    /// the stored list alone always says `false`).
    pub running: bool,
    /// The running turn is waiting on an approval or clarify question.
    /// Implies `running`.
    #[serde(default)]
    pub waiting: bool,
    pub pinned: bool,
    /// The opening user message, trimmed by Hermes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
    /// The latest assistant reply, trimmed by Hermes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_reply: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesThreadsResponse {
    pub profile: String,
    pub threads: Vec<HermesThreadDto>,
    /// Opaque cursor for the next (older) page; absent on the last page.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_cursor: Option<String>,
}

/// `GET …/threads?query=&cursor=&limit=`
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesThreadsQuery {
    #[serde(default)]
    pub query: Option<String>,
    #[serde(default)]
    pub cursor: Option<String>,
    #[serde(default)]
    pub limit: Option<u32>,
}

/// One stored transcript row, as Hermes's `session.transcript` projects it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesTranscriptRowDto {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub row_id: Option<i64>,
    /// `user`, `assistant`, `tool` or `system`.
    pub role: String,
    /// `message` or `compaction` (a context-compression handoff marker).
    pub kind: String,
    /// Markdown. Every `MEDIA:` delivery tag Hermes's agent wrote is replaced
    /// in place by a reference to [`Self::media`]: `![name](media:N)` for an
    /// image, `[name](media:N)` for any other file, where `N` indexes `media`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// Files the agent delivered in this row, in order. Empty for most rows.
    /// On a notice row: the files its background agents named in their
    /// results (existing files only), which `text` does not reference.
    #[serde(default)]
    pub media: Vec<HermesMediaDto>,
    /// Tool rows: the tool name (`terminal`, `skill_view`, …).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_name: Option<String>,
    /// Tool rows: Hermes's one-line summary of the call.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_context: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_call_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_args: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub at_ms: Option<TimestampMs>,
    /// Assistant rows: the model's stored reasoning, when Hermes kept it readable.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<String>,
    /// Set on a row Hermes wrote itself: a background result, a scheduled
    /// task's prompt, a model switch, a turn that failed or stayed silent.
    /// Such a row has `role: "system"` (never `user`), and `text` is a short
    /// English label for clients that do not read this field.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notice: Option<HermesNoticeDto>,
    /// Emoji reactions on this row (Hermes's `display_metadata.reactions`):
    /// at most one per author. Omitted when there are none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub reactions: Vec<HermesReactionDto>,
}

/// One emoji reaction on a transcript row.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesReactionDto {
    pub emoji: String,
    /// `user` or `agent`.
    pub author: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub at_ms: Option<TimestampMs>,
}

/// `POST …/threads/{id}/react`: set or clear the user's reaction on one row.
/// Name the row with exactly one of `row_id` (a persisted row) or
/// `newest_role` (the newest `user` / `assistant` row, for a live message not
/// yet reloaded). `emoji: null` clears; the same emoji again retracts it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesReactRequest {
    #[serde(default)]
    pub row_id: Option<i64>,
    #[serde(default)]
    pub newest_role: Option<String>,
    #[serde(default)]
    pub emoji: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesReactResponse {
    pub row_id: i64,
    /// The row's full reaction list after the change.
    pub reactions: Vec<HermesReactionDto>,
}

/// One thread the host saw working, waiting, or finish while unseen.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesThreadActivityDto {
    pub profile: String,
    pub session_id: String,
    /// `working`, `waiting` (on an approval or clarify question) or
    /// `completed` (its turn ended and nobody has marked it seen).
    pub state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// When the thread entered this state.
    pub at_ms: TimestampMs,
}

/// `GET /api/hermes/activity`, and the [`HERMES_ACTIVITY_CHANGED_EVENT`] payload.
/// Held in host memory only: it starts empty when the host starts.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesActivityResponse {
    pub threads: Vec<HermesThreadActivityDto>,
    pub checked_at_ms: TimestampMs,
}

/// What a machine-written transcript row is, for a client to label and fold.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesNoticeDto {
    /// Hermes's `display_kind` (`internal_notification`,
    /// `async_delegation_complete`, `process_complete`, `model_switch`,
    /// `auto_continue`, `personality_switch`, `failed_turn`), or Uriel's own
    /// `scheduled_task` (a cron run's prompt) and `silent` (the agent ended
    /// the turn with Hermes's no-reply marker).
    pub kind: String,
    /// `delegation`, `process`, `schedule`, `notification`, `status`, `error`
    /// or `silent`: picks the icon and the wording.
    pub category: String,
    /// Hermes's own one-line title, when it gave one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Delegation: how many background agents reported.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub count: Option<u32>,
    /// The body to show when the row is opened: Markdown, except for
    /// `process` (a command and its output, shown as a log).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// A file the agent delivered with a `MEDIA:` tag (the convention Hermes's
/// Telegram adapter turns into uploads and Hermes Desktop into artifacts).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesMediaDto {
    /// The path as the agent wrote it (absolute on the host, or `~/…`).
    pub path: String,
    /// File name for display.
    pub name: String,
    /// `image`, `video`, `audio`, `pdf` or `file`.
    pub kind: String,
    /// Relative URL that serves the bytes (`GET`, signed-in cookie auth, Range
    /// supported). Absent when the path can never be served (relative path).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
}

/// `POST /api/hermes/agents/{profile}/attachments` (multipart field `file`):
/// a file staged on the host for the next message.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesAttachmentDto {
    /// Pass in [`HermesSendMessageRequest::attachment_ids`]. Valid for one hour.
    pub id: String,
    pub name: String,
    pub mime: String,
    pub size: u64,
    /// `image` (seen by the model directly) or `file` (the agent is told where
    /// it is and reads it with its file tools).
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesTranscriptResponse {
    pub profile: String,
    pub session_id: String,
    /// Oldest first.
    pub rows: Vec<HermesTranscriptRowDto>,
    /// Cursor for the next older page; absent when the start is reached.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_cursor: Option<String>,
}

/// `GET …/transcript?cursor=&limit=`
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesTranscriptQuery {
    #[serde(default)]
    pub cursor: Option<String>,
    #[serde(default)]
    pub limit: Option<u32>,
}

/// An approval or clarify question the agent is waiting on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesPromptDto {
    pub profile: String,
    pub session_id: String,
    /// Answer with this id.
    pub prompt_id: String,
    /// `approval` or `clarify`.
    pub kind: String,
    /// Approval: the command (redacted by Hermes).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// Approval: the choices Uriel offers (`once`, `session`, `deny`). Uriel
    /// never offers `always`; permanent allow-lists stay in Hermes itself.
    pub choices: Vec<String>,
    /// Clarify: one or more questions.
    pub questions: Vec<HermesClarifyQuestionDto>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timeout_s: Option<f64>,
    pub opened_at_ms: TimestampMs,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesClarifyQuestionDto {
    pub qid: String,
    pub question: String,
    pub choices: Vec<String>,
    pub multi_select: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesPromptSettledDto {
    pub profile: String,
    pub session_id: String,
    pub prompt_id: String,
    /// `answered`, `withdrawn`.
    pub outcome: String,
}

/// One live Hermes event, forwarded as-is under a Uriel sequence number.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesSessionEventDto {
    pub profile: String,
    pub session_id: String,
    /// Monotonic per thread within this host process; use it with
    /// `GET …/events?after=` to fill gaps.
    pub seq: u64,
    /// Hermes event type: `message.start`, `message.delta`, `message.complete`,
    /// `tool.start`, `tool.complete`, `reasoning.delta`, `status.update`, …
    #[serde(rename = "type")]
    pub event_type: String,
    /// Hermes's payload, unchanged, except that `message.complete` gains
    /// `urielText` and `urielMedia`: its final text and files rendered exactly
    /// like [`HermesTranscriptRowDto::text`] / [`HermesTranscriptRowDto::media`];
    /// and `urielSilent: true` (with an empty `urielText`) when the reply is
    /// only Hermes's no-reply marker, which no client should print.
    pub payload: serde_json::Value,
    pub at_ms: TimestampMs,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesEventsResponse {
    pub profile: String,
    pub session_id: String,
    pub events: Vec<HermesSessionEventDto>,
    /// The newest `seq` the host holds for this thread.
    pub last_seq: u64,
    /// Events older than `after` were dropped from the buffer: reload the
    /// transcript instead of trusting the gap.
    pub truncated: bool,
}

/// `GET …/events?after=`
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesEventsQuery {
    #[serde(default)]
    pub after: Option<u64>,
}

/// `POST …/threads/{id}/open`: attach Uriel to the thread so its live turns
/// stream here, wherever they were typed (Uriel or Telegram).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesOpenThreadResponse {
    pub profile: String,
    pub session_id: String,
    /// `idle`, `running`, `waiting`, `unknown` or `terminal`.
    pub execution_state: String,
    /// Questions already open on the thread.
    pub prompts: Vec<HermesPromptDto>,
    /// The thread's newest Uriel event `seq`, to resume `…/events?after=` from.
    pub last_seq: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesCreateThreadRequest {
    #[serde(default)]
    pub title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesSendMessageRequest {
    /// Plain text, or a slash command such as `/model` or `/<skill-name> args`.
    pub text: String,
    /// Client idempotency key; a retried send with the same id is not admitted twice.
    #[serde(default)]
    pub client_id: Option<String>,
    /// Staged uploads to send with this message (at most 10). `text` may be
    /// empty when there is at least one.
    #[serde(default)]
    pub attachment_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesSendResultDto {
    /// `prompt` (admitted as a turn) or `command` (a slash command that answered inline).
    pub kind: String,
    /// Prompt: Hermes admission id.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub admission_id: Option<String>,
    /// Prompt: `queued`, `started`, `unknown` or `terminal`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    /// Command: the text the command printed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output: Option<String>,
    /// Command: text Hermes wants placed back in the composer (`/undo`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prefill: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesRespondRequest {
    pub prompt_id: String,
    /// Approval: `once`, `session` or `deny`.
    #[serde(default)]
    pub choice: Option<String>,
    /// Clarify: answer per question id; `null` skips one. Omit everything to cancel.
    #[serde(default)]
    pub answers: Option<BTreeMap<String, Option<String>>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesActionResponse {
    pub performed: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesRenameThreadRequest {
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesArchiveThreadRequest {
    pub archived: bool,
}

/// `POST …/threads/{id}/handoff`: point the agent's Telegram home chat at this
/// thread so it continues there with full context.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesHandoffRequest {
    /// Messaging platform; `telegram` unless the profile uses another.
    #[serde(default)]
    pub platform: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesHandoffStateDto {
    /// `pending`, `running`, `completed`, `failed`, or empty when none was requested.
    pub state: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub platform: Option<String>,
    /// The destination chat's name, when Hermes reports it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub home_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesCommandDto {
    /// With the leading slash: `/model`.
    pub name: String,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesCommandsResponse {
    pub profile: String,
    pub commands: Vec<HermesCommandDto>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesStartAgentResponse {
    pub agent: HermesAgentDto,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HermesProfileRefDto {
    pub profile: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reaction_wire_shapes_are_camel_case() {
        let request: HermesReactRequest = serde_json::from_value(json!({"rowId": 7, "emoji": "👍"})).unwrap();
        assert_eq!(request.row_id, Some(7));
        assert_eq!(request.newest_role, None);
        let request: HermesReactRequest =
            serde_json::from_value(json!({"newestRole": "assistant", "emoji": null})).unwrap();
        assert_eq!(request.newest_role.as_deref(), Some("assistant"));
        assert_eq!(request.emoji, None);

        let response = HermesReactResponse {
            row_id: 7,
            reactions: vec![HermesReactionDto {
                emoji: "👍".into(),
                author: "user".into(),
                at_ms: Some(1_000),
            }],
        };
        assert_eq!(
            serde_json::to_value(response).unwrap(),
            json!({"rowId": 7, "reactions": [{"emoji": "👍", "author": "user", "atMs": 1000}]})
        );
    }

    #[test]
    fn activity_wire_shape() {
        let response = HermesActivityResponse {
            threads: vec![HermesThreadActivityDto {
                profile: "demo-agent".into(),
                session_id: "s1".into(),
                state: "completed".into(),
                title: None,
                at_ms: 5,
            }],
            checked_at_ms: 9,
        };
        assert_eq!(
            serde_json::to_value(response).unwrap(),
            json!({"threads": [{"profile": "demo-agent", "sessionId": "s1", "state": "completed", "atMs": 5}],
                   "checkedAtMs": 9})
        );
    }

    #[test]
    fn thread_waiting_defaults_off_for_old_payloads() {
        let thread: HermesThreadDto = serde_json::from_value(json!({
            "sessionId": "s1", "source": "gui", "messageCount": 0, "running": true, "pinned": false}))
        .unwrap();
        assert!(thread.running && !thread.waiting);
        assert_eq!(serde_json::to_value(&thread).unwrap()["waiting"], false);
    }
}
