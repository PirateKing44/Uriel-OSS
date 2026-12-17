//! Builds export [`Turn`]s from Uriel's stored message rows.
//!
//! Uriel stores UI-shaped rows (`text`, `tool_call`, `tool_group`, `acp_tool_call`,
//! `thinking`, ...), not DeepSeek's event log, so this is Uriel's own mapping onto
//! the segment model that `markdown.rs` renders:
//!
//! - `text` on the right is the user; on the left it is the assistant.
//! - `tool_call`, `tool_group` entries and `acp_tool_call` become tool entries.
//! - `thinking`, `tips`, `agent_status`, `permission`, `plan`, `available_commands`,
//!   `skill_suggest`, `cron_trigger` and hidden rows are omitted, like DeepSeek's
//!   reasoning and runtime records.
//! - A turn begins at a user message that follows an assistant reply. A user
//!   message that follows tool activity is steering and stays in its turn.

use aionui_db::models::MessageRow;
use serde_json::Value;

use super::markdown::{Attachment, Segment, ToolEntry, ToolResult, Turn};

const FILES_MARKER: &str = "[[AION_FILES]]";
const IMAGE_EXTENSIONS: &[&str] = &["png", "jpg", "jpeg", "gif", "webp", "bmp", "svg", "heic", "tiff"];

/// Turns for `rows`, which must be in display order.
pub fn turns_from_rows(rows: &[MessageRow]) -> Vec<Turn> {
    let mut turns: Vec<Turn> = Vec::new();
    for row in rows.iter().filter(|row| !row.hidden) {
        let content: Value = serde_json::from_str(&row.content).unwrap_or(Value::Null);
        match row.r#type.as_str() {
            "text" => push_text(&mut turns, row.position.as_deref(), &content),
            "tool_call" => {
                if let Some(entry) = tool_call_entry(&content) {
                    push_segment(&mut turns, Segment::Tool(entry));
                }
            }
            "tool_group" => {
                for entry in tool_group_entries(&content) {
                    push_segment(&mut turns, Segment::Tool(entry));
                }
            }
            "acp_tool_call" => {
                if let Some(entry) = acp_tool_entry(&content) {
                    push_segment(&mut turns, Segment::Tool(entry));
                }
            }
            _ => {}
        }
    }
    turns.retain(|turn| !turn.segments.is_empty());
    turns
}

fn push_segment(turns: &mut Vec<Turn>, segment: Segment) {
    if turns.is_empty() {
        turns.push(Turn::default());
    }
    if let Some(turn) = turns.last_mut() {
        turn.segments.push(segment);
    }
}

fn push_text(turns: &mut Vec<Turn>, position: Option<&str>, content: &Value) {
    let Some(text) = content.get("content").and_then(Value::as_str) else {
        return;
    };
    if position == Some("right") {
        let (text, attachments) = split_files_marker(text);
        if text.trim().is_empty() && attachments.is_empty() {
            return;
        }
        let after_reply = turns
            .last()
            .and_then(|turn| turn.segments.last())
            .is_some_and(|segment| matches!(segment, Segment::Assistant { .. }));
        if after_reply {
            turns.push(Turn::default());
        }
        push_segment(turns, Segment::User { text, attachments });
    } else if trim_is_visible(text) {
        push_segment(turns, Segment::Assistant { text: text.to_owned() });
    }
}

fn trim_is_visible(text: &str) -> bool {
    !text.trim().is_empty()
}

fn is_image(name: &str) -> bool {
    name.rsplit_once('.')
        .is_some_and(|(_, ext)| IMAGE_EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str()))
}

fn file_name(path: &str) -> String {
    path.rsplit(['/', '\\']).next().unwrap_or(path).to_owned()
}

fn looks_like_local_path(path: &str) -> bool {
    let path = path.trim();
    if path.is_empty() || path.contains("://") {
        return false;
    }
    let starts_markdown = path.starts_with(['#', '>', '|'])
        || path.starts_with("```")
        || path.starts_with("~~~")
        || path.starts_with("- ")
        || path.starts_with("* ")
        || path.starts_with("+ ");
    if starts_markdown {
        return false;
    }
    let bytes = path.as_bytes();
    path.starts_with('/')
        || path.starts_with("\\\\")
        || (bytes.len() > 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && matches!(bytes[2], b'/' | b'\\'))
        || path.contains('/')
        || path.contains('\\')
        || path
            .rsplit_once('.')
            .is_some_and(|(stem, ext)| !stem.is_empty() && !ext.is_empty())
}

/// Split a user message into its text and the paths of the `[[AION_FILES]]` block.
/// Every non-empty line after the last marker must be a path, otherwise the message
/// is left whole (a message that merely mentions the marker keeps its tail).
pub fn split_files_marker(content: &str) -> (String, Vec<Attachment>) {
    let lines: Vec<&str> = content.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l)).collect();
    let Some(marker) = lines.iter().rposition(|line| line.trim() == FILES_MARKER) else {
        return (content.to_owned(), Vec::new());
    };
    let block_end = lines[marker + 1..]
        .iter()
        .position(|line| line.trim().starts_with("[["))
        .map_or(lines.len(), |offset| marker + 1 + offset);
    let paths: Vec<&str> = lines[marker + 1..block_end]
        .iter()
        .map(|line| line.trim())
        .filter(|line| !line.is_empty())
        .collect();
    if paths.is_empty() || paths.iter().any(|path| !looks_like_local_path(path)) {
        return (content.to_owned(), Vec::new());
    }
    let before = lines[..marker].join("\n");
    let after = &lines[block_end..];
    let text = if after.is_empty() {
        before.trim_end().to_owned()
    } else {
        let mut all: Vec<&str> = lines[..marker].to_vec();
        all.extend_from_slice(after);
        all.join("\n").trim().to_owned()
    };
    let attachments = paths
        .into_iter()
        .map(|path| {
            let name = file_name(path);
            Attachment {
                path: path.to_owned(),
                is_image: is_image(&name),
                name,
                bytes: None,
                href: None,
            }
        })
        .collect();
    (text, attachments)
}

fn json_text(value: Option<&Value>) -> String {
    match value {
        None | Some(Value::Null) => String::new(),
        Some(Value::Object(map)) if map.is_empty() => String::new(),
        Some(Value::String(s)) => s.clone(),
        Some(other) => other.to_string(),
    }
}

fn tool_call_entry(content: &Value) -> Option<ToolEntry> {
    let name = content
        .get("name")
        .and_then(Value::as_str)
        .filter(|n| !n.is_empty())
        .unwrap_or("unknown");
    let arguments = json_text(content.get("args").or_else(|| content.get("input")));
    let error = content.get("error").and_then(Value::as_str).filter(|e| !e.is_empty());
    let output = content.get("output").and_then(Value::as_str);
    let status = content.get("status").and_then(Value::as_str);
    let result = if error.is_some() || output.is_some() || status == Some("completed") || status == Some("error") {
        Some(ToolResult {
            text: output.unwrap_or_default().to_owned(),
            is_error: error.is_some() || status == Some("error"),
            reason: error.map(str::to_owned),
        })
    } else {
        None
    };
    Some(ToolEntry {
        name: name.to_owned(),
        arguments,
        result,
    })
}

fn tool_group_entries(content: &Value) -> Vec<ToolEntry> {
    let Some(items) = content.as_array() else {
        return Vec::new();
    };
    items
        .iter()
        .map(|item| {
            let name = item
                .get("name")
                .and_then(Value::as_str)
                .filter(|n| !n.is_empty())
                .unwrap_or("unknown");
            let arguments = item
                .get("description")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
            let status = item.get("status").and_then(Value::as_str).unwrap_or_default();
            let display = item.get("result_display");
            let text = match display {
                Some(Value::String(s)) => s.clone(),
                Some(Value::Object(map)) => {
                    if let Some(diff) = map.get("file_diff").and_then(Value::as_str) {
                        let file = map.get("file_name").and_then(Value::as_str).unwrap_or_default();
                        format!("{file}\n{diff}")
                    } else if let Some(path) = map.get("relative_path").and_then(Value::as_str) {
                        format!("[Image: {path}]")
                    } else {
                        String::new()
                    }
                }
                _ => String::new(),
            };
            let finished = matches!(status, "Success" | "Error" | "Canceled");
            let result = (finished || !text.is_empty()).then(|| ToolResult {
                text,
                is_error: status == "Error",
                reason: (status == "Canceled").then(|| "Canceled".to_owned()),
            });
            ToolEntry {
                name: name.to_owned(),
                arguments,
                result,
            }
        })
        .collect()
}

fn acp_tool_entry(content: &Value) -> Option<ToolEntry> {
    let update = content.get("update")?;
    let name = update
        .get("title")
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty())
        .or_else(|| update.get("kind").and_then(Value::as_str))
        .unwrap_or("unknown");
    let arguments = json_text(update.get("rawInput"));
    let status = update.get("status").and_then(Value::as_str).unwrap_or_default();
    let mut parts: Vec<String> = Vec::new();
    for item in update.get("content").and_then(Value::as_array).into_iter().flatten() {
        match item.get("type").and_then(Value::as_str) {
            Some("content") => {
                if let Some(text) = item.pointer("/content/text").and_then(Value::as_str) {
                    parts.push(text.to_owned());
                }
            }
            Some("diff") => {
                let path = item.get("path").and_then(Value::as_str).unwrap_or_default();
                let new_text = item.get("new_text").and_then(Value::as_str).unwrap_or_default();
                parts.push(format!("{path}\n{new_text}"));
            }
            _ => {}
        }
    }
    let finished = matches!(status, "completed" | "failed");
    let text = parts.join("\n");
    let result = (finished || !text.is_empty()).then(|| ToolResult {
        text,
        is_error: status == "failed",
        reason: None,
    });
    Some(ToolEntry {
        name: name.to_owned(),
        arguments,
        result,
    })
}
