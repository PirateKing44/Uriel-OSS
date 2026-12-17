//! Business logic for the Hermes command center.
//!
//! Every operation is a fixed, allowlisted Hermes call; no client input is ever
//! forwarded as a method name or as raw parameters. Launch options that weaken
//! Hermes's safety (`yolo`, `ignore_rules`, `api_key`, `client_env`) are never
//! sent, and the slash commands that switch approvals off are refused
//! (`domain::BLOCKED_COMMANDS`).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Weak};
use std::time::Duration;

use aionui_api_types::{
    HERMES_ACTIVITY_CHANGED_EVENT, HERMES_AGENTS_CHANGED_EVENT, HERMES_THREADS_CHANGED_EVENT, HermesAccessMode,
    HermesActivityResponse, HermesAgentDto, HermesAttachmentDto, HermesCommandDto, HermesCommandsResponse,
    HermesEventsResponse, HermesHandoffStateDto, HermesOpenThreadResponse, HermesReactResponse, HermesReactionDto,
    HermesSendResultDto, HermesStatusResponse, HermesThreadDto, HermesThreadsResponse, HermesTranscriptResponse,
    HermesTranscriptRowDto,
};
use aionui_auth::RateLimiter;
use aionui_common::now_ms;
use futures_util::future::join_all;
use serde_json::{Value, json};
use tokio::sync::Notify;

use crate::activity::{self, ActivityBook, LiveRow, LiveStatus};
use crate::attachments::{self, UploadStore};
use crate::control;
use crate::domain::{
    HermesError, MAX_PAGE, MAX_QUERY_CHARS, ReactTarget, is_blocked_command, is_valid_profile_name, parse_mode,
    split_slash_command, validate_client_id, validate_message, validate_react, validate_session_id, validate_title,
};
use crate::hub::{EventSink, ProfileLink};
use crate::launcher::Launcher;
use crate::media;
use crate::notice;

const MAX_CURSOR_CHARS: usize = 4096;
const MAX_ALIAS_DEPTH: u8 = 3;
/// How long the thread list waits for the live overlay before showing the
/// stored rows as they are.
const ACTIVE_LIST_TIMEOUT: Duration = Duration::from_secs(3);
/// Activity tracker: poll interval, the pause after a `sessions.changed`
/// (several arrive together), the per-profile budget (dial included), and how
/// long a discovery of attachable gateways is reused.
const ACTIVITY_POLL: Duration = Duration::from_secs(5);
const ACTIVITY_DEBOUNCE: Duration = Duration::from_millis(750);
const ACTIVITY_PROFILE_BUDGET: Duration = Duration::from_secs(8);
const DISCOVERY_TTL_MS: i64 = 30_000;

pub struct HermesService {
    /// `AION_HERMES_MODE`: what Hermes allows while the integration is on.
    mode: HermesAccessMode,
    /// The host's "Link Hermes" switch. While off, [`Self::mode`] is `Off`:
    /// every route answers `HERMES_DISABLED`, the tracker stops and nothing is
    /// pushed.
    enabled: Arc<AtomicBool>,
    /// Canonical `~/.hermes`, when it exists.
    root: Option<PathBuf>,
    sink: Arc<dyn EventSink>,
    links: std::sync::Mutex<HashMap<String, Arc<ProfileLink>>>,
    launcher: Launcher,
    writes: RateLimiter,
    starts: RateLimiter,
    starting: std::sync::Mutex<HashSet<String>>,
    uploads: UploadStore,
    /// Threads working, waiting or finished unseen (memory only).
    activity: std::sync::Mutex<ActivityBook>,
    /// Signalled by any profile's gateway when its sessions change.
    activity_wake: Arc<Notify>,
    tracker_started: AtomicBool,
    /// Bumped to stop the running tracker task; a task exits once its
    /// generation is no longer current.
    tracker_generation: AtomicU64,
    /// Profiles whose gateway was attachable at the last discovery, and when.
    discovered: std::sync::Mutex<Option<(i64, Vec<String>)>>,
}

/// Drops every push while the integration is switched off, so no `hermes.*`
/// event reaches a client then (late frames from a closing gateway included).
struct SwitchedSink {
    inner: Arc<dyn EventSink>,
    enabled: Arc<AtomicBool>,
}

impl EventSink for SwitchedSink {
    fn emit(&self, name: &str, data: Value) {
        if self.enabled.load(Ordering::SeqCst) {
            self.inner.emit(name, data);
        }
    }

    fn note_viewer(&self, user_id: &str) {
        self.inner.note_viewer(user_id);
    }
}

/// A delivered file the media route may serve.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaFile {
    /// Canonical path (links resolved).
    pub path: PathBuf,
    pub content_type: &'static str,
    pub inline: bool,
    pub name: String,
}

fn secs_to_ms(value: Option<&Value>) -> Option<i64> {
    value.and_then(Value::as_f64).map(|s| (s * 1000.0) as i64)
}

fn non_empty(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

fn audit(user: &str, profile: &str, session: Option<&str>, action: &str) {
    tracing::info!(target: "hermes_audit", user, profile, session = session.unwrap_or(""), action, "hermes action");
}

/// Reactions in a Hermes `reactions` list (`MessageReaction`:
/// `{emoji, author, at?, seen?}`, `at` in epoch seconds). Entries without an
/// emoji or with an author other than `user` / `agent` are dropped.
pub fn reaction_list(value: Option<&Value>) -> Vec<HermesReactionDto> {
    value
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(|item| {
                    let emoji = non_empty(item, "emoji")?;
                    let author = item.get("author").and_then(Value::as_str)?;
                    if !matches!(author, "user" | "agent") {
                        return None;
                    }
                    Some(HermesReactionDto {
                        emoji,
                        author: author.to_string(),
                        at_ms: secs_to_ms(item.get("at")),
                    })
                })
                .collect()
        })
        .unwrap_or_default()
}

/// A transcript row's reactions, from `display_metadata.reactions`
/// (`persistence/sqlite/conversation/_store/messages.py::set_message_reaction`).
/// `display_metadata` arrives as an object, or as JSON text from older gateways.
pub fn row_reactions(row: &Value) -> Vec<HermesReactionDto> {
    match row.get("display_metadata") {
        Some(Value::Object(map)) => reaction_list(map.get("reactions")),
        Some(Value::String(text)) => serde_json::from_str::<Value>(text)
            .map(|meta| reaction_list(meta.get("reactions")))
            .unwrap_or_default(),
        _ => Vec::new(),
    }
}

/// Picker rows as threads, with `running` / `waiting` taken from a
/// `session.active_list` answer: the stored picker always reports
/// `running: false` (`gateway/session_listing.py`). A row matches a live
/// session by its `session_id`, `resolved_id` or `id`.
pub fn threads_from_rows(rows: &[Value], live: &[LiveRow]) -> Vec<HermesThreadDto> {
    let index = activity::live_index(live);
    rows.iter()
        .filter_map(|row| {
            let mut thread = thread_from_row(row)?;
            let status = std::iter::once(thread.session_id.clone())
                .chain(non_empty(row, "resolved_id"))
                .chain(non_empty(row, "id"))
                .find_map(|id| index.get(&id).copied());
            match status {
                Some(LiveStatus::Working) => thread.running = true,
                Some(LiveStatus::Waiting) => {
                    thread.running = true;
                    thread.waiting = true;
                }
                _ => {}
            }
            Some(thread)
        })
        .collect()
}

/// The first page of threads: the stored list plus the agent's open sessions.
///
/// Hermes's stored picker lists a local session only once it is closed (open
/// ones are the live feed's, `session.list {scope: live}`), so a thread just
/// started from Uriel, running or idle, was missing from every thread list
/// until it closed. Native Hermes pickers show both; so does this. Open
/// sessions already in the stored page are not repeated, a search keeps those
/// whose title or id contains it, and the result is newest first.
pub fn merge_open_threads(
    stored: Vec<HermesThreadDto>,
    open: Vec<HermesThreadDto>,
    query: Option<&str>,
) -> Vec<HermesThreadDto> {
    let listed: std::collections::HashSet<String> = stored.iter().map(|t| t.session_id.clone()).collect();
    let needle = query.map(|q| q.trim().to_lowercase()).filter(|q| !q.is_empty());
    let mut merged: Vec<HermesThreadDto> = open
        .into_iter()
        .filter(|t| !listed.contains(&t.session_id))
        .filter(|t| match &needle {
            None => true,
            Some(q) => {
                t.session_id.to_lowercase().contains(q)
                    || t.title.as_deref().is_some_and(|title| title.to_lowercase().contains(q))
            }
        })
        .collect();
    if merged.is_empty() {
        return stored;
    }
    merged.extend(stored);
    // Stable: equal times keep the stored order.
    merged.sort_by_key(|t| std::cmp::Reverse(t.last_active_at_ms.or(t.started_at_ms).unwrap_or(0)));
    merged
}

pub fn thread_from_row(row: &Value) -> Option<HermesThreadDto> {
    let session_id = non_empty(row, "session_id").or_else(|| non_empty(row, "id"))?;
    Some(HermesThreadDto {
        session_id,
        title: non_empty(row, "title"),
        source: non_empty(row, "source").unwrap_or_else(|| "unknown".into()),
        started_at_ms: secs_to_ms(row.get("started_at")),
        last_active_at_ms: secs_to_ms(row.get("last_active_at")).or_else(|| secs_to_ms(row.get("started_at"))),
        message_count: row.get("message_count").and_then(Value::as_u64).unwrap_or(0),
        model: non_empty(row, "model"),
        running: row.get("running").and_then(Value::as_bool).unwrap_or(false),
        waiting: false,
        pinned: row.get("pinned").and_then(Value::as_bool).unwrap_or(false),
        preview: non_empty(row, "preview"),
        last_reply: non_empty(row, "last_reply"),
    })
}

/// One mapped row, and the files a notice names that still need checking on disk.
#[derive(Debug, Clone, PartialEq)]
pub struct MappedRow {
    pub dto: HermesTranscriptRowDto,
    /// Absolute paths named in a notice body; see [`notice::named_files`].
    pub named_files: Vec<String>,
}

fn readable_reasoning(row: &Value) -> Option<String> {
    ["reasoning", "reasoning_content"]
        .iter()
        .find_map(|key| non_empty(row, key))
}

/// Map one stored row, or `None` for scaffolding no client shows.
///
/// Assistant text has its `MEDIA:` tags rendered as `media:N` references (see
/// `media::render`). A row Hermes wrote itself (`notice::classify`) becomes a
/// `system` row carrying a [`HermesNoticeDto`](aionui_api_types::HermesNoticeDto):
/// it is never shown as something the user typed.
pub fn map_row(row: &Value, profile: &str, session_id: &str) -> Option<MappedRow> {
    if row.get("display_kind").and_then(Value::as_str) == Some("hidden") {
        return None;
    }
    let role = non_empty(row, "role").unwrap_or_else(|| "system".into());
    let raw = row.get("text").and_then(Value::as_str).map(str::to_string);
    let base =
        |role: String, text: Option<String>, media: Vec<aionui_api_types::HermesMediaDto>| HermesTranscriptRowDto {
            row_id: row.get("row_id").and_then(Value::as_i64),
            role,
            kind: non_empty(row, "row_kind").unwrap_or_else(|| "message".into()),
            text,
            media,
            tool_name: non_empty(row, "name"),
            tool_context: non_empty(row, "context"),
            tool_call_id: non_empty(row, "tool_call_id"),
            tool_args: row.get("args").cloned().filter(|v| !v.is_null()),
            at_ms: secs_to_ms(row.get("timestamp")),
            reasoning: None,
            notice: None,
            reactions: row_reactions(row),
        };
    if non_empty(row, "row_kind").as_deref() != Some("compaction")
        && let Some(mut found) = notice::classify(row)
    {
        // A result can deliver files with `MEDIA:` tags too: render them in place.
        let mut media_refs = Vec::new();
        if let Some(detail) = found.dto.detail.take() {
            let rendered = media::render(&detail);
            found.dto.detail = Some(rendered.text);
            media_refs = rendered.media;
        }
        let named_files = found
            .named_files
            .into_iter()
            .filter(|path| !media_refs.iter().any(|m| &m.path == path))
            .collect();
        let mut dto = base(
            "system".into(),
            Some(found.label),
            media::to_dtos(&media_refs, profile, session_id),
        );
        if found.dto.category == "silent" && role == "assistant" {
            dto.reasoning = readable_reasoning(row);
        }
        dto.notice = Some(found.dto);
        return Some(MappedRow { dto, named_files });
    }
    let dto = match (role.as_str(), raw) {
        ("assistant", raw) => {
            let rendered = media::render(notice::strip_trailing_silence(raw.as_deref().unwrap_or("")));
            let media = media::to_dtos(&rendered.media, profile, session_id);
            let mut dto = base(role.clone(), raw.is_some().then_some(rendered.text), media);
            dto.reasoning = readable_reasoning(row);
            dto
        }
        ("user", Some(raw)) => {
            // What the user wrote; the files they sent become attachments. Only a
            // file in Hermes's own upload cache gets a URL.
            let (text, attachments) = notice::clean_user_text(&raw);
            let refs: Vec<media::MediaRef> = attachments
                .iter()
                .map(|file| media::MediaRef {
                    path: file.path.clone(),
                    name: file.name.clone(),
                    kind: if file.image {
                        "image"
                    } else {
                        media::kind_for(&file.name)
                    },
                })
                .collect();
            let mut dtos = media::to_dtos(&refs, profile, session_id);
            for dto in &mut dtos {
                if !(dto.path.contains("/.hermes/") && dto.path.contains("/cache/")) {
                    dto.url = None;
                }
            }
            base(role.clone(), Some(text), dtos)
        }
        (_, raw) => base(role.clone(), raw, Vec::new()),
    };
    Some(MappedRow {
        dto,
        named_files: Vec::new(),
    })
}

/// [`map_row`] without the on-disk check of named files; a hidden row maps to
/// an empty system row.
pub fn transcript_row(row: &Value, profile: &str, session_id: &str) -> HermesTranscriptRowDto {
    map_row(row, profile, session_id).map_or_else(
        || HermesTranscriptRowDto {
            row_id: row.get("row_id").and_then(Value::as_i64),
            role: "system".into(),
            kind: "message".into(),
            text: None,
            media: Vec::new(),
            tool_name: None,
            tool_context: None,
            tool_call_id: None,
            tool_args: None,
            at_ms: secs_to_ms(row.get("timestamp")),
            reasoning: None,
            notice: None,
            reactions: row_reactions(row),
        },
        |mapped| mapped.dto,
    )
}

/// The named files that exist as regular, non-credential files, as media.
async fn existing_named_files(paths: &[String]) -> Vec<media::MediaRef> {
    let mut found = Vec::new();
    for path in paths.iter().take(notice::MAX_NAMED_FILES) {
        let Some(resolved) = media::servable_path(path) else {
            continue;
        };
        if media::is_sensitive(&resolved) {
            continue;
        }
        if tokio::fs::metadata(&resolved).await.is_ok_and(|meta| meta.is_file()) {
            found.push(media::MediaRef {
                name: media::display_name(path),
                kind: media::kind_for(path),
                path: path.clone(),
            });
        }
    }
    found
}

/// Oldest first. Hermes already returns each page oldest first in both orders
/// (`tui_gateway/contracts/canonical_stored_reads.py`, `StoredTranscriptResult.rows`);
/// this guards against a future change rather than a known one.
pub fn oldest_first(mut rows: Vec<HermesTranscriptRowDto>) -> Vec<HermesTranscriptRowDto> {
    let descending = rows
        .first()
        .zip(rows.last())
        .is_some_and(|(a, b)| match (a.at_ms, b.at_ms) {
            (Some(a), Some(b)) => a > b,
            _ => false,
        });
    if descending {
        rows.reverse();
    }
    rows
}

/// What a `slash.exec` / `command.dispatch` reply asks the client to do.
#[derive(Debug, PartialEq, Eq)]
pub enum Dispatch {
    Output(String),
    Prefill(String),
    Submit { message: String, notice: Option<String> },
    Alias(String),
}

/// Interpret a dispatch reply the way Hermes Desktop does
/// (`apps/desktop/src/app/session/hooks/use-prompt-actions/slash.ts`, `handleDispatch`).
pub fn parse_dispatch(result: &Value) -> Dispatch {
    let output = || {
        non_empty(result, "output")
            .map(|o| match non_empty(result, "warning") {
                Some(w) => format!("warning: {w}\n{o}"),
                None => o,
            })
            .unwrap_or_else(|| "(no output)".into())
    };
    match result.get("type").and_then(Value::as_str) {
        Some("alias") => non_empty(result, "target").map_or_else(|| Dispatch::Output(output()), Dispatch::Alias),
        Some("prefill") => Dispatch::Prefill(non_empty(result, "message").unwrap_or_default()),
        Some("send") | Some("skill") => match non_empty(result, "message") {
            Some(message) => Dispatch::Submit {
                message,
                notice: non_empty(result, "notice"),
            },
            None => Dispatch::Output(output()),
        },
        _ => Dispatch::Output(output()),
    }
}

impl HermesService {
    /// Starts with the integration switched on; the host applies its switch
    /// through [`Self::set_enabled`] before serving a request.
    pub fn new(mode: HermesAccessMode, root: Option<PathBuf>, sink: Arc<dyn EventSink>, launcher: Launcher) -> Self {
        let enabled = Arc::new(AtomicBool::new(true));
        Self {
            mode,
            root: root.and_then(|r| r.canonicalize().ok()),
            sink: Arc::new(SwitchedSink {
                inner: sink,
                enabled: enabled.clone(),
            }),
            enabled,
            links: std::sync::Mutex::new(HashMap::new()),
            launcher,
            writes: RateLimiter::new(60, Duration::from_secs(60)),
            starts: RateLimiter::new(6, Duration::from_secs(600)),
            starting: std::sync::Mutex::new(HashSet::new()),
            uploads: UploadStore::default(),
            activity: std::sync::Mutex::new(ActivityBook::default()),
            activity_wake: Arc::new(Notify::new()),
            tracker_started: AtomicBool::new(false),
            tracker_generation: AtomicU64::new(0),
            discovered: std::sync::Mutex::new(None),
        }
    }

    /// `AION_HERMES_MODE`, `AION_HERMES_HOME` (default `~/.hermes`), `AION_HERMES_BIN`.
    pub fn from_env(sink: Arc<dyn EventSink>) -> Self {
        let mode = parse_mode(std::env::var("AION_HERMES_MODE").ok().as_deref());
        let root = std::env::var_os("AION_HERMES_HOME")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .or_else(|| dirs::home_dir().map(|h| h.join(".hermes")));
        Self::new(mode, root, sink, Launcher::from_env())
    }

    /// The effective mode: `AION_HERMES_MODE` while the integration is on,
    /// `Off` while it is switched off.
    pub fn mode(&self) -> HermesAccessMode {
        if self.enabled.load(Ordering::SeqCst) {
            self.mode
        } else {
            HermesAccessMode::Off
        }
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::SeqCst)
    }

    /// Apply the host's "Link Hermes" switch, at runtime.
    ///
    /// On: Hermes behaves as `AION_HERMES_MODE` says and the activity tracker
    /// starts. Off: every route answers as `Off` mode, the tracker stops, the
    /// live gateway connections are closed and the in-memory activity is
    /// dropped. Returns at once; closing connections finishes in the background.
    pub fn set_enabled(self: &Arc<Self>, enabled: bool) {
        let was = self.enabled.swap(enabled, Ordering::SeqCst);
        if enabled {
            if !was {
                tracing::info!("hermes: integration switched on");
            }
            self.start_activity_tracker();
            return;
        }
        if was {
            tracing::info!("hermes: integration switched off");
        }
        self.stop_activity_tracker();
        *self.discovered.lock().unwrap_or_else(|p| p.into_inner()) = None;
        *self.book() = ActivityBook::default();
        let links: Vec<Arc<ProfileLink>> = self
            .links
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .drain()
            .map(|(_, link)| link)
            .collect();
        if links.is_empty() {
            return;
        }
        match tokio::runtime::Handle::try_current() {
            Ok(runtime) => {
                runtime.spawn(async move {
                    for link in links {
                        link.disconnect().await;
                    }
                });
            }
            Err(_) => tracing::warn!("hermes: no runtime to close gateway links on; they close when dropped"),
        }
    }

    /// A signed-in user called a Hermes route: live events are pushed to them.
    pub fn note_viewer(&self, user: &str) {
        self.sink.note_viewer(user);
    }

    pub fn guard_read(&self) -> Result<(), HermesError> {
        match self.mode() {
            HermesAccessMode::Off => Err(HermesError::Disabled),
            _ => Ok(()),
        }
    }

    pub fn guard_write(&self, user: &str) -> Result<(), HermesError> {
        match self.mode() {
            HermesAccessMode::Off => Err(HermesError::Disabled),
            HermesAccessMode::ReadOnly => Err(HermesError::ReadOnly),
            HermesAccessMode::Full => self
                .writes
                .check_and_increment(user)
                .map_err(|_| HermesError::RateLimited),
        }
    }

    /// Every profile on disk: `default` (the root) plus `profiles/<name>`.
    /// A profile whose canonical home leaves `profiles/` (a symlink) is skipped.
    pub fn profiles(&self) -> Vec<(String, PathBuf)> {
        let Some(root) = &self.root else {
            return Vec::new();
        };
        let mut found = vec![("default".to_string(), root.clone())];
        let dir = root.join("profiles");
        let Ok(entries) = std::fs::read_dir(&dir) else {
            return found;
        };
        let mut named: Vec<(String, PathBuf)> = entries
            .filter_map(Result::ok)
            .filter_map(|entry| {
                let name = entry.file_name().to_str()?.to_string();
                if !is_valid_profile_name(&name) || name == "default" {
                    return None;
                }
                let home = entry.path().canonicalize().ok()?;
                (home.is_dir() && home.parent() == Some(dir.as_path())).then_some((name, home))
            })
            .collect();
        named.sort();
        found.extend(named);
        found
    }

    fn link(&self, profile: &str) -> Result<Arc<ProfileLink>, HermesError> {
        if !is_valid_profile_name(profile) {
            return Err(HermesError::UnknownProfile);
        }
        let root = self.root.clone().ok_or(HermesError::UnknownProfile)?;
        let home = self
            .profiles()
            .into_iter()
            .find(|(name, _)| name == profile)
            .map(|(_, home)| home)
            .ok_or(HermesError::UnknownProfile)?;
        let mut links = self.links.lock().unwrap_or_else(|p| p.into_inner());
        Ok(links
            .entry(profile.to_string())
            .or_insert_with(|| {
                ProfileLink::with_wake(
                    profile.to_string(),
                    home,
                    root,
                    self.sink.clone(),
                    self.activity_wake.clone(),
                )
            })
            .clone())
    }

    async fn agent(&self, name: &str, home: &Path) -> HermesAgentDto {
        let connected = {
            let link = self.links.lock().unwrap_or_else(|p| p.into_inner()).get(name).cloned();
            match link {
                Some(link) => link.current().await.is_some(),
                None => false,
            }
        };
        let root = self.root.clone().unwrap_or_default();
        match control::resolve(&root, home).await {
            Ok(Some(resolution)) => {
                let v = resolution.verdict;
                HermesAgentDto {
                    profile: name.to_string(),
                    can_start: !v.attachable && !v.update_fenced && v.state == "absent",
                    code_skew: v.code_skew(),
                    state: v.state,
                    attachable: v.attachable,
                    connected,
                    update_fenced: v.update_fenced,
                    reason_code: v.reason_code,
                    detail: v.message.or(v.detail),
                }
            }
            Ok(None) => HermesAgentDto {
                profile: name.to_string(),
                state: "unreachable".into(),
                attachable: false,
                connected: false,
                update_fenced: false,
                code_skew: false,
                can_start: true,
                reason_code: Some("no_gateway".into()),
                detail: Some("No Hermes gateway is running for this profile.".into()),
            },
            Err(err) => HermesAgentDto {
                profile: name.to_string(),
                state: "unreachable".into(),
                attachable: false,
                connected: false,
                update_fenced: false,
                code_skew: false,
                can_start: false,
                reason_code: Some(err.code().to_ascii_lowercase()),
                detail: Some(err.to_string()),
            },
        }
    }

    pub async fn status(&self) -> HermesStatusResponse {
        let mode = self.mode();
        let agents = if mode == HermesAccessMode::Off {
            Vec::new()
        } else {
            let profiles = self.profiles();
            join_all(profiles.iter().map(|(name, home)| self.agent(name, home))).await
        };
        HermesStatusResponse {
            mode,
            installed: self.root.is_some(),
            agents,
            checked_at_ms: now_ms(),
        }
    }

    pub async fn threads(
        &self,
        profile: &str,
        query: Option<&str>,
        cursor: Option<&str>,
        limit: Option<u32>,
    ) -> Result<HermesThreadsResponse, HermesError> {
        self.guard_read()?;
        let link = self.link(profile)?;
        let mut params = json!({"scope": "stored", "picker": true, "limit": limit.unwrap_or(50).clamp(1, MAX_PAGE)});
        if let Some(query) = query.map(str::trim).filter(|q| !q.is_empty()) {
            if query.chars().count() > MAX_QUERY_CHARS {
                return Err(HermesError::InvalidInput("search is too long".into()));
            }
            params["query"] = json!(query);
        }
        if let Some(cursor) = cursor.filter(|c| !c.is_empty()) {
            if cursor.len() > MAX_CURSOR_CHARS {
                return Err(HermesError::InvalidInput("invalid cursor".into()));
            }
            params["cursor"] = json!(cursor);
        }
        let conn = link.connection().await?;
        let result = conn.call("session.list", params).await?;
        // Best effort: without it the threads show as stored (never running).
        let live = match conn
            .call_with_timeout("session.active_list", json!({}), ACTIVE_LIST_TIMEOUT)
            .await
        {
            Ok(answer) => {
                let rows = activity::parse_active_list(&answer);
                self.fold_activity(profile, &rows);
                rows
            }
            Err(err) => {
                tracing::debug!(profile, code = err.code(), "hermes: session.active_list unavailable");
                Vec::new()
            }
        };
        let mut threads = result
            .get("sessions")
            .and_then(Value::as_array)
            .map(|rows| threads_from_rows(rows, &live))
            .unwrap_or_default();
        // First page only: open sessions are not in the stored list (see
        // `merge_open_threads`). Best effort, like the activity above.
        if cursor.is_none_or(str::is_empty) {
            let open_params = json!({"scope": "live", "picker": true, "limit": limit.unwrap_or(50).clamp(1, MAX_PAGE)});
            match conn.call("session.list", open_params).await {
                Ok(answer) => {
                    let open = answer
                        .get("sessions")
                        .and_then(Value::as_array)
                        .map(|rows| threads_from_rows(rows, &live))
                        .unwrap_or_default();
                    threads = merge_open_threads(threads, open, query);
                }
                Err(err) => {
                    tracing::debug!(profile, code = err.code(), "hermes: live session.list unavailable");
                }
            }
        }
        Ok(HermesThreadsResponse {
            profile: profile.to_string(),
            threads,
            next_cursor: non_empty(&result, "next_cursor"),
        })
    }

    pub async fn transcript(
        &self,
        profile: &str,
        session_id: &str,
        cursor: Option<&str>,
        limit: Option<u32>,
    ) -> Result<HermesTranscriptResponse, HermesError> {
        self.guard_read()?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        let mut params = json!({"session_id": session_id, "limit": limit.unwrap_or(100).clamp(1, MAX_PAGE),
                                "order": "latest"});
        if let Some(cursor) = cursor.filter(|c| !c.is_empty()) {
            if cursor.len() > MAX_CURSOR_CHARS {
                return Err(HermesError::InvalidInput("invalid cursor".into()));
            }
            params["cursor"] = json!(cursor);
        }
        let result = link.connection().await?.call("session.transcript", params).await?;
        let mut rows: Vec<HermesTranscriptRowDto> = Vec::new();
        for row in result
            .get("rows")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or_default()
        {
            let Some(mut mapped) = map_row(row, profile, session_id) else {
                continue;
            };
            if !mapped.named_files.is_empty() {
                let named = existing_named_files(&mapped.named_files).await;
                mapped.dto.media.extend(media::to_dtos(&named, profile, session_id));
            }
            rows.push(mapped.dto);
        }
        // Only what was offered with a URL may be fetched.
        link.record_delivered(
            session_id,
            rows.iter()
                .flat_map(|row| row.media.iter())
                .filter(|m| m.url.is_some())
                .map(|m| m.path.as_str()),
        );
        Ok(HermesTranscriptResponse {
            profile: profile.to_string(),
            session_id: session_id.to_string(),
            rows: oldest_first(rows),
            next_cursor: non_empty(&result, "next_cursor"),
        })
    }

    pub async fn open(&self, profile: &str, session_id: &str) -> Result<HermesOpenThreadResponse, HermesError> {
        self.guard_read()?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        let snapshot = link.attach(session_id).await?;
        self.clear_completed(profile, session_id);
        let prompts = link.prompts_for(session_id);
        let execution_state = if snapshot.get("running").and_then(Value::as_bool) == Some(true) {
            "running"
        } else if !prompts.is_empty() {
            "waiting"
        } else {
            "idle"
        };
        Ok(HermesOpenThreadResponse {
            profile: profile.to_string(),
            session_id: session_id.to_string(),
            execution_state: execution_state.into(),
            prompts,
            last_seq: link.last_seq(session_id),
        })
    }

    pub fn events(&self, profile: &str, session_id: &str, after: u64) -> Result<HermesEventsResponse, HermesError> {
        self.guard_read()?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        let (events, last_seq, truncated) = link.events_since(session_id, after);
        Ok(HermesEventsResponse {
            profile: profile.to_string(),
            session_id: session_id.to_string(),
            events,
            last_seq,
            truncated,
        })
    }

    pub async fn create_thread(
        &self,
        user: &str,
        profile: &str,
        title: Option<&str>,
    ) -> Result<HermesThreadDto, HermesError> {
        self.guard_write(user)?;
        let title = title.map(validate_title).transpose()?;
        let link = self.link(profile)?;
        let mut params = json!({"source": "gui", "request_id": uuid::Uuid::now_v7().to_string(),
                                "client": {"name": "uriel", "version": env!("CARGO_PKG_VERSION")}});
        if let Some(title) = &title {
            params["title"] = json!(title);
        }
        let created = link.connection().await?.call("session.create", params).await?;
        let session_id = created
            .pointer("/ref/session_id")
            .or_else(|| created.get("session_id"))
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| HermesError::Protocol("session.create returned no session id".into()))?;
        audit(user, profile, Some(&session_id), "create_thread");
        link.attach(&session_id).await?;
        self.sink
            .emit(HERMES_THREADS_CHANGED_EVENT, json!({"profile": profile}));
        Ok(HermesThreadDto {
            session_id,
            title,
            source: "gui".into(),
            started_at_ms: Some(now_ms()),
            last_active_at_ms: Some(now_ms()),
            message_count: 0,
            model: None,
            running: false,
            waiting: false,
            pinned: false,
            preview: None,
            last_reply: None,
        })
    }

    async fn submit(
        &self,
        link: &Arc<ProfileLink>,
        session_id: &str,
        text: &str,
        client_id: Option<&str>,
        attachments: Option<Value>,
    ) -> Result<Value, HermesError> {
        let mut params = json!({"session_id": session_id, "text": text});
        if let Some(id) = client_id {
            params["submission_id"] = json!(id);
        }
        if let Some(attachments) = attachments {
            params["attachments"] = attachments;
        }
        link.connection().await?.call("prompt.submit", params).await
    }

    fn prompt_result(receipt: &Value, notice: Option<String>) -> HermesSendResultDto {
        HermesSendResultDto {
            kind: "prompt".into(),
            admission_id: non_empty(receipt, "admission_id"),
            status: non_empty(receipt, "status"),
            output: notice,
            prefill: None,
        }
    }

    pub async fn send(
        &self,
        user: &str,
        profile: &str,
        session_id: &str,
        text: &str,
        client_id: Option<&str>,
        attachment_ids: &[String],
    ) -> Result<HermesSendResultDto, HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let text = if attachment_ids.is_empty() || !text.trim().is_empty() {
            validate_message(text)?
        } else {
            ""
        };
        if let Some(id) = client_id {
            validate_client_id(id)?;
        }
        let command = split_slash_command(text);
        if command.is_some() && !attachment_ids.is_empty() {
            return Err(HermesError::InvalidInput(
                "send slash commands without attachments".into(),
            ));
        }
        if let Some((name, _)) = &command
            && is_blocked_command(name)
        {
            audit(user, profile, Some(session_id), &format!("blocked_command:{name}"));
            return Err(HermesError::Refused(format!(
                "/{name} changes Hermes's approval safety and is not available from Uriel; use Telegram or the Hermes CLI"
            )));
        }
        let link = self.link(profile)?;
        // Subscribe first so the reply streams to Uriel as well as to Telegram.
        link.attach(session_id).await?;

        let Some((name, arg)) = command else {
            audit(user, profile, Some(session_id), "send");
            if attachment_ids.is_empty() {
                let receipt = self.submit(&link, session_id, text, client_id, None).await?;
                return Ok(Self::prompt_result(&receipt, None));
            }
            let items = self.uploads.take(user, profile, attachment_ids)?;
            let (text, attachments) = attachments::compose(text, &items);
            return match self.submit(&link, session_id, &text, client_id, attachments).await {
                Ok(receipt) => Ok(Self::prompt_result(&receipt, None)),
                Err(err) => {
                    self.uploads.restore(attachment_ids, items);
                    Err(err)
                }
            };
        };
        audit(user, profile, Some(session_id), &format!("command:{name}"));
        self.run_command(&link, session_id, name, arg, client_id, 0).await
    }

    fn run_command<'a>(
        &'a self,
        link: &'a Arc<ProfileLink>,
        session_id: &'a str,
        name: String,
        arg: String,
        client_id: Option<&'a str>,
        depth: u8,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<HermesSendResultDto, HermesError>> + Send + 'a>>
    {
        Box::pin(async move {
            if is_blocked_command(&name) {
                return Err(HermesError::Refused(format!(
                    "/{name} changes Hermes's approval safety and is not available from Uriel; use Telegram or the Hermes CLI"
                )));
            }
            let conn = link.connection().await?;
            let command = if arg.is_empty() {
                name.clone()
            } else {
                format!("{name} {arg}")
            };
            let result = match conn
                .call("slash.exec", json!({"session_id": session_id, "command": command}))
                .await
            {
                Ok(result) => result,
                Err(exec_error) => match conn
                    .call(
                        "command.dispatch",
                        json!({"session_id": session_id, "name": name, "arg": arg}),
                    )
                    .await
                {
                    Ok(result) => result,
                    // "not a quick/plugin/skill command" is routing noise; the exec error is the real one.
                    Err(_) => return Err(exec_error),
                },
            };
            match parse_dispatch(&result) {
                Dispatch::Output(output) => Ok(HermesSendResultDto {
                    kind: "command".into(),
                    admission_id: None,
                    status: None,
                    output: Some(output),
                    prefill: None,
                }),
                Dispatch::Prefill(message) => Ok(HermesSendResultDto {
                    kind: "command".into(),
                    admission_id: None,
                    status: None,
                    output: None,
                    prefill: Some(message),
                }),
                Dispatch::Submit { message, notice } => {
                    let receipt = self.submit(link, session_id, &message, client_id, None).await?;
                    Ok(Self::prompt_result(&receipt, notice))
                }
                Dispatch::Alias(target) => {
                    if depth >= MAX_ALIAS_DEPTH {
                        return Err(HermesError::Refused("command alias loop".into()));
                    }
                    let (target_name, target_arg) =
                        split_slash_command(&format!("/{}", target.trim_start_matches('/')))
                            .ok_or_else(|| HermesError::Protocol("empty alias target".into()))?;
                    let merged = [target_arg, arg]
                        .iter()
                        .filter(|s| !s.is_empty())
                        .cloned()
                        .collect::<Vec<_>>()
                        .join(" ");
                    self.run_command(link, session_id, target_name, merged, client_id, depth + 1)
                        .await
                }
            }
        })
    }

    /// Stage an upload in the profile's cache for the next message. A HEIC or
    /// HEIF photo is converted to JPEG first (`attachments::admissible_image`).
    pub async fn stage_attachment(
        &self,
        user: &str,
        profile: &str,
        file_name: &str,
        bytes: Vec<u8>,
    ) -> Result<HermesAttachmentDto, HermesError> {
        self.guard_write(user)?;
        let home = self
            .profiles()
            .into_iter()
            .find(|(name, _)| name == profile && is_valid_profile_name(profile))
            .map(|(_, home)| home)
            .ok_or(HermesError::UnknownProfile)?;
        let (file_name, bytes) = crate::attachments::admissible_image(file_name, bytes).await?;
        let staged = self.uploads.stage(user, profile, &home, &file_name, &bytes)?;
        audit(user, profile, None, &format!("attach:{}", staged.kind));
        Ok(staged)
    }

    /// Resolve a file the agent delivered on this thread. Refuses anything not
    /// delivered there, credential stores (requested or resolved path),
    /// non-regular files, and files over `media::MAX_SERVE_BYTES`.
    pub async fn media_file(&self, profile: &str, session_id: &str, path: &str) -> Result<MediaFile, HermesError> {
        self.guard_read()?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        let requested =
            media::servable_path(path).ok_or_else(|| HermesError::InvalidInput("invalid file path".into()))?;
        if !link.is_delivered(session_id, path) {
            // Not seen yet in this process: read the newest pages of the thread.
            let mut cursor: Option<String> = None;
            for _ in 0..5 {
                let page = self
                    .transcript(profile, session_id, cursor.as_deref(), Some(MAX_PAGE))
                    .await?;
                if link.is_delivered(session_id, path) {
                    break;
                }
                match page.next_cursor {
                    Some(next) => cursor = Some(next),
                    None => break,
                }
            }
        }
        if !link.is_delivered(session_id, path) {
            return Err(HermesError::MediaNotDelivered);
        }
        if media::is_sensitive(&requested) {
            return Err(HermesError::MediaNotDelivered);
        }
        let canonical = tokio::fs::canonicalize(&requested)
            .await
            .map_err(|_| HermesError::MediaMissing)?;
        if media::is_sensitive(&canonical) {
            return Err(HermesError::MediaNotDelivered);
        }
        let meta = tokio::fs::metadata(&canonical)
            .await
            .map_err(|_| HermesError::MediaMissing)?;
        if !meta.is_file() {
            return Err(HermesError::MediaMissing);
        }
        if meta.len() > media::MAX_SERVE_BYTES {
            return Err(HermesError::InvalidInput("the file is too large to open here".into()));
        }
        let (content_type, inline) = media::serve_type(&canonical);
        Ok(MediaFile {
            name: media::display_name(path),
            path: canonical,
            content_type,
            inline,
        })
    }

    pub async fn interrupt(&self, user: &str, profile: &str, session_id: &str) -> Result<(), HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        let generation = link.generation(session_id).await?;
        audit(user, profile, Some(session_id), "interrupt");
        link.connection()
            .await?
            .call(
                "session.interrupt",
                json!({"session_id": session_id, "execution_generation": generation}),
            )
            .await?;
        Ok(())
    }

    pub async fn respond(
        &self,
        user: &str,
        profile: &str,
        session_id: &str,
        prompt_id: &str,
        choice: Option<&str>,
        answers: Option<&BTreeMap<String, Option<String>>>,
    ) -> Result<(), HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        if prompt_id.is_empty() || prompt_id.len() > 256 {
            return Err(HermesError::InvalidInput("invalid promptId".into()));
        }
        if answers.is_some_and(|a| a.len() > 16 || a.values().flatten().any(|v| v.chars().count() > 10_000)) {
            return Err(HermesError::InvalidInput("answers are too large".into()));
        }
        let link = self.link(profile)?;
        audit(user, profile, Some(session_id), "respond");
        link.respond(session_id, prompt_id, choice, answers).await
    }

    async fn mutate(
        &self,
        link: &Arc<ProfileLink>,
        session_id: &str,
        operation: &str,
        payload: Value,
    ) -> Result<(), HermesError> {
        let snapshot = link.attach(session_id).await?;
        let revision = snapshot
            .get("revision")
            .and_then(Value::as_i64)
            .ok_or_else(|| HermesError::Protocol("snapshot without revision".into()))?;
        link.connection()
            .await?
            .call(
                "session.mutate",
                json!({"session_id": session_id, "request_id": uuid::Uuid::now_v7().to_string(),
                       "expected_revision": revision, "operation": operation, "payload": payload}),
            )
            .await?;
        Ok(())
    }

    pub async fn rename(&self, user: &str, profile: &str, session_id: &str, title: &str) -> Result<(), HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let title = validate_title(title)?;
        let link = self.link(profile)?;
        audit(user, profile, Some(session_id), "rename");
        self.mutate(&link, session_id, "rename", json!({"title": title}))
            .await?;
        self.sink
            .emit(HERMES_THREADS_CHANGED_EVENT, json!({"profile": profile}));
        Ok(())
    }

    pub async fn archive(
        &self,
        user: &str,
        profile: &str,
        session_id: &str,
        archived: bool,
    ) -> Result<(), HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        audit(
            user,
            profile,
            Some(session_id),
            if archived { "archive" } else { "unarchive" },
        );
        self.mutate(&link, session_id, "archive", json!({"archived": archived}))
            .await?;
        self.sink
            .emit(HERMES_THREADS_CHANGED_EVENT, json!({"profile": profile}));
        Ok(())
    }

    fn platform(platform: Option<&str>) -> Result<String, HermesError> {
        let platform = platform
            .map(str::trim)
            .filter(|p| !p.is_empty())
            .unwrap_or("telegram")
            .to_ascii_lowercase();
        if platform.len() > 32 || !platform.bytes().all(|b| b.is_ascii_lowercase() || b == b'_') {
            return Err(HermesError::InvalidInput("invalid platform".into()));
        }
        Ok(platform)
    }

    /// Point the profile's home chat on `platform` at this thread
    /// (`gateway/session_handoff.py::request`).
    pub async fn handoff(
        &self,
        user: &str,
        profile: &str,
        session_id: &str,
        platform: Option<&str>,
    ) -> Result<HermesHandoffStateDto, HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let platform = Self::platform(platform)?;
        let link = self.link(profile)?;
        link.attach(session_id).await?;
        audit(user, profile, Some(session_id), &format!("handoff:{platform}"));
        let result = link
            .connection()
            .await?
            .call(
                "handoff.request",
                json!({"session_id": session_id, "platform": platform}),
            )
            .await?;
        Ok(HermesHandoffStateDto {
            state: "pending".into(),
            platform: non_empty(&result, "platform").or(Some(platform)),
            home_name: non_empty(&result, "home_name"),
            error: None,
        })
    }

    pub async fn handoff_state(&self, profile: &str, session_id: &str) -> Result<HermesHandoffStateDto, HermesError> {
        self.guard_read()?;
        validate_session_id(session_id)?;
        let link = self.link(profile)?;
        link.attach(session_id).await?;
        let result = link
            .connection()
            .await?
            .call("handoff.state", json!({"session_id": session_id}))
            .await?;
        Ok(HermesHandoffStateDto {
            state: non_empty(&result, "state").unwrap_or_default(),
            platform: non_empty(&result, "platform"),
            home_name: None,
            error: non_empty(&result, "error"),
        })
    }

    pub async fn commands(&self, profile: &str) -> Result<HermesCommandsResponse, HermesError> {
        self.guard_read()?;
        let link = self.link(profile)?;
        let result = link.connection().await?.call("commands.catalog", json!({})).await?;
        let commands = result
            .get("pairs")
            .and_then(Value::as_array)
            .map(|pairs| {
                pairs
                    .iter()
                    .filter_map(|pair| {
                        let name = pair.get(0)?.as_str()?.to_string();
                        let description = pair.get(1).and_then(Value::as_str).unwrap_or("").to_string();
                        let bare = name.trim_start_matches('/').to_ascii_lowercase();
                        (!is_blocked_command(&bare)).then_some(HermesCommandDto { name, description })
                    })
                    .collect()
            })
            .unwrap_or_default();
        Ok(HermesCommandsResponse {
            profile: profile.to_string(),
            commands,
        })
    }

    /// Set or clear the user's reaction on one row (`message.react`,
    /// `gateway/session_reactions.py`). The author is always `user`.
    pub async fn react(
        &self,
        user: &str,
        profile: &str,
        session_id: &str,
        row_id: Option<i64>,
        newest_role: Option<&str>,
        emoji: Option<&str>,
    ) -> Result<HermesReactResponse, HermesError> {
        self.guard_write(user)?;
        validate_session_id(session_id)?;
        let (target, emoji) = validate_react(row_id, newest_role, emoji)?;
        let link = self.link(profile)?;
        // `message.react` serves only a session the gateway holds live
        // (`authority.sessions`); `session.resume` publishes it there.
        link.attach(session_id).await?;
        audit(
            user,
            profile,
            Some(session_id),
            if emoji.is_some() { "react" } else { "unreact" },
        );
        let mut params = json!({"session_id": session_id, "emoji": emoji, "author": "user"});
        match target {
            ReactTarget::Row(id) => params["row_id"] = json!(id),
            ReactTarget::Newest(role) => params["newest_role"] = json!(role),
        }
        let result = link.connection().await?.call("message.react", params).await?;
        let row_id = result
            .get("row_id")
            .and_then(Value::as_i64)
            .ok_or_else(|| HermesError::Protocol("message.react returned no row id".into()))?;
        Ok(HermesReactResponse {
            row_id,
            reactions: reaction_list(result.get("reactions")),
        })
    }

    fn book(&self) -> std::sync::MutexGuard<'_, ActivityBook> {
        self.activity.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn emit_activity(&self, snapshot: HermesActivityResponse) {
        self.sink.emit(
            HERMES_ACTIVITY_CHANGED_EVENT,
            serde_json::to_value(snapshot).unwrap_or(Value::Null),
        );
    }

    /// Fold one profile's live answer into the tracker, pushing on a change.
    fn fold_activity(&self, profile: &str, rows: &[LiveRow]) {
        let now = now_ms();
        let snapshot = {
            let mut book = self.book();
            book.apply(profile, rows, now).then(|| book.snapshot(now))
        };
        if let Some(snapshot) = snapshot {
            self.emit_activity(snapshot);
        }
    }

    fn clear_completed(&self, profile: &str, session_id: &str) -> bool {
        let snapshot = {
            let mut book = self.book();
            book.mark_seen(profile, session_id).then(|| book.snapshot(now_ms()))
        };
        let cleared = snapshot.is_some();
        if let Some(snapshot) = snapshot {
            self.emit_activity(snapshot);
        }
        cleared
    }

    /// `GET /api/hermes/activity`.
    pub fn activity(&self) -> Result<HermesActivityResponse, HermesError> {
        self.guard_read()?;
        Ok(self.book().snapshot(now_ms()))
    }

    /// The user saw a thread: clear its "completed" mark. Only Uriel's memory
    /// changes, so read-only mode allows it.
    pub fn mark_seen(&self, profile: &str, session_id: &str) -> Result<bool, HermesError> {
        self.guard_read()?;
        if !is_valid_profile_name(profile) {
            return Err(HermesError::UnknownProfile);
        }
        validate_session_id(session_id)?;
        Ok(self.clear_completed(profile, session_id))
    }

    /// Profiles whose gateway is attachable now, from a discovery at most
    /// [`DISCOVERY_TTL_MS`] old. Never starts a gateway.
    async fn attachable_profiles(&self) -> Vec<String> {
        let now = now_ms();
        let cached = self.discovered.lock().unwrap_or_else(|p| p.into_inner()).clone();
        if let Some((at, names)) = cached
            && now - at < DISCOVERY_TTL_MS
        {
            return names;
        }
        let Some(root) = self.root.clone() else {
            return Vec::new();
        };
        let profiles = self.profiles();
        let verdicts = join_all(profiles.iter().map(|(_, home)| control::resolve(&root, home))).await;
        let names: Vec<String> = profiles
            .into_iter()
            .zip(verdicts)
            .filter(|(_, verdict)| matches!(verdict, Ok(Some(r)) if r.verdict.attachable))
            .map(|((name, _), _)| name)
            .collect();
        *self.discovered.lock().unwrap_or_else(|p| p.into_inner()) = Some((now, names.clone()));
        names
    }

    async fn live_rows(&self, profile: &str) -> Result<Vec<LiveRow>, HermesError> {
        let link = self.link(profile)?;
        let poll = async {
            let conn = link.connection().await?;
            let answer = conn
                .call_with_timeout("session.active_list", json!({}), ACTIVE_LIST_TIMEOUT)
                .await?;
            Ok(activity::parse_active_list(&answer))
        };
        tokio::time::timeout(ACTIVITY_PROFILE_BUDGET, poll)
            .await
            .unwrap_or(Err(HermesError::Timeout))
    }

    /// One tracker round: ask every attachable gateway what is running and
    /// fold the answers in. A profile that fails (or is no longer attachable)
    /// keeps its live entries for `activity::FAIL_GRACE_MS`.
    pub async fn poll_activity_once(&self) {
        if self.mode() == HermesAccessMode::Off {
            return;
        }
        let names = self.attachable_profiles().await;
        let answers = join_all(
            names
                .iter()
                .map(|name| async move { (name, self.live_rows(name).await) }),
        )
        .await;
        let now = now_ms();
        let snapshot = {
            let mut book = self.book();
            let mut changed = false;
            let mut polled = HashSet::new();
            for (name, outcome) in answers {
                polled.insert(name.clone());
                match outcome {
                    Ok(rows) => changed |= book.apply(name, &rows, now),
                    Err(err) => {
                        if !book.is_failing(name) {
                            tracing::info!(profile = %name, code = err.code(), "hermes: activity poll failed");
                        }
                        changed |= book.profile_failed(name, now);
                    }
                }
            }
            for profile in book.live_profiles() {
                if !polled.contains(&profile) {
                    changed |= book.profile_failed(&profile, now);
                }
            }
            changed.then(|| book.snapshot(now))
        };
        if let Some(snapshot) = snapshot {
            self.emit_activity(snapshot);
        }
    }

    /// Start the activity tracker: a background task that polls every
    /// [`ACTIVITY_POLL`], and [`ACTIVITY_DEBOUNCE`] after a gateway reports
    /// changed sessions. Does nothing when Hermes is off, when it already runs,
    /// or outside a Tokio runtime. The task ends when the service is dropped or
    /// [`Self::stop_activity_tracker`] is called.
    pub fn start_activity_tracker(self: &Arc<Self>) {
        if self.mode() == HermesAccessMode::Off || self.root.is_none() {
            return;
        }
        let Ok(runtime) = tokio::runtime::Handle::try_current() else {
            return;
        };
        if self.tracker_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let generation = self.tracker_generation.load(Ordering::SeqCst);
        let service: Weak<Self> = Arc::downgrade(self);
        let wake = self.activity_wake.clone();
        tracing::info!("hermes: activity tracker started");
        runtime.spawn(async move {
            let current = |service: &Weak<Self>| {
                service
                    .upgrade()
                    .filter(|service| service.tracker_generation.load(Ordering::SeqCst) == generation)
            };
            loop {
                if current(&service).is_none() {
                    break;
                }
                if tokio::time::timeout(ACTIVITY_POLL, wake.notified()).await.is_ok() {
                    if current(&service).is_none() {
                        break;
                    }
                    tokio::time::sleep(ACTIVITY_DEBOUNCE).await;
                    // Swallow a wake that arrived during the pause: this round covers it.
                    let _ = tokio::time::timeout(Duration::ZERO, wake.notified()).await;
                }
                let Some(service) = current(&service) else { break };
                service.poll_activity_once().await;
            }
            tracing::info!("hermes: activity tracker stopped");
        });
    }

    /// Stop the activity tracker; it polls no more. Idempotent.
    pub fn stop_activity_tracker(&self) {
        self.tracker_generation.fetch_add(1, Ordering::SeqCst);
        if self.tracker_started.swap(false, Ordering::SeqCst) {
            // Wake the task so it exits now rather than after its interval;
            // a stored permit covers a task that is not waiting yet.
            self.activity_wake.notify_one();
        }
    }

    /// The activity tracker is running.
    pub fn tracks_activity(&self) -> bool {
        self.tracker_started.load(Ordering::SeqCst)
    }

    /// Start a dormant profile's gateway (the Start button).
    pub async fn start(&self, user: &str, profile: &str) -> Result<(HermesAgentDto, String), HermesError> {
        self.guard_write(user)?;
        self.starts
            .check_and_increment(user)
            .map_err(|_| HermesError::RateLimited)?;
        let (name, home) = self
            .profiles()
            .into_iter()
            .find(|(name, _)| name == profile && is_valid_profile_name(profile))
            .ok_or(HermesError::UnknownProfile)?;
        let before = self.agent(&name, &home).await;
        if before.attachable {
            return Ok((before, "already running".into()));
        }
        if before.update_fenced {
            return Err(HermesError::Refused(
                "Hermes is updating; start it again when the update finishes".into(),
            ));
        }
        if !self
            .starting
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .insert(name.clone())
        {
            return Err(HermesError::Refused("this gateway is already starting".into()));
        }
        audit(user, &name, None, "start_gateway");
        let outcome = self.launcher.start(&name).await;
        self.starting.lock().unwrap_or_else(|p| p.into_inner()).remove(&name);
        let detail = outcome?;
        // The activity tracker picks the new gateway up on its next round.
        *self.discovered.lock().unwrap_or_else(|p| p.into_inner()) = None;
        self.sink.emit(HERMES_AGENTS_CHANGED_EVENT, json!({"profile": name}));
        Ok((self.agent(&name, &home).await, detail))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hub::tests::Recorder;

    fn service(mode: HermesAccessMode, root: Option<PathBuf>) -> HermesService {
        HermesService::new(
            mode,
            root,
            Arc::new(Recorder::default()),
            Launcher::new(PathBuf::from("/nonexistent/hermes")),
        )
    }

    #[test]
    fn dispatch_shapes_follow_desktop() {
        assert_eq!(
            parse_dispatch(&json!({"type": "exec", "output": "ok"})),
            Dispatch::Output("ok".into())
        );
        assert_eq!(
            parse_dispatch(&json!({"type": "skill", "message": "BODY", "notice": "loaded"})),
            Dispatch::Submit {
                message: "BODY".into(),
                notice: Some("loaded".into())
            }
        );
        assert_eq!(
            parse_dispatch(&json!({"type": "alias", "target": "model"})),
            Dispatch::Alias("model".into())
        );
        assert_eq!(
            parse_dispatch(&json!({"type": "prefill", "message": "redo"})),
            Dispatch::Prefill("redo".into())
        );
        assert_eq!(
            parse_dispatch(&json!({"output": "plain", "warning": "w"})),
            Dispatch::Output("warning: w\nplain".into())
        );
    }

    #[test]
    fn thread_rows_map_from_live_shape() {
        // Shape captured live from `session.list {scope: stored, picker: true}` on 2026-11-19.
        let row = json!({"id": "20261119_102103_345103bc", "session_id": "20261119_102103_345103bc",
            "title": "Switch all agents to GPT 6.2 Astra", "source": "telegram", "started_at": 1795101663.325139,
            "message_count": 54, "model": "gpt-6-astra", "running": false, "preview": "I want all agents",
            "cwd": null, "last_active_at": 1795102363.2030778, "pinned": false, "last_reply": "Set GPT 6.2"});
        let thread = thread_from_row(&row).unwrap();
        assert_eq!(thread.source, "telegram");
        assert_eq!(thread.started_at_ms, Some(1_795_101_663_325));
        assert_eq!(thread.message_count, 54);
        assert_eq!(thread.last_reply.as_deref(), Some("Set GPT 6.2"));
    }

    fn thread(id: &str, title: &str, last_active_secs: i64) -> HermesThreadDto {
        thread_from_row(&json!({"session_id": id, "title": title, "source": "local",
            "started_at": last_active_secs as f64, "last_active_at": last_active_secs as f64, "message_count": 2}))
        .unwrap()
    }

    #[test]
    fn open_sessions_join_the_stored_list() {
        // user's case (2026-11-22): two open local threads were missing from the list.
        let stored = vec![
            thread("telegram-1", "Switch all agents", 1_795_100_000),
            thread("closed-1", "Old", 1_790_000_000),
        ];
        let open = vec![
            thread("local-new", "Create Angel Mail marketing", 1_795_380_000),
            thread("telegram-1", "Switch all agents", 1_795_100_000),
        ];
        let merged = merge_open_threads(stored, open, None);
        let ids: Vec<&str> = merged.iter().map(|t| t.session_id.as_str()).collect();
        assert_eq!(ids, ["local-new", "telegram-1", "closed-1"]);
    }

    #[test]
    fn search_filters_open_sessions_by_title_or_id() {
        let open = vec![
            thread("local-a", "Angel Mail profile", 2),
            thread("local-b", "Webinar post", 3),
        ];
        let merged = merge_open_threads(vec![], open, Some("angel"));
        assert_eq!(merged.len(), 1);
        assert_eq!(merged[0].session_id, "local-a");
    }

    #[test]
    fn no_open_sessions_leaves_the_page_unchanged() {
        let stored = vec![thread("a", "A", 5), thread("b", "B", 9)];
        let merged = merge_open_threads(stored.clone(), vec![], None);
        assert_eq!(merged, stored);
    }

    #[test]
    fn reactions_come_from_display_metadata_in_either_form() {
        let list = json!([
            {"emoji": "👍", "author": "user", "at": 1795199504.25, "seen": true},
            {"emoji": "🎉", "author": "agent"},
            {"emoji": "  ", "author": "user"},
            {"emoji": "x", "author": "someone"},
            {"author": "agent"},
            "👍",
            {"emoji": "🔥", "author": "agent", "at": "soon"},
        ]);
        let expected = vec![
            HermesReactionDto {
                emoji: "👍".into(),
                author: "user".into(),
                at_ms: Some(1_795_199_504_250),
            },
            HermesReactionDto {
                emoji: "🎉".into(),
                author: "agent".into(),
                at_ms: None,
            },
            HermesReactionDto {
                emoji: "🔥".into(),
                author: "agent".into(),
                at_ms: None,
            },
        ];
        let object = json!({"role": "assistant", "text": "hi", "row_id": 3,
                            "display_metadata": {"reactions": list.clone(), "gateway_input_owner": "x"}});
        assert_eq!(row_reactions(&object), expected);
        let text = json!({"role": "assistant", "text": "hi",
                          "display_metadata": json!({"reactions": list}).to_string()});
        assert_eq!(row_reactions(&text), expected);
        assert!(row_reactions(&json!({"display_metadata": "not json"})).is_empty());
        assert!(row_reactions(&json!({"display_metadata": {"reactions": "👍"}})).is_empty());
        assert!(row_reactions(&json!({"role": "user"})).is_empty());

        // Message rows and notice rows both carry them.
        assert_eq!(transcript_row_test(&object).reactions.len(), 3);
        let notice = json!({"role": "assistant", "text": "[SILENT]", "row_id": 5,
                            "display_metadata": {"reactions": [{"emoji": "👀", "author": "user"}]}});
        let mapped = map_row(&notice, "demo-agent", "s1").unwrap();
        assert!(mapped.dto.notice.is_some());
        assert_eq!(mapped.dto.reactions[0].emoji, "👀");
    }

    #[test]
    fn live_sessions_mark_picker_rows_running_or_waiting() {
        let rows = vec![
            json!({"id": "a", "session_id": "a", "resolved_id": "a", "source": "telegram", "running": false}),
            json!({"id": "root-b", "session_id": "root-b", "resolved_id": "tip-b", "source": "cli", "running": false}),
            json!({"id": "c", "session_id": "c", "source": "gui", "running": false}),
            json!({"id": "d", "session_id": "d", "source": "gui", "running": false}),
        ];
        let live = activity::parse_active_list(&json!({"sessions": [
            {"id": "a", "session_key": "a", "status": "working"},
            {"id": "tip-b", "session_key": "tip-b", "status": "waiting"},
            {"id": "c", "session_key": "c", "status": "idle"},
            {"id": "x", "session_key": "d", "status": "starting"},
        ]}));
        let threads = threads_from_rows(&rows, &live);
        let flags: Vec<(&str, bool, bool)> = threads
            .iter()
            .map(|t| (t.session_id.as_str(), t.running, t.waiting))
            .collect();
        assert_eq!(
            flags,
            vec![
                ("a", true, false),
                ("root-b", true, true),
                ("c", false, false),
                ("d", true, false)
            ]
        );
        // No live answer: as stored.
        assert!(threads_from_rows(&rows, &[]).iter().all(|t| !t.running && !t.waiting));
    }

    fn transcript_row_test(row: &Value) -> HermesTranscriptRowDto {
        transcript_row(row, "demo-agent", "s1")
    }

    #[test]
    fn assistant_media_tags_render_but_user_text_is_untouched() {
        let assistant = transcript_row(
            &json!({"role": "assistant", "text": "Here\nMEDIA:/tmp/a.png", "row_kind": "message"}),
            "demo-agent",
            "s1",
        );
        assert_eq!(assistant.text.as_deref(), Some("Here\n![a.png](media:0)"));
        assert_eq!(
            assistant.media[0].url.as_deref(),
            Some("/api/hermes/agents/demo-agent/threads/s1/media?path=%2Ftmp%2Fa.png")
        );
        let user = transcript_row(&json!({"role": "user", "text": "MEDIA:/tmp/a.png"}), "demo-agent", "s1");
        assert_eq!(user.text.as_deref(), Some("MEDIA:/tmp/a.png"));
        assert!(user.media.is_empty());
        // The user's own image is offered from Hermes's upload cache only.
        let sent = transcript_row(
            &json!({"role": "user", "text": "like this\n\n[Image attached at: /Users/a/.hermes/profiles/demo-agent/cache/images/i.jpg]\n[Image attached at: /etc/hosts.png]\n[screenshot]\n[screenshot]"}),
            "demo-agent",
            "s1",
        );
        assert_eq!(sent.text.as_deref(), Some("like this"));
        assert_eq!(sent.media.len(), 2);
        assert!(sent.media[0].url.is_some() && sent.media[0].kind == "image");
        assert!(sent.media[1].url.is_none());
    }

    #[test]
    fn machine_rows_become_notices_and_never_user_bubbles() {
        let row = json!({"role": "user", "row_id": 13699, "timestamp": 1795199504.0, "row_kind": "message",
            "display_kind": "internal_notification",
            "text": "[ASYNC DELEGATION BATCH COMPLETE — deleg_1]\nPreamble.\n\n--- ✓ TASK 1/1: Make the proof.  (status=completed, api_calls=3, 12.2s) ---\nBuilt `/tmp/out/proof.png` and delivered MEDIA:/tmp/out/pack.zip\nFull live transcript (complete tool/assistant trace): /x/task-0.log\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user.]"});
        let mapped = map_row(&row, "demo-agent", "s1").unwrap();
        assert_eq!(mapped.dto.role, "system");
        assert_eq!(mapped.dto.text.as_deref(), Some("Background agent finished"));
        let notice = mapped.dto.notice.as_ref().unwrap();
        assert_eq!((notice.category.as_str(), notice.count), ("delegation", Some(1)));
        let detail = notice.detail.as_deref().unwrap();
        assert!(detail.contains("[pack.zip](media:0)"), "{detail}");
        assert!(!detail.contains("MEDIA:"));
        assert_eq!(mapped.dto.media.len(), 1, "the tagged file");
        assert_eq!(
            mapped.named_files,
            vec!["/tmp/out/proof.png"],
            "the named file is checked on disk first"
        );

        let silent = map_row(
            &json!({"role": "assistant", "text": "[SILENT]", "row_id": 5}),
            "demo-agent",
            "s1",
        )
        .unwrap();
        assert_eq!(silent.dto.role, "system");
        assert_eq!(silent.dto.text.as_deref(), Some(""));
        assert_eq!(silent.dto.notice.unwrap().kind, "silent");

        assert!(
            map_row(
                &json!({"role": "user", "text": "scaffold", "display_kind": "hidden"}),
                "demo-agent",
                "s1"
            )
            .is_none()
        );

        let reply = map_row(
            &json!({"role": "assistant", "text": "Here.\n\nNO_REPLY", "reasoning": "Checked the exports."}),
            "demo-agent",
            "s1",
        )
        .unwrap();
        assert_eq!(reply.dto.text.as_deref(), Some("Here."));
        assert_eq!(reply.dto.reasoning.as_deref(), Some("Checked the exports."));
        assert!(reply.dto.notice.is_none());
    }

    #[tokio::test]
    async fn only_named_files_that_exist_and_are_not_credentials_are_offered() {
        let dir = tempfile::tempdir().unwrap();
        let image = dir.path().join("a.png");
        std::fs::write(&image, b"png").unwrap();
        std::fs::create_dir_all(dir.path().join(".ssh")).unwrap();
        let key = dir.path().join(".ssh/id.txt");
        std::fs::write(&key, b"k").unwrap();
        let found = existing_named_files(&[
            image.to_string_lossy().into_owned(),
            dir.path().join("missing.png").to_string_lossy().into_owned(),
            dir.path().to_string_lossy().into_owned(),
            key.to_string_lossy().into_owned(),
            "relative/a.png".into(),
        ])
        .await;
        assert_eq!(found.len(), 1);
        assert_eq!((found[0].name.as_str(), found[0].kind), ("a.png", "image"));
    }

    #[test]
    fn transcript_rows_map_and_sort_oldest_first() {
        // Shape captured live from `session.transcript` on 2026-11-19.
        let rows = vec![
            transcript_row_test(
                &json!({"role": "assistant", "text": "b", "timestamp": 20.0, "row_id": 2, "row_kind": "message"}),
            ),
            transcript_row_test(
                &json!({"role": "tool", "name": "terminal", "context": "date", "tool_call_id": "c1",
                                    "timestamp": 15.0, "args": {"command": "date"}, "row_kind": "message"}),
            ),
            transcript_row_test(
                &json!({"role": "user", "text": "a", "timestamp": 10.0, "row_id": 1, "row_kind": "message"}),
            ),
        ];
        let rows = oldest_first(rows);
        assert_eq!(rows[0].text.as_deref(), Some("a"));
        assert_eq!(rows[1].tool_name.as_deref(), Some("terminal"));
        assert_eq!(rows[1].tool_args, Some(json!({"command": "date"})));
        assert_eq!(rows[2].at_ms, Some(20_000));
    }

    #[test]
    fn modes_gate_reads_and_writes() {
        let off = service(HermesAccessMode::Off, None);
        assert!(matches!(off.guard_read(), Err(HermesError::Disabled)));
        let ro = service(HermesAccessMode::ReadOnly, None);
        assert!(ro.guard_read().is_ok());
        assert!(matches!(ro.guard_write("u"), Err(HermesError::ReadOnly)));
        let full = service(HermesAccessMode::Full, None);
        for _ in 0..60 {
            full.guard_write("u").unwrap();
        }
        assert!(matches!(full.guard_write("u"), Err(HermesError::RateLimited)));
        assert!(full.guard_write("other").is_ok());
    }

    #[test]
    fn profiles_come_only_from_disk_and_reject_escapes() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join(".hermes");
        std::fs::create_dir_all(root.join("profiles/demo-agent")).unwrap();
        std::fs::create_dir_all(root.join("profiles/.hidden")).unwrap();
        std::fs::create_dir_all(dir.path().join("outside")).unwrap();
        std::os::unix::fs::symlink(dir.path().join("outside"), root.join("profiles/escape")).unwrap();
        let svc = service(HermesAccessMode::Full, Some(root));
        let names: Vec<String> = svc.profiles().into_iter().map(|(n, _)| n).collect();
        assert_eq!(names, vec!["default", "demo-agent"]);
        assert!(matches!(svc.link("escape"), Err(HermesError::UnknownProfile)));
        assert!(matches!(svc.link("../etc"), Err(HermesError::UnknownProfile)));
        assert!(svc.link("demo-agent").is_ok());
    }

    #[tokio::test]
    async fn blocked_commands_are_refused_before_any_hermes_call() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join(".hermes");
        std::fs::create_dir_all(&root).unwrap();
        let svc = service(HermesAccessMode::Full, Some(root));
        let link = svc.link("default").unwrap();
        // No gateway exists, so reaching Hermes would fail with GatewayUnavailable;
        // a Refused proves the block happens first.
        let err = svc
            .run_command(&link, "s1", "yolo".into(), String::new(), None, 0)
            .await
            .unwrap_err();
        assert!(matches!(err, HermesError::Refused(ref m) if m.contains("/yolo")));
    }

    #[tokio::test]
    async fn the_switch_turns_hermes_off_and_back_on_at_runtime() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join(".hermes");
        std::fs::create_dir_all(&root).unwrap();
        let recorder = Arc::new(Recorder::default());
        let svc = Arc::new(HermesService::new(
            HermesAccessMode::Full,
            Some(root),
            recorder.clone(),
            Launcher::new(PathBuf::from("/nonexistent/hermes")),
        ));

        svc.set_enabled(false);
        assert_eq!(svc.mode(), HermesAccessMode::Off);
        assert!(matches!(svc.guard_read(), Err(HermesError::Disabled)));
        assert!(matches!(svc.guard_write("u"), Err(HermesError::Disabled)));
        assert!(matches!(svc.activity(), Err(HermesError::Disabled)));
        let status = svc.status().await;
        assert_eq!(status.mode, HermesAccessMode::Off);
        assert!(status.agents.is_empty(), "no profile is probed while off");
        assert!(!svc.tracks_activity());
        // Nothing is pushed while off.
        svc.sink
            .emit(HERMES_AGENTS_CHANGED_EVENT, json!({"profile": "default"}));
        assert!(recorder.names().is_empty());

        svc.set_enabled(true);
        assert_eq!(svc.mode(), HermesAccessMode::Full, "AION_HERMES_MODE applies again");
        assert!(svc.guard_read().is_ok());
        assert!(svc.tracks_activity());
        svc.sink
            .emit(HERMES_AGENTS_CHANGED_EVENT, json!({"profile": "default"}));
        assert_eq!(recorder.names(), vec![HERMES_AGENTS_CHANGED_EVENT.to_string()]);

        // Read-only stays read-only when switched on.
        let ro = Arc::new(service(HermesAccessMode::ReadOnly, None));
        ro.set_enabled(false);
        ro.set_enabled(true);
        assert!(matches!(ro.guard_write("u"), Err(HermesError::ReadOnly)));
    }

    #[tokio::test]
    async fn switching_off_stops_the_tracker_task_and_drops_links() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join(".hermes");
        std::fs::create_dir_all(&root).unwrap();
        let svc = Arc::new(service(HermesAccessMode::Full, Some(root)));
        // The tracker task holds one reference to the wake handle.
        let idle = Arc::strong_count(&svc.activity_wake);
        svc.set_enabled(true);
        assert!(svc.tracks_activity());
        assert_eq!(Arc::strong_count(&svc.activity_wake), idle + 1);
        svc.link("default").unwrap();
        assert_eq!(svc.links.lock().unwrap().len(), 1);

        svc.set_enabled(false);
        assert!(!svc.tracks_activity());
        assert!(svc.links.lock().unwrap().is_empty(), "gateway links are dropped");
        let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
        while Arc::strong_count(&svc.activity_wake) > idle {
            assert!(tokio::time::Instant::now() < deadline, "the tracker task did not exit");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }

        // On again: a fresh tracker, exactly one.
        svc.set_enabled(true);
        svc.set_enabled(true);
        assert!(svc.tracks_activity());
        assert_eq!(Arc::strong_count(&svc.activity_wake), idle + 1);
    }

    #[tokio::test]
    async fn a_disconnected_link_never_dials_again() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join(".hermes");
        std::fs::create_dir_all(&root).unwrap();
        let svc = service(HermesAccessMode::Full, Some(root));
        let link = svc.link("default").unwrap();
        link.disconnect().await;
        assert!(matches!(link.connection().await, Err(HermesError::Disabled)));
    }

    #[tokio::test]
    async fn status_reports_off_mode_without_probing() {
        let svc = service(HermesAccessMode::Off, None);
        let status = svc.status().await;
        assert_eq!(status.mode, HermesAccessMode::Off);
        assert!(status.agents.is_empty());
    }
}
