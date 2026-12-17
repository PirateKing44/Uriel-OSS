//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/session-query/session-log-export/src/markdown.ts`.
//!
//! Pure Markdown rendering of one conversation. The rules are DeepSeek's: user
//! messages are block quotes; a turn's commentary and tool activity collapse into
//! one `<details>` section before the final reply; reasoning, system records and
//! runtime records are omitted; code fences grow past backtick runs in tool
//! output; an unfinished fence is closed so it cannot swallow what follows; and
//! wrapper tags in commentary are escaped outside code. DeepSeek renders its own
//! session event log; here the input is [`Turn`]s built from Uriel's stored
//! messages (`convert.rs`).

use regex::Regex;
use std::sync::LazyLock;

/// Heading used when the conversation has no name.
const UNTITLED_TITLE: &str = "Untitled conversation";

/// One file or image attached to a user message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attachment {
    /// Path as written in the message.
    pub path: String,
    pub name: String,
    pub is_image: bool,
    pub bytes: Option<u64>,
    /// Archive-relative link, set when the file is packed into a ZIP.
    pub href: Option<String>,
}

/// Outcome of one tool call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolResult {
    pub text: String,
    pub is_error: bool,
    pub reason: Option<String>,
}

/// One tool call with its (possibly missing) result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolEntry {
    pub name: String,
    /// Raw arguments text; JSON is pretty-printed, anything else is fenced as text.
    pub arguments: String,
    pub result: Option<ToolResult>,
}

/// One visible item of a turn, in stored order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Segment {
    User { text: String, attachments: Vec<Attachment> },
    Assistant { text: String },
    Tool(ToolEntry),
}

/// A user request and everything the agent did until the next one.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Turn {
    pub segments: Vec<Segment>,
}

/// Render a conversation as Markdown ending in exactly one newline; an empty
/// conversation yields only the heading.
pub fn format_markdown(title: &str, turns: &[Turn]) -> String {
    let mut sections = vec![format!("# {}", normalized_title(title))];
    for turn in turns {
        let final_index = final_reply_index(&turn.segments);
        let end = final_index.unwrap_or(turn.segments.len());
        let mut pending: Vec<&Segment> = Vec::new();
        for segment in &turn.segments[..end] {
            if let Segment::User { text, attachments } = segment {
                if !pending.is_empty() {
                    sections.push(collapsible_section(&pending));
                    pending.clear();
                }
                sections.push(quote(&visible_user_text(text, attachments)));
            } else {
                pending.push(segment);
            }
        }
        if !pending.is_empty() {
            sections.push(collapsible_section(&pending));
        }
        if let Some(index) = final_index
            && let Segment::Assistant { text } = &turn.segments[index]
        {
            let final_text = close_unfinished_fence(&trim_blank_edge_lines(text));
            if !final_text.is_empty() {
                sections.push(final_text);
            }
        }
    }
    format!("{}\n", sections.join("\n\n").trim_end())
}

fn normalized_title(title: &str) -> String {
    let line = title.replace("\r\n", " ").replace(['\r', '\n'], " ");
    let line = line.trim();
    if line.is_empty() {
        UNTITLED_TITLE.to_owned()
    } else {
        line.to_owned()
    }
}

fn final_reply_index(segments: &[Segment]) -> Option<usize> {
    let index = segments.len().checked_sub(1)?;
    matches!(segments[index], Segment::Assistant { .. }).then_some(index)
}

fn collapsible_section(entries: &[&Segment]) -> String {
    let summary = if entries.len() == 1 {
        "1 previous message".to_owned()
    } else {
        format!("{} previous messages", entries.len())
    };
    let body = entries.iter().map(|e| render_entry(e)).collect::<Vec<_>>().join("\n\n");
    format!("<details><summary>{summary}</summary>\n\n{body}\n\n</details>")
}

fn render_entry(entry: &Segment) -> String {
    match entry {
        Segment::Assistant { text } => {
            let text = escape_wrapper_tags_outside_fences(&close_unfinished_fence(&trim_blank_edge_lines(text)));
            format!("**Assistant**\n\n{text}")
        }
        Segment::Tool(tool) => render_tool(tool),
        // Users are routed to `quote` by the caller.
        Segment::User { text, attachments } => quote(&visible_user_text(text, attachments)),
    }
}

fn render_tool(tool: &ToolEntry) -> String {
    let heading = format!("**Tool: `{}`**", escape_wrapper_tags(&tool.name));
    let arguments = if tool.arguments.is_empty() {
        "(no arguments)".to_owned()
    } else {
        match json_arguments(&tool.arguments) {
            Some(pretty) => fenced(&pretty, "json", true),
            None => fenced(&tool.arguments, "text", true),
        }
    };
    let (result_heading, result_body) = match &tool.result {
        None => ("**Result**", "(no result recorded)".to_owned()),
        Some(result) => {
            let heading = if result.is_error {
                "**Result (error)**"
            } else {
                "**Result**"
            };
            let body = match result.reason.as_deref() {
                Some(reason) if !reason.is_empty() => {
                    let mut body = format!("Error: {}", escape_wrapper_tags(reason));
                    if !result.text.is_empty() {
                        body.push_str("\n\n");
                        body.push_str(&fenced(&result.text, "", true));
                    }
                    body
                }
                _ if result.text.is_empty() => "(no output)".to_owned(),
                _ => fenced(&result.text, "", true),
            };
            (heading, body)
        }
    };
    format!("{heading}\n\n{arguments}\n\n{result_heading}\n\n{result_body}")
}

/// The user's text followed by one label per attachment, separated by blank lines.
fn visible_user_text(text: &str, attachments: &[Attachment]) -> String {
    let mut parts: Vec<String> = Vec::new();
    if !text.is_empty() {
        parts.push(text.to_owned());
    }
    parts.extend(attachments.iter().map(attachment_label));
    parts.join("\n\n")
}

fn attachment_label(attachment: &Attachment) -> String {
    let kind = if attachment.is_image { "Image" } else { "File" };
    let size = attachment.bytes.map(|b| format!(" ({b} bytes)")).unwrap_or_default();
    let label = format!("[{kind}: {}{size}]", label_name(&attachment.name));
    match &attachment.href {
        Some(href) => format!("{label}({})", href.replace(' ', "%20").replace(')', "%29")),
        None => label,
    }
}

fn label_name(name: &str) -> String {
    let collapsed = name
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .replace(']', "\\]");
    let collapsed = collapsed.trim();
    if collapsed.is_empty() {
        "attachment".to_owned()
    } else {
        collapsed.to_owned()
    }
}

fn quote(text: &str) -> String {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    let normalized = normalized.trim_end_matches('\n');
    normalized
        .split('\n')
        .map(|line| {
            if line.is_empty() {
                ">".to_owned()
            } else {
                format!("> {line}")
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn json_arguments(arguments: &str) -> Option<String> {
    let parsed: serde_json::Value = serde_json::from_str(arguments).ok()?;
    serde_json::to_string_pretty(&parsed).ok()
}

/// A fenced code block whose fence is longer than any backtick run inside.
pub fn fenced(text: &str, language: &str, trim_trailing: bool) -> String {
    let content = if trim_trailing {
        text.trim_end_matches('\n')
    } else {
        text
    };
    let mut longest = 0usize;
    let mut run = 0usize;
    for ch in content.chars() {
        if ch == '`' {
            run += 1;
            longest = longest.max(run);
        } else {
            run = 0;
        }
    }
    let fence = "`".repeat(3.max(longest + 1));
    format!("{fence}{language}\n{content}\n{fence}")
}

// Remove only blank edge lines, preserving the first and last content line's
// indentation and interior blank lines.
fn trim_blank_edge_lines(text: &str) -> String {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<&str> = normalized.split('\n').collect();
    let mut start = 0;
    let mut end = lines.len();
    while start < end && lines[start].trim().is_empty() {
        start += 1;
    }
    while end > start && lines[end - 1].trim().is_empty() {
        end -= 1;
    }
    lines[start..end].join("\n")
}

#[derive(Clone, Copy)]
struct Fence {
    character: char,
    length: usize,
}

struct ScannedLine<'a> {
    text: &'a str,
    code: bool,
}

struct MarkdownScan<'a> {
    lines: Vec<ScannedLine<'a>>,
    open_fence: Option<Fence>,
}

static OPENING_FENCE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^ {0,3}(`{3,}|~{3,})(.*)$").unwrap());
static INDENTED: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(?: {4}|\t)").unwrap());
static WRAPPER_TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<(/?(?:details|summary))([\s/>])").unwrap());

// Scan fenced and indented code once so wrapper escaping and unfinished-fence
// closure agree on what is code. A narrow Markdown block heuristic, not a parser.
fn scan_markdown(markdown: &str) -> MarkdownScan<'_> {
    let mut lines = Vec::new();
    let mut fence: Option<Fence> = None;
    let mut indented = false;
    for line in markdown.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        if let Some(open) = fence {
            lines.push(ScannedLine { text: line, code: true });
            if closes_fence(line, open) {
                fence = None;
            }
            continue;
        }
        if let Some(opening) = opening_fence(line) {
            fence = Some(opening);
            indented = false;
            lines.push(ScannedLine { text: line, code: true });
            continue;
        }
        if INDENTED.is_match(line) {
            indented = true;
            lines.push(ScannedLine { text: line, code: true });
            continue;
        }
        lines.push(ScannedLine {
            text: line,
            code: indented && line.trim().is_empty(),
        });
        if !line.trim().is_empty() {
            indented = false;
        }
    }
    MarkdownScan {
        lines,
        open_fence: fence,
    }
}

fn opening_fence(line: &str) -> Option<Fence> {
    let captures = OPENING_FENCE.captures(line)?;
    let marker = captures.get(1)?.as_str();
    let info = captures.get(2)?.as_str();
    if marker.starts_with('`') && info.contains('`') {
        return None;
    }
    Some(Fence {
        character: marker.chars().next()?,
        length: marker.len(),
    })
}

fn closes_fence(line: &str, fence: Fence) -> bool {
    let trimmed = line.trim_start_matches(' ');
    if line.len() - trimmed.len() > 3 {
        return false;
    }
    let run = trimmed.chars().take_while(|c| *c == fence.character).count();
    run >= fence.length && trimmed[run..].trim().is_empty()
}

// Close an assistant message that ended inside a code fence so the next
// message or generated details closer cannot be swallowed by that block.
fn close_unfinished_fence(markdown: &str) -> String {
    let scan = scan_markdown(markdown);
    match scan.open_fence {
        None => markdown.to_owned(),
        Some(fence) => {
            let content = markdown.trim_end_matches('\n');
            format!("{content}\n{}", fence.character.to_string().repeat(fence.length))
        }
    }
}

// Arbitrary commentary inside a generated details section must not close the
// wrapper. Fenced and indented code keep their exact text.
fn escape_wrapper_tags_outside_fences(markdown: &str) -> String {
    scan_markdown(markdown)
        .lines
        .iter()
        .map(|line| {
            if line.code {
                line.text.to_owned()
            } else {
                escape_wrapper_tags(line.text)
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn escape_wrapper_tags(text: &str) -> String {
    WRAPPER_TAG.replace_all(text, "&lt;$1$2").into_owned()
}
