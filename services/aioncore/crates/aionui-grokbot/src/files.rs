//! Files a bot's thread carries, and how Grok Bot hands their bytes out.
//!
//! Grok Bot keeps no local copy of a thread's files: they live on the bot's cloud
//! box (`/home/box/agent-data/agents/<id>/{attachments,assets}/…`, or the bot's
//! `/workspace`). The app fetches them on demand, and so does Uriel — through the
//! app, never directly. Which bridge call works depends on the file kind, and the
//! kinds below copy Grok Bot's own classifier (verified: the app's
//! `dist/electron-main/main-core.cjs`, `getFilePreviewKind` and
//! `previewKindNeedsBytes`, Grok Bot 1.2.3):
//!
//! - images, video and audio resolve to a `sand-media://` URL the page can load;
//! - pdf, tables, docx, text, json, markdown and html read as bytes (capped at the
//!   app's 25 MiB preview limit);
//! - anything else (zip, binaries) has no bridge that hands bytes out, so it can
//!   only be downloaded inside Grok Bot.

use std::path::{Component, Path};

use serde_json::Value;

/// Grok Bot's `ATTACHMENT_PREVIEW_BYTE_CAP`: the most `readAttachmentBytes` returns.
pub const BYTES_READ_CAP: u64 = 25 * 1024 * 1024;
/// Ceiling for a streamed media download, so one video cannot balloon the host.
pub const MEDIA_READ_CAP: u64 = 200 * 1024 * 1024;
/// Longest source path accepted, as the Hermes media route does.
const MAX_PATH_LEN: usize = 4096;
/// Where a bot's own box keeps what it was sent and what it made.
const BOX_AGENTS_ROOT: &str = "/home/box/agent-data/agents/";
/// The bot's working tree on its box; files it sends to cloud agents live here.
const BOX_WORKSPACE_ROOT: &str = "/workspace/";

/// Grok Bot's preview kinds, one-to-one.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileKind {
    Image,
    Video,
    Audio,
    Pdf,
    Table,
    Json,
    Markdown,
    Html,
    Docx,
    Text,
    Unknown,
}

/// How the host can get a file's bytes out of the app.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReadPath {
    /// `resolveAttachmentMedia` → `sand-media://…`, loaded through the page.
    Media,
    /// `readAttachmentBytes`, capped at [`BYTES_READ_CAP`].
    Bytes,
    /// No bridge hands this kind out.
    None,
}

const IMAGE_EXTS: &[&str] = &[
    "avif", "bmp", "gif", "ico", "jpeg", "jpg", "png", "svg", "webp", "heic", "heif",
];
const VIDEO_EXTS: &[&str] = &["m4v", "mov", "mp4", "ogv", "webm"];
const AUDIO_EXTS: &[&str] = &["aac", "flac", "m4a", "mp3", "oga", "ogg", "opus", "wav", "weba"];
const TABLE_EXTS: &[&str] = &["csv", "tsv", "xlsx", "xls"];
const MARKDOWN_EXTS: &[&str] = &["md", "markdown", "mdx"];
const HTML_EXTS: &[&str] = &["html", "htm"];
/// Grok Bot's plain-text list, verbatim.
const TEXT_EXTS: &[&str] = &[
    "txt",
    "text",
    "log",
    "md",
    "markdown",
    "mdx",
    "rst",
    "adoc",
    "tex",
    "json",
    "jsonc",
    "json5",
    "ndjson",
    "csv",
    "tsv",
    "xml",
    "yaml",
    "yml",
    "toml",
    "ini",
    "cfg",
    "conf",
    "env",
    "properties",
    "plist",
    "gradle",
    "html",
    "htm",
    "css",
    "scss",
    "sass",
    "less",
    "svg",
    "js",
    "jsx",
    "mjs",
    "cjs",
    "ts",
    "tsx",
    "mts",
    "cts",
    "py",
    "pyi",
    "rb",
    "go",
    "rs",
    "java",
    "kt",
    "kts",
    "c",
    "h",
    "cc",
    "cpp",
    "cxx",
    "hpp",
    "hh",
    "cs",
    "php",
    "swift",
    "scala",
    "dart",
    "lua",
    "pl",
    "pm",
    "r",
    "sql",
    "graphql",
    "gql",
    "proto",
    "vue",
    "svelte",
    "astro",
    "sh",
    "bash",
    "zsh",
    "fish",
    "bat",
    "ps1",
    "tf",
    "tfvars",
    "dockerfile",
    "diff",
    "patch",
];

impl FileKind {
    /// Classify by extension, in Grok Bot's order (image before text, so `svg`
    /// is an image).
    pub fn of(path: &str) -> Self {
        let Some(ext) = extension(path) else {
            return Self::Unknown;
        };
        let ext = ext.as_str();
        if IMAGE_EXTS.contains(&ext) {
            Self::Image
        } else if VIDEO_EXTS.contains(&ext) {
            Self::Video
        } else if AUDIO_EXTS.contains(&ext) {
            Self::Audio
        } else if ext == "pdf" {
            Self::Pdf
        } else if TABLE_EXTS.contains(&ext) {
            Self::Table
        } else if ext == "json" {
            Self::Json
        } else if MARKDOWN_EXTS.contains(&ext) {
            Self::Markdown
        } else if HTML_EXTS.contains(&ext) {
            Self::Html
        } else if ext == "docx" {
            Self::Docx
        } else if TEXT_EXTS.contains(&ext) {
            Self::Text
        } else {
            Self::Unknown
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::Video => "video",
            Self::Audio => "audio",
            Self::Pdf => "pdf",
            Self::Table => "table",
            Self::Json => "json",
            Self::Markdown => "markdown",
            Self::Html => "html",
            Self::Docx => "docx",
            Self::Text => "text",
            Self::Unknown => "unknown",
        }
    }

    pub const fn read_path(self) -> ReadPath {
        match self {
            Self::Image | Self::Video | Self::Audio => ReadPath::Media,
            Self::Pdf | Self::Table | Self::Docx | Self::Text | Self::Json | Self::Markdown | Self::Html => {
                ReadPath::Bytes
            }
            Self::Unknown => ReadPath::None,
        }
    }
}

/// One downloadable file on a transcript entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attachment {
    /// Position on its entry; the download route addresses files by it, never by path.
    pub index: u32,
    pub name: String,
    /// The value Grok Bot itself passes to its bridge (`file:///…` or a path).
    pub source: String,
    pub size_bytes: Option<i64>,
    pub kind: FileKind,
}

impl Attachment {
    pub fn downloadable(&self) -> bool {
        self.kind.read_path() != ReadPath::None
    }
}

/// The files Grok Bot offers to download for an entry, exactly as its renderer
/// collects them (verified: `index.eager-app-*.js`, the `user-attachment` /
/// `send-message` attachment branch and the `attachments[]` branch): a user's
/// upload, a bot's attachment message, and files a bot passed to a cloud agent.
/// Remote URLs are links, not files, and are skipped like the app skips them.
pub fn attachments_of(entry: &Value) -> Vec<Attachment> {
    let mut found: Vec<(String, Option<String>, Option<i64>)> = Vec::new();
    match entry.get("kind").and_then(Value::as_str) {
        Some("user-attachment") => {
            if let Some(path) = string(entry.get("file_path")) {
                found.push((path, string(entry.get("file_name")), int(entry.get("byteSize"))));
            }
        }
        Some("send-message") => {
            let message = entry.get("message");
            let is_attachment = message.and_then(|m| m.get("type")).and_then(Value::as_str) == Some("attachment");
            if is_attachment && let Some(url) = string(message.and_then(|m| m.get("url"))) {
                found.push((
                    url,
                    string(message.and_then(|m| m.get("file_name"))),
                    int(message.and_then(|m| m.get("byteSize"))),
                ));
            }
        }
        _ => {}
    }
    for item in entry.get("attachments").and_then(Value::as_array).into_iter().flatten() {
        if let Some(url) = string(item.get("url")) {
            found.push((url, None, int(item.get("byteSize"))));
        }
    }

    found
        .into_iter()
        .filter(|(source, _, _)| source_path(source).is_some())
        .enumerate()
        .map(|(index, (source, name, size_bytes))| {
            let path = source_path(&source).unwrap_or_default();
            Attachment {
                index: index as u32,
                name: name.unwrap_or_else(|| base_name(&path)),
                kind: FileKind::of(&path),
                size_bytes,
                source,
            }
        })
        .collect()
}

/// The box path behind a source: a `file:` URL's decoded path, or a bare absolute
/// path. Remote URLs and anything else are `None`, as in Grok Bot.
pub fn source_path(source: &str) -> Option<String> {
    if let Some(rest) = source.strip_prefix("file://") {
        // `file:///home/…` → `/home/…`; a host part (`file://box/…`) is not ours.
        if !rest.starts_with('/') {
            return None;
        }
        return percent_decode(rest);
    }
    if source.starts_with('/') {
        return Some(source.to_string());
    }
    None
}

/// Why a file reference was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PathRejection {
    Malformed,
    OutsideBox,
}

/// The same shape checks the Hermes media route makes (no NUL, bounded length,
/// absolute, no `..`), plus Grok Bot's own scope: the file must sit in this bot's
/// box data or its workspace. The entry already names the file; this guards
/// against a replica that names something else.
pub fn validate_source(source: &str, agent_id: &str) -> Result<String, PathRejection> {
    if source.contains('\0') || source.len() > MAX_PATH_LEN {
        return Err(PathRejection::Malformed);
    }
    let path = source_path(source).ok_or(PathRejection::Malformed)?;
    if path.contains('\0') || path.len() > MAX_PATH_LEN {
        return Err(PathRejection::Malformed);
    }
    let parsed = Path::new(&path);
    if !parsed.is_absolute()
        || parsed
            .components()
            .any(|component| matches!(component, Component::ParentDir | Component::CurDir))
        || path.split('/').any(|segment| segment == "." || segment == "..")
    {
        return Err(PathRejection::Malformed);
    }
    let own_box = format!("{BOX_AGENTS_ROOT}{agent_id}/");
    let inside = (!agent_id.is_empty() && !agent_id.contains('/') && path.starts_with(&own_box))
        || path.starts_with(BOX_WORKSPACE_ROOT);
    if !inside || path.ends_with('/') {
        return Err(PathRejection::OutsideBox);
    }
    Ok(path)
}

/// Content type to serve a download with. Always sent as an attachment, so this
/// only labels the bytes.
pub fn content_type(path: &str) -> &'static str {
    match extension(path).as_deref() {
        Some("png") => "image/png",
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("mp4" | "m4v") => "video/mp4",
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        Some("mp3") => "audio/mpeg",
        Some("wav") => "audio/wav",
        Some("pdf") => "application/pdf",
        Some("csv") => "text/csv; charset=utf-8",
        Some("json") => "application/json",
        Some("md" | "markdown" | "txt") => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    }
}

/// RFC 3986 unreserved characters pass; everything else is %-encoded.
pub fn percent_encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// `%XX` → byte, rejecting truncated escapes and non-UTF-8 results.
pub fn percent_decode(value: &str) -> Option<String> {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = value.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// A safe download name: the last path segment, without control characters.
pub fn base_name(path: &str) -> String {
    let last = path.rsplit('/').next().unwrap_or_default();
    let cleaned: String = last.chars().filter(|c| !c.is_control()).collect();
    if cleaned.is_empty() {
        "file".to_string()
    } else {
        cleaned
    }
}

fn extension(path: &str) -> Option<String> {
    let name = path.rsplit(['/', '\\']).next()?;
    let dot = name.rfind('.')?;
    if dot == 0 || dot == name.len() - 1 {
        return None;
    }
    Some(name[dot + 1..].to_ascii_lowercase())
}

fn string(value: Option<&Value>) -> Option<String> {
    value?.as_str().filter(|s| !s.is_empty()).map(str::to_string)
}

fn int(value: Option<&Value>) -> Option<i64> {
    value?.as_i64()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const AGENT: &str = "dae1bbf4-81b8-4561-9397-aaedcf6f4f2d";

    #[test]
    fn kinds_follow_grok_bots_classifier() {
        assert_eq!(FileKind::of("/a/b.PNG"), FileKind::Image);
        assert_eq!(FileKind::of("/a/b.svg"), FileKind::Image, "image wins over text");
        assert_eq!(FileKind::of("/a/b.mp4"), FileKind::Video);
        assert_eq!(FileKind::of("/a/b.m4a"), FileKind::Audio);
        assert_eq!(FileKind::of("/a/b.pdf"), FileKind::Pdf);
        assert_eq!(FileKind::of("/a/b.csv"), FileKind::Table);
        assert_eq!(FileKind::of("/a/b.json"), FileKind::Json);
        assert_eq!(FileKind::of("/a/b.md"), FileKind::Markdown);
        assert_eq!(FileKind::of("/a/b.html"), FileKind::Html);
        assert_eq!(FileKind::of("/a/b.docx"), FileKind::Docx);
        assert_eq!(FileKind::of("/a/b.rs"), FileKind::Text);
        assert_eq!(FileKind::of("/a/b.zip"), FileKind::Unknown);
        assert_eq!(FileKind::of("/a/.env"), FileKind::Unknown, "a dotfile has no extension");
        assert_eq!(FileKind::of("/a/noext"), FileKind::Unknown);

        assert_eq!(FileKind::Image.read_path(), ReadPath::Media);
        assert_eq!(FileKind::Markdown.read_path(), ReadPath::Bytes);
        assert_eq!(FileKind::Unknown.read_path(), ReadPath::None);
    }

    #[test]
    fn collects_files_the_way_the_app_does() {
        let upload = json!({
            "kind": "user-attachment", "id": "t2ua0",
            "file_path": format!("/home/box/agent-data/agents/{AGENT}/attachments/aa.png"),
            "file_name": "image.png", "byteSize": 112674
        });
        let files = attachments_of(&upload);
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].name, "image.png");
        assert_eq!(files[0].size_bytes, Some(112674));
        assert_eq!(files[0].kind, FileKind::Image);

        let sent = json!({
            "kind": "send-message", "id": "t6s3",
            "message": {"type": "attachment",
                "url": format!("file:///home/box/agent-data/agents/{AGENT}/assets/bb.zip"),
                "file_name": "sample-workspace-seo.zip"}
        });
        let files = attachments_of(&sent);
        assert_eq!(files[0].name, "sample-workspace-seo.zip");
        assert!(!files[0].downloadable(), "zip has no bridge that hands bytes out");

        let text = json!({"kind": "send-message", "message": {"type": "text", "content": "hi"}});
        assert!(attachments_of(&text).is_empty());

        let handoff = json!({
            "kind": "message", "role": "assistant",
            "attachments": [{"url": "file:///workspace/new%20articles.zip", "byteSize": 27800},
                            {"url": "https://example.com/x.png"}]
        });
        let files = attachments_of(&handoff);
        assert_eq!(files.len(), 1, "remote URLs are links, not files");
        assert_eq!(
            files[0].name, "new articles.zip",
            "name falls back to the decoded basename"
        );
        assert_eq!(files[0].index, 0);
    }

    #[test]
    fn source_paths_decode_file_urls_only() {
        assert_eq!(
            source_path("file:///workspace/a%20b.md").as_deref(),
            Some("/workspace/a b.md")
        );
        assert_eq!(source_path("/home/box/x").as_deref(), Some("/home/box/x"));
        assert_eq!(source_path("file://evil/x"), None);
        assert_eq!(source_path("https://example.com/x"), None);
        assert_eq!(source_path("relative/x"), None);
        assert_eq!(source_path("file:///bad%2"), None, "truncated escape");
    }

    #[test]
    fn validation_keeps_files_inside_this_bots_box() {
        let own = format!("file:///home/box/agent-data/agents/{AGENT}/assets/a.md");
        assert!(validate_source(&own, AGENT).is_ok());
        assert!(validate_source("file:///workspace/out/report.pdf", AGENT).is_ok());

        let other = "file:///home/box/agent-data/agents/someone-else/assets/a.md";
        assert_eq!(validate_source(other, AGENT), Err(PathRejection::OutsideBox));
        assert_eq!(
            validate_source("file:///home/box/sand-data/secrets.json", AGENT),
            Err(PathRejection::OutsideBox)
        );
        assert_eq!(validate_source("/etc/passwd", AGENT), Err(PathRejection::OutsideBox));
        assert_eq!(
            validate_source("file:///workspace/", AGENT),
            Err(PathRejection::OutsideBox)
        );

        let escape = format!("file:///home/box/agent-data/agents/{AGENT}/../other/a.md");
        assert_eq!(validate_source(&escape, AGENT), Err(PathRejection::Malformed));
        let encoded_escape = format!("file:///home/box/agent-data/agents/{AGENT}/%2E%2E/other/a.md");
        assert_eq!(validate_source(&encoded_escape, AGENT), Err(PathRejection::Malformed));
        assert_eq!(
            validate_source("file:///workspace/a\0b", AGENT),
            Err(PathRejection::Malformed)
        );
        assert_eq!(validate_source("workspace/a.md", AGENT), Err(PathRejection::Malformed));
        let long = format!("file:///workspace/{}", "a".repeat(5000));
        assert_eq!(validate_source(&long, AGENT), Err(PathRejection::Malformed));
        assert_eq!(
            validate_source("file:///home/box/agent-data/agents//assets/a.md", ""),
            Err(PathRejection::OutsideBox),
            "an empty bot id never widens the scope"
        );
    }

    #[test]
    fn names_and_encoding() {
        assert_eq!(base_name("/a/b/report.pdf"), "report.pdf");
        assert_eq!(base_name("/a/b/"), "file");
        assert_eq!(base_name("/a/b\u{7}c.md"), "bc.md");
        assert_eq!(percent_encode("a b/é"), "a%20b%2F%C3%A9");
        assert_eq!(percent_decode("auth0%7Cuser_X").as_deref(), Some("auth0|user_X"));
        assert_eq!(content_type("/x.PDF"), "application/pdf");
        assert_eq!(content_type("/x.zip"), "application/octet-stream");
    }
}
