//! Parse a Claude Code or Codex transcript into the messages Uriel imports.
//!
//! Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/project/AgentSessionScanner.ts` (`parseAgentSessionTranscript`,
//! `parseAgentSessionRecords`, `foldClaudeFields`, `deriveTitle`,
//! `parseCodexThreadNames`) and its tests in `AgentSessionScanner.test.ts`.
//!
//! Differences from upstream: Pi handling is removed; records are read as
//! loose JSON, so a field of the wrong type is ignored instead of dropping the
//! whole record; rewound Codex rollouts (`history_base`) import on their own.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::LazyLock;

use regex::Regex;
use serde_json::Value;

/// Messages kept per imported conversation (the first user prompt plus newest).
pub const MAX_IMPORTED_MESSAGES: usize = 200;
/// Records read from one transcript; longer ones are skipped.
pub const MAX_IMPORT_RECORDS: usize = 100_000;

/// Which agent CLI wrote a transcript.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum AgentSource {
    Claude,
    Codex,
}

impl AgentSource {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Claude => "claude",
            Self::Codex => "codex",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MessageRole {
    User,
    Assistant,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ThreadMessage {
    pub role: MessageRole,
    pub text: String,
    pub created_at_ms: i64,
}

/// A transcript reduced to what an imported conversation needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentThread {
    pub source: AgentSource,
    /// Claude session UUID, or Codex thread id from `session_meta`. This is the
    /// resume cursor.
    pub session_id: String,
    pub title: String,
    pub model: Option<String>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub messages: Vec<ThreadMessage>,
    /// Conversation messages dropped to stay within [`MAX_IMPORTED_MESSAGES`].
    pub omitted_message_count: usize,
}

pub struct TranscriptInput<'a> {
    pub source: AgentSource,
    /// Used when a Claude transcript carries no session id: the file stem.
    pub fallback_session_id: &'a str,
    pub last_active_ms: i64,
    pub contents: &'a str,
}

fn str_field<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value.get(key)?.as_str()
}

fn bool_field(value: &Value, key: &str) -> bool {
    value.get(key).and_then(Value::as_bool) == Some(true)
}

fn is_text_block(block: &Value) -> bool {
    matches!(str_field(block, "type"), Some("text" | "input_text" | "output_text"))
}

/// Text blocks joined by newlines; a plain string is trimmed.
fn extract_text(content: Option<&Value>) -> String {
    match content {
        Some(Value::String(text)) => text.trim().to_owned(),
        Some(Value::Array(blocks)) => blocks
            .iter()
            .filter(|block| is_text_block(block))
            .filter_map(|block| str_field(block, "text"))
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

fn normalize_timestamp(value: Option<&str>, fallback_ms: i64) -> i64 {
    value
        .and_then(|text| chrono::DateTime::parse_from_rfc3339(text).ok())
        .map_or(fallback_ms, |parsed| parsed.timestamp_millis())
}

fn codex_turn_id(metadata: Option<&Value>) -> Option<String> {
    let turn_id = metadata?.as_object()?.get("turn_id")?.as_str()?;
    (!turn_id.trim().is_empty()).then(|| turn_id.to_owned())
}

/// Sidechain, meta and compaction records are Claude bookkeeping, not chat.
fn is_hidden_claude_record(record: &Value) -> bool {
    bool_field(record, "isSidechain") || bool_field(record, "isMeta") || bool_field(record, "isCompactSummary")
}

#[derive(Default)]
struct ClaudeFields {
    session_id: Option<String>,
    title: Option<String>,
    custom_title: Option<String>,
    model: Option<String>,
}

/// Claude repeats session fields on records that need not be retained.
fn fold_claude_fields(mut fields: ClaudeFields, record: &Value) -> ClaudeFields {
    if is_hidden_claude_record(record) {
        return fields;
    }
    let non_empty = |key: &str| str_field(record, key).map(str::trim).filter(|text| !text.is_empty());
    if let Some(model) = record
        .get("message")
        .and_then(|message| str_field(message, "model"))
        .map(str::trim)
        // Claude's sentinel for local error responses is not a selectable model.
        .filter(|model| !model.is_empty() && *model != "<synthetic>")
    {
        fields.model = Some(model.to_owned());
    }
    if let Some(id) = non_empty("sessionId") {
        fields.session_id = Some(id.to_owned());
    }
    if let Some(title) = non_empty("aiTitle") {
        fields.title = Some(title.to_owned());
    }
    // Claude flushes the AI title after the user's rename; an empty rename clears it.
    if str_field(record, "customTitle").is_some() {
        fields.custom_title = non_empty("customTitle").map(str::to_owned);
    }
    fields
}

/// Codex records setup context as user text ahead of the real request; skip
/// these leading blocks when deriving a title (imported messages keep them).
fn strip_codex_title_preamble(text: &str) -> &str {
    static BLOCK: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r"^(?:\s*(?:<(?:recommended_plugins|environment_context|user_instructions|INSTRUCTIONS|in-app-browser-context)(?:\s[^>]*)?>[\s\S]*?</(?:recommended_plugins|environment_context|user_instructions|INSTRUCTIONS|in-app-browser-context)>|# AGENTS\.md instructions\b[^\n]*|## My request for Codex:))+",
        )
        .expect("static regex")
    });
    // The upstream pattern pairs open and close tags with a back-reference the
    // regex crate lacks; names are distinct enough that any pair of these
    // names closing the block is equivalent for real transcripts.
    BLOCK.find(text).map_or(text, |matched| &text[matched.end()..])
}

fn derive_title(source: AgentSource, text: &str) -> Option<String> {
    let request = if source == AgentSource::Codex {
        strip_codex_title_preamble(text)
    } else {
        text
    };
    let first = request.trim().split('\n').next().unwrap_or_default();
    let title: String = first.chars().take(100).collect();
    let title = title.trim();
    (!title.is_empty()).then(|| title.to_owned())
}

/// `thread_name` per Codex thread id from `session_index.jsonl`; like Codex,
/// the newest nonempty name wins.
pub fn parse_codex_thread_names(contents: &str) -> HashMap<String, String> {
    let mut names = HashMap::new();
    for line in contents.lines() {
        let Ok(entry) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        let (Some(id), Some(name)) = (str_field(&entry, "id"), str_field(&entry, "thread_name")) else {
            continue;
        };
        let name = name.trim();
        if !name.is_empty() {
            names.insert(id.to_owned(), name.to_owned());
        }
    }
    names
}

#[derive(Clone)]
struct Retained {
    seq: usize,
    message: ThreadMessage,
    codex_response_user: bool,
}

/// Parse a whole transcript. `None` when it has too many records, no visible
/// user message, or no resumable session id.
pub fn parse_transcript(input: &TranscriptInput<'_>) -> Option<AgentThread> {
    let contents = input.contents.strip_suffix('\n').unwrap_or(input.contents);
    let lines: Vec<&str> = contents.split('\n').take(MAX_IMPORT_RECORDS + 1).collect();
    if lines.len() > MAX_IMPORT_RECORDS {
        return None;
    }
    let records: Vec<Value> = lines
        .iter()
        .filter_map(|line| serde_json::from_str::<Value>(line).ok())
        .filter(Value::is_object)
        .collect();
    let claude_fields = if input.source == AgentSource::Claude {
        records.iter().fold(ClaudeFields::default(), fold_claude_fields)
    } else {
        ClaudeFields::default()
    };
    parse_records(input, &records, claude_fields)
}

/// Response copies of user prompts that Codex also reports as an event, found
/// per turn: both carry the same text inside one turn id.
fn canonical_codex_response_users(records: &[Value]) -> HashSet<usize> {
    let mut canonical_indices = HashSet::new();
    let mut canonical_texts: HashSet<String> = HashSet::new();
    let mut response_users: Vec<(usize, String, String)> = Vec::new();
    let mut finish_turn = |texts: &mut HashSet<String>, users: &mut Vec<(usize, String, String)>| {
        let canonical_turns: HashSet<&str> = users
            .iter()
            .filter(|(_, _, text)| texts.contains(text))
            .map(|(_, turn, _)| turn.as_str())
            .collect();
        for (index, turn, _) in users.iter() {
            if canonical_turns.contains(turn.as_str()) {
                canonical_indices.insert(*index);
            }
        }
        texts.clear();
        users.clear();
    };
    for (index, record) in records.iter().enumerate() {
        let kind = str_field(record, "type");
        let payload = record.get("payload");
        let payload_type = payload.and_then(|payload| str_field(payload, "type"));
        let role = payload.and_then(|payload| str_field(payload, "role"));
        if kind == Some("response_item") && payload_type == Some("message") && role == Some("assistant") {
            finish_turn(&mut canonical_texts, &mut response_users);
            continue;
        }
        if kind == Some("event_msg") && payload_type == Some("user_message") {
            let text = payload
                .and_then(|payload| str_field(payload, "message"))
                .map_or("", str::trim);
            if !text.is_empty() {
                canonical_texts.insert(text.to_owned());
            }
            continue;
        }
        if kind == Some("response_item") && payload_type == Some("message") && role == Some("user") {
            let payload = payload.expect("checked above");
            let turn_id = codex_turn_id(payload.get("internal_chat_message_metadata_passthrough"));
            let text = extract_text(payload.get("content"));
            if let Some(turn_id) = turn_id
                && !text.is_empty()
            {
                response_users.push((index, turn_id, text));
            }
        }
    }
    finish_turn(&mut canonical_texts, &mut response_users);
    canonical_indices
}

fn parse_records(input: &TranscriptInput<'_>, records: &[Value], claude: ClaudeFields) -> Option<AgentThread> {
    let fallback = input.last_active_ms;
    // Claude filenames are session ids. Codex rollout filenames carry extra
    // timestamp text, so only `session_meta` can provide a resumable id.
    let mut session_id = match input.source {
        AgentSource::Codex => String::new(),
        AgentSource::Claude => claude
            .session_id
            .clone()
            .unwrap_or_else(|| input.fallback_session_id.to_owned()),
    };
    let mut model = claude.model.clone();
    let mut derived_title: Option<String> = None;
    let mut has_codex_session_id = false;
    let mut messages: VecDeque<Retained> = VecDeque::new();
    let mut first_user: Option<Retained> = None;
    let mut conversation_message_count: usize = 0;
    let mut next_seq = 0usize;
    let canonical_response_users = if input.source == AgentSource::Codex {
        canonical_codex_response_users(records)
    } else {
        HashSet::new()
    };

    let mut retain = |message: ThreadMessage,
                      codex_response_user: bool,
                      messages: &mut VecDeque<Retained>,
                      first_user: &mut Option<Retained>,
                      derived_title: &mut Option<String>,
                      count: &mut usize| {
        let retained = Retained {
            seq: next_seq,
            message,
            codex_response_user,
        };
        next_seq += 1;
        if retained.message.role == MessageRole::User {
            if first_user.is_none() {
                *first_user = Some(retained.clone());
            }
            if derived_title.is_none() {
                *derived_title = derive_title(input.source, &retained.message.text);
            }
        }
        *count += 1;
        messages.push_back(retained);
        if messages.len() > MAX_IMPORTED_MESSAGES {
            messages.pop_front();
        }
    };

    for (record_index, record) in records.iter().enumerate() {
        let kind = str_field(record, "type");
        let timestamp = str_field(record, "timestamp");
        if input.source == AgentSource::Claude {
            if is_hidden_claude_record(record) {
                continue;
            }
            let role = match kind {
                Some("user") => MessageRole::User,
                Some("assistant") => MessageRole::Assistant,
                _ => continue,
            };
            let text = extract_text(record.get("message").and_then(|message| message.get("content")));
            if text.is_empty() {
                continue;
            }
            let created_at_ms = normalize_timestamp(timestamp, fallback);
            retain(
                ThreadMessage {
                    role,
                    text,
                    created_at_ms,
                },
                false,
                &mut messages,
                &mut first_user,
                &mut derived_title,
                &mut conversation_message_count,
            );
            continue;
        }

        let payload = record.get("payload");
        let payload_type = payload.and_then(|payload| str_field(payload, "type"));
        if kind == Some("session_meta") {
            let id = payload
                .and_then(|payload| str_field(payload, "id"))
                .map(str::trim)
                .filter(|id| !id.is_empty())
                .or_else(|| {
                    payload
                        .and_then(|payload| str_field(payload, "session_id"))
                        .map(str::trim)
                        .filter(|id| !id.is_empty())
                });
            // A fork copies its ancestors' metadata after its own; the first wins.
            if !has_codex_session_id && let Some(id) = id {
                session_id = id.to_owned();
                has_codex_session_id = true;
            }
            continue;
        }
        if kind == Some("turn_context")
            && let Some(name) = payload
                .and_then(|payload| str_field(payload, "model"))
                .map(str::trim)
                .filter(|name| !name.is_empty())
        {
            model = Some(name.to_owned());
            continue;
        }
        if kind == Some("event_msg") && payload_type == Some("user_message") {
            let text = payload
                .and_then(|payload| str_field(payload, "message"))
                .unwrap_or_default();
            if text.trim().is_empty() {
                continue;
            }
            // Codex can duplicate prompts across formats; remove only matching
            // response copies from the current turn.
            for index in (0..messages.len()).rev() {
                if messages[index].message.role == MessageRole::Assistant {
                    break;
                }
                if messages[index].codex_response_user && messages[index].message.text.trim() == text.trim() {
                    if first_user
                        .as_ref()
                        .is_some_and(|first| first.seq == messages[index].seq)
                    {
                        first_user = None;
                    }
                    messages.remove(index);
                    conversation_message_count -= 1;
                    break;
                }
            }
            let created_at_ms = normalize_timestamp(timestamp, fallback);
            retain(
                ThreadMessage {
                    role: MessageRole::User,
                    text: text.to_owned(),
                    created_at_ms,
                },
                false,
                &mut messages,
                &mut first_user,
                &mut derived_title,
                &mut conversation_message_count,
            );
            continue;
        }
        let role = payload.and_then(|payload| str_field(payload, "role"));
        if kind != Some("response_item")
            || payload_type != Some("message")
            || !matches!(role, Some("user" | "assistant"))
        {
            continue;
        }
        let payload = payload.expect("checked above");
        let text = extract_text(payload.get("content"));
        if text.is_empty() {
            continue;
        }
        let is_user = role == Some("user");
        if is_user && canonical_response_users.contains(&record_index) {
            continue;
        }
        if is_user && has_matching_codex_event_in_turn(&messages, &text) {
            continue;
        }
        let created_at_ms = normalize_timestamp(timestamp, fallback);
        retain(
            ThreadMessage {
                role: if is_user {
                    MessageRole::User
                } else {
                    MessageRole::Assistant
                },
                text,
                created_at_ms,
            },
            is_user,
            &mut messages,
            &mut first_user,
            &mut derived_title,
            &mut conversation_message_count,
        );
    }

    let first_user = first_user?;
    if session_id.trim().is_empty() {
        return None;
    }
    let first_retained = messages.iter().any(|message| message.seq == first_user.seq);
    let mut retained: Vec<ThreadMessage> = messages.into_iter().map(|message| message.message).collect();
    if !first_retained {
        let tail_start = retained.len().saturating_sub(MAX_IMPORTED_MESSAGES - 1);
        retained = std::iter::once(first_user.message)
            .chain(retained.drain(tail_start..))
            .collect();
    }
    let title = claude
        .custom_title
        .or(claude.title)
        .or(derived_title)
        .unwrap_or_else(|| "Imported thread".to_owned());
    Some(AgentThread {
        source: input.source,
        session_id,
        title,
        model,
        created_at_ms: retained.first().map_or(fallback, |message| message.created_at_ms),
        updated_at_ms: fallback,
        omitted_message_count: conversation_message_count - retained.len(),
        messages: retained,
    })
}

/// A response-format copy of a user prompt is dropped when the event copy of
/// the same text is already in the current turn.
fn has_matching_codex_event_in_turn(messages: &VecDeque<Retained>, text: &str) -> bool {
    let comparison = text.trim();
    for message in messages.iter().rev() {
        if message.message.role == MessageRole::Assistant {
            return false;
        }
        if !message.codex_response_user && message.message.text.trim() == comparison {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const LAST_ACTIVE: i64 = 1_787_572_800_000; // 2026-08-24T12:00:00Z

    fn lines(records: &[Value]) -> String {
        records.iter().map(Value::to_string).collect::<Vec<_>>().join("\n")
    }

    fn parse(source: AgentSource, contents: &str) -> Option<AgentThread> {
        parse_transcript(&TranscriptInput {
            source,
            fallback_session_id: "fallback",
            last_active_ms: LAST_ACTIVE,
            contents,
        })
    }

    fn texts(thread: &AgentThread) -> Vec<&str> {
        thread.messages.iter().map(|message| message.text.as_str()).collect()
    }

    fn codex_assistant(text: &str) -> Value {
        json!({"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":text}]}})
    }

    fn codex_event(text: &str) -> Value {
        json!({"type":"event_msg","payload":{"type":"user_message","message":text}})
    }

    fn codex_response_user(text: &str, turn: &str) -> Value {
        json!({"type":"response_item","payload":{"type":"message","role":"user","internal_chat_message_metadata_passthrough":{"turn_id":turn},"content":[{"type":"input_text","text":text}]}})
    }

    fn session_meta(id: &str) -> Value {
        json!({"type":"session_meta","payload":{"id":id}})
    }

    #[test]
    fn keeps_claude_text_and_titles_while_dropping_hidden_malformed_and_tool_records() {
        let contents = [
            "not valid json".to_owned(),
            json!({"type":"ai-title","aiTitle":"Fix authentication"}).to_string(),
            json!({"type":"user","sessionId":"claude-session","isMeta":true,"message":{"role":"user","content":"Injected skill instructions"}}).to_string(),
            json!({"type":"user","sessionId":"claude-session","isCompactSummary":true,"message":{"role":"user","content":"Injected compaction summary"}}).to_string(),
            json!({"type":"user","sessionId":"claude-session","timestamp":"2026-08-24T10:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"Fix authentication"}]}}).to_string(),
            json!({"type":"user","sessionId":"claude-session","message":{"role":"user","content":[{"type":"tool_result","text":"hidden"}]}}).to_string(),
            json!({"type":"assistant","sessionId":"claude-session","isSidechain":true,"message":{"role":"assistant","content":"Sidechain"}}).to_string(),
            json!({"type":"assistant","sessionId":"claude-session","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"text","text":"Updated the login flow"}]}}).to_string(),
            json!({"type":"assistant","sessionId":"claude-session","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"The provider request failed"}]}}).to_string(),
        ]
        .join("\n");
        let thread = parse(AgentSource::Claude, &contents).unwrap();
        assert_eq!(thread.session_id, "claude-session");
        assert_eq!(thread.title, "Fix authentication");
        assert_eq!(thread.model.as_deref(), Some("claude-sonnet-5"));
        assert_eq!(
            texts(&thread),
            [
                "Fix authentication",
                "Updated the login flow",
                "The provider request failed"
            ]
        );
        assert_eq!(thread.messages[0].created_at_ms, 1_787_565_600_000);
    }

    #[test]
    fn claude_custom_title_beats_ai_title_until_cleared() {
        let ai = json!({"type":"ai-title","aiTitle":"Generated title","sessionId":"claude-session"});
        let user = json!({"type":"user","sessionId":"claude-session","message":{"role":"user","content":"<command-name>/effort</command-name>"}});
        let rename = |title: &str| json!({"type":"custom-title","customTitle":title,"sessionId":"claude-session"});
        let renamed = lines(&[user.clone(), rename("Refactor auth module"), ai.clone()]);
        assert_eq!(
            parse(AgentSource::Claude, &renamed).unwrap().title,
            "Refactor auth module"
        );
        let cleared = lines(&[user, rename("Refactor auth module"), ai.clone(), rename(""), ai]);
        assert_eq!(parse(AgentSource::Claude, &cleared).unwrap().title, "Generated title");
    }

    #[test]
    fn claude_without_session_id_uses_the_file_stem_and_titles_from_the_prompt() {
        let contents = json!({"type":"user","message":{"content":"Add a retry\nwith backoff"}}).to_string();
        let thread = parse(AgentSource::Claude, &contents).unwrap();
        assert_eq!(thread.session_id, "fallback");
        assert_eq!(thread.title, "Add a retry");
        assert_eq!(thread.messages[0].created_at_ms, LAST_ACTIVE);
    }

    #[test]
    fn claude_counts_only_omitted_conversation_messages() {
        for (count, omitted) in [(199usize, 0usize), (200, 0), (201, 1), (205, 5)] {
            let mut records: Vec<Value> = (0..count)
                .map(|index| {
                    json!({"type": if index == 0 { "user" } else { "assistant" }, "sessionId":"claude-session", "message":{"content": format!("Message {index}")}})
                })
                .collect();
            records.push(json!({"type":"user","isMeta":true,"message":{"content":"Setup"}}));
            records.push(json!({"type":"assistant","message":{"content":[{"type":"tool_use"}]}}));
            let thread = parse(AgentSource::Claude, &lines(&records)).unwrap();
            assert_eq!(thread.omitted_message_count, omitted, "count {count}");
            assert_eq!(thread.messages.len(), count.min(200));
            assert_eq!(thread.messages[0].text, "Message 0");
            assert_eq!(thread.messages.last().unwrap().text, format!("Message {}", count - 1));
        }
    }

    #[test]
    fn record_limit_is_exact_and_ignores_a_trailing_newline() {
        let record = json!({"type":"user","sessionId":"s","message":{"content":"First prompt"}}).to_string();
        let mut at_limit = vec![record.clone()];
        at_limit.extend(std::iter::repeat_n(String::new(), MAX_IMPORT_RECORDS - 1));
        let contents = format!("{}\n", at_limit.join("\n"));
        assert_eq!(texts(&parse(AgentSource::Claude, &contents).unwrap()), ["First prompt"]);
        at_limit.push("{}".into());
        assert!(parse(AgentSource::Claude, &at_limit.join("\n")).is_none());
    }

    #[test]
    fn codex_drops_injected_instructions_and_keeps_the_visible_user_event() {
        let contents = lines(&[
            session_meta("codex-session"),
            codex_response_user(
                "<user_instructions>\nInternal setup instructions\n</user_instructions>",
                "turn-1",
            ),
            codex_event("Fix the actual bug"),
            codex_response_user("Fix the actual bug", "turn-1"),
            codex_assistant("Fixed"),
        ]);
        let thread = parse(AgentSource::Codex, &contents).unwrap();
        assert_eq!(texts(&thread), ["Fix the actual bug", "Fixed"]);
        assert_eq!(thread.session_id, "codex-session");
    }

    #[test]
    fn codex_keeps_the_canonical_first_prompt_when_the_cap_would_drop_it() {
        for later in [199usize, 200] {
            let canonical = "\n  Keep the canonical prompt  \n";
            let mut records = vec![
                session_meta("codex-session"),
                json!({"type":"event_msg","timestamp":"2026-08-24T10:01:00.000Z","payload":{"type":"user_message","message":canonical}}),
            ];
            records.extend((0..later).map(|index| codex_assistant(&format!("Assistant message {index}"))));
            let thread = parse(AgentSource::Codex, &lines(&records)).unwrap();
            assert_eq!(thread.messages.len(), 200, "later {later}");
            assert_eq!(thread.messages[0].text, canonical);
            assert_eq!(thread.messages[0].created_at_ms, 1_787_565_660_000);
            assert_eq!(thread.omitted_message_count, later + 1 - 200);
            assert_eq!(
                thread.messages.last().unwrap().text,
                format!("Assistant message {}", later - 1)
            );
        }
    }

    #[test]
    fn codex_restores_the_first_prompt_and_keeps_a_later_user_message() {
        let mut records = vec![
            session_meta("codex-session"),
            codex_response_user("Keep the canonical prompt", "turn-1"),
            json!({"type":"event_msg","timestamp":"2026-08-24T10:01:00.000Z","payload":{"type":"user_message","message":"Keep the canonical prompt"}}),
        ];
        records.extend((0..198).map(|index| codex_assistant(&format!("Assistant message {index}"))));
        records.push(codex_event("Keep this later prompt"));
        records.push(codex_assistant("Keep this latest response"));
        let thread = parse(AgentSource::Codex, &lines(&records)).unwrap();
        assert_eq!(thread.omitted_message_count, 1);
        assert_eq!(thread.messages.len(), 200);
        assert_eq!(thread.messages[0].text, "Keep the canonical prompt");
        assert!(texts(&thread).contains(&"Keep this later prompt"));
        assert_eq!(thread.messages.last().unwrap().text, "Keep this latest response");
        assert_eq!(
            texts(&thread)
                .iter()
                .filter(|text| **text == "Keep the canonical prompt")
                .count(),
            1
        );
    }

    #[test]
    fn codex_keeps_mixed_format_response_users_when_turn_ids_repeat_after_an_assistant() {
        let contents = lines(&[
            session_meta("codex-session"),
            codex_response_user("Keep this older prompt", "turn-older"),
            codex_event("Keep this newer prompt"),
            codex_response_user("Keep this newer prompt", "turn-newer"),
            codex_assistant("Ask again when needed"),
            codex_response_user("Keep this newer prompt", "turn-newer"),
        ]);
        let thread = parse(AgentSource::Codex, &contents).unwrap();
        assert_eq!(
            texts(&thread),
            [
                "Keep this older prompt",
                "Keep this newer prompt",
                "Ask again when needed",
                "Keep this newer prompt"
            ]
        );
    }

    #[test]
    fn codex_preserves_response_user_text_when_turn_metadata_is_ambiguous() {
        let contents = lines(&[
            session_meta("codex-session"),
            json!({"type":"response_item","payload":{"type":"message","role":"user","internal_chat_message_metadata_passthrough":["unexpected"],"content":[{"type":"input_text","text":"Keep this legacy prompt"}]}}),
            json!({"type":"response_item","payload":{"type":"message","role":"user","internal_chat_message_metadata_passthrough":{"turn_id":"   "},"content":[{"type":"input_text","text":"Keep this prompt with a blank turn ID"}]}}),
        ]);
        assert_eq!(
            texts(&parse(AgentSource::Codex, &contents).unwrap()),
            ["Keep this legacy prompt", "Keep this prompt with a blank turn ID"]
        );
    }

    #[test]
    fn codex_session_id_comes_from_the_first_session_meta_not_the_filename() {
        let contents = lines(&[
            json!({"type":"session_meta","payload":{"id":"fork-session","forked_from_id":"parent-session"}}),
            session_meta("parent-session"),
            codex_event("Continue in the fork"),
        ]);
        let thread = parse_transcript(&TranscriptInput {
            source: AgentSource::Codex,
            fallback_session_id: "rollout-2026-08-24T12-00-00-not-a-session-id",
            last_active_ms: LAST_ACTIVE,
            contents: &contents,
        })
        .unwrap();
        assert_eq!(thread.session_id, "fork-session");
    }

    #[test]
    fn codex_without_session_meta_is_not_resumable() {
        let contents = lines(&[codex_event("This transcript has no session metadata")]);
        assert!(parse(AgentSource::Codex, &contents).is_none());
    }

    #[test]
    fn transcripts_without_a_visible_user_message_are_skipped() {
        let claude = lines(&[json!({"type":"assistant","message":{"content":"Only the assistant"}})]);
        assert!(parse(AgentSource::Claude, &claude).is_none());
        let codex = lines(&[session_meta("s"), codex_assistant("Only the assistant")]);
        assert!(parse(AgentSource::Codex, &codex).is_none());
    }

    #[test]
    fn codex_titles_skip_injected_setup_blocks_and_model_comes_from_turn_context() {
        let contents = lines(&[
            session_meta("codex-session"),
            json!({"type":"turn_context","payload":{"model":"gpt-5.1-codex"}}),
            codex_event(
                "<environment_context>\n<cwd>/x</cwd>\n</environment_context>\n## My request for Codex:\nRename the module",
            ),
        ]);
        let thread = parse(AgentSource::Codex, &contents).unwrap();
        assert_eq!(thread.title, "Rename the module");
        assert_eq!(thread.model.as_deref(), Some("gpt-5.1-codex"));
    }

    #[test]
    fn codex_thread_names_take_the_newest_nonempty_name() {
        let names = parse_codex_thread_names(
            "{\"id\":\"a\",\"thread_name\":\"Old\"}\nnot json\n{\"id\":\"a\",\"thread_name\":\"New\"}\n{\"id\":\"a\",\"thread_name\":\"  \"}\n{\"id\":\"b\",\"thread_name\":\"Other\"}\n",
        );
        assert_eq!(names.get("a").map(String::as_str), Some("New"));
        assert_eq!(names.get("b").map(String::as_str), Some("Other"));
    }
}
