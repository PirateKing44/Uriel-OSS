//! Files a Hermes agent delivers with `MEDIA:` tags, and the policy for
//! serving them.
//!
//! Grammar ported from Hermes Desktop
//! (`apps/desktop/src/lib/chat-messages/parts.ts`: `MEDIA_TAG_RE`,
//! `_MEDIA_PATH_ANCHORED`, `_MEDIA_PATH_BARE`, `unquoteMediaPath`,
//! `splitTrailingPunctuation`, `isPlausibleMediaPath`; Hermes install
//! `77458ec9416`, MIT, © 2025 Nous Research). Rust's `regex` has no
//! lookahead, so the anchored branch is a small scanner with the same rules:
//! a path anchor (`~/`, `/`, `X:\`), interior spaces allowed, ending at the
//! first known deliverable extension followed by a boundary.
//!
//! Serving policy (stricter than Hermes's own `/api/files/download`): a file is
//! served only when the agent delivered it in that thread, it is a regular file
//! after resolving links, and neither the requested nor the resolved path is a
//! credential store (Hermes's lists in `agent/file_safety.py`,
//! `hermes_cli/home_data_layout.py`, `hermes_cli/web_routers/files.py`).

use std::path::{Component, Path, PathBuf};

use aionui_api_types::HermesMediaDto;

/// Hermes Desktop's `MEDIA_DELIVERY_EXTS`.
const DELIVERY_EXTS: &[&str] = &[
    "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg", "mp4", "mov", "avi", "mkv", "webm", "3gp", "mp3", "m2a",
    "wav", "ogg", "opus", "m4a", "flac", "pdf", "docx", "doc", "odt", "rtf", "txt", "md", "epub", "xlsx", "xls", "ods",
    "csv", "tsv", "json", "xml", "yaml", "yml", "kmz", "kml", "geojson", "gpx", "pptx", "ppt", "odp", "key", "zip",
    "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "apk", "ipa", "html", "htm",
];

const TRAILING_PUNCTUATION: &[char] = &['.', ',', ';', ':', '!', '?'];

/// Largest file Uriel serves.
pub const MAX_SERVE_BYTES: u64 = 512 * 1024 * 1024;

/// One delivered file, before it is given a URL.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaRef {
    pub path: String,
    pub name: String,
    pub kind: &'static str,
}

/// Text with every tag replaced by `![name](media:N)` / `[name](media:N)`,
/// and the files in order.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Rendered {
    pub text: String,
    pub media: Vec<MediaRef>,
}

fn is_plausible(path: &str) -> bool {
    if path.contains('/') || path.contains('\\') {
        return true;
    }
    // `/\.[^.]/`: a dot followed by something other than a dot.
    let bytes = path.as_bytes();
    bytes.windows(2).any(|w| w[0] == b'.' && w[1] != b'.')
}

fn unquote(value: &str) -> String {
    let trimmed = value.trim();
    let mut chars = trimmed.chars();
    if let (Some(first), Some(last)) = (chars.next(), trimmed.chars().last())
        && trimmed.len() >= 2
        && first == last
        && matches!(first, '"' | '\'' | '`')
    {
        return trimmed[1..trimmed.len() - 1].to_string();
    }
    match trimmed.chars().last() {
        Some('`') | Some('"') => trimmed[..trimmed.len() - 1].to_string(),
        _ => trimmed.to_string(),
    }
}

/// `(path, trailing sentence punctuation)` for a bare capture.
fn split_trailing_punctuation(value: &str) -> (String, String) {
    let mut end = value.len();
    while end > 0 {
        let Some(last) = value[..end].chars().last() else { break };
        if !TRAILING_PUNCTUATION.contains(&last) || !is_plausible(&value[..end - last.len_utf8()]) {
            break;
        }
        end -= last.len_utf8();
    }
    (value[..end].to_string(), value[end..].to_string())
}

fn is_boundary(rest: &str) -> bool {
    match rest.chars().next() {
        None => true,
        Some(c) if c.is_whitespace() => true,
        Some('`' | '"' | '\'' | '*' | '_' | ',' | ';' | ':' | ')' | ']' | '}') => true,
        _ => rest.starts_with("MEDIA:"),
    }
}

fn starts_with_anchor(s: &str) -> bool {
    let b = s.as_bytes();
    s.starts_with("~/")
        || s.starts_with('/')
        || (b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && (b[2] == b'/' || b[2] == b'\\'))
}

/// The anchored branch: the shortest span (no newline, no leading space) that
/// ends in `.EXT` followed by a boundary.
fn anchored_len(s: &str) -> Option<usize> {
    if !starts_with_anchor(s) {
        return None;
    }
    // A span never runs into the next tag (`MEDIA:/a.pdf. Also MEDIA:/b.png`):
    // a deliberate tightening of Hermes's pattern, whose lazy anchored branch
    // would otherwise extend across it to the next extension.
    let line_end = s.find('\n').unwrap_or(s.len());
    let line_end = s[..line_end].find("MEDIA:").unwrap_or(line_end);
    let line = &s[..line_end];
    // Longest extension first, so a shorter one never shadows a longer one.
    let mut exts: Vec<&str> = DELIVERY_EXTS.to_vec();
    exts.sort_by_key(|e| std::cmp::Reverse(e.len()));
    for (i, c) in line.char_indices() {
        if c != '.' || i == 0 {
            continue;
        }
        let after = &line[i + 1..];
        for ext in &exts {
            if after.len() >= ext.len() && after[..ext.len()].eq_ignore_ascii_case(ext) {
                let end = i + 1 + ext.len();
                // The segment before the dot must not end in whitespace (`\S+?` units).
                if line[..i].ends_with(char::is_whitespace) {
                    continue;
                }
                if is_boundary(&s[end..]) {
                    return Some(end);
                }
            }
        }
    }
    None
}

/// One capture after `MEDIA:` (and optional spaces): its byte length and the
/// raw value.
fn capture(s: &str) -> Option<(usize, String, bool)> {
    let first = s.chars().next()?;
    if matches!(first, '`' | '"' | '\'') {
        let close = s[1..].find(first)?;
        let inner = &s[1..1 + close];
        if inner.is_empty() || inner.contains('\n') {
            return None;
        }
        return Some((close + 2, s[..close + 2].to_string(), true));
    }
    if let Some(len) = anchored_len(s) {
        return Some((len, s[..len].to_string(), false));
    }
    let len = s
        .find(|c: char| c.is_whitespace() || c == '`' || c == '"')
        .unwrap_or(s.len());
    (len > 0).then(|| (len, s[..len].to_string(), false))
}

/// File name for display.
pub fn display_name(path: &str) -> String {
    path.rsplit(['/', '\\'])
        .find(|part| !part.is_empty())
        .unwrap_or(path)
        .to_string()
}

/// The name ends in an extension Hermes treats as a deliverable file.
pub fn has_delivery_extension(path: &str) -> bool {
    let name = display_name(path);
    match name.rsplit_once('.') {
        Some((stem, ext)) if !stem.is_empty() => DELIVERY_EXTS.iter().any(|known| ext.eq_ignore_ascii_case(known)),
        _ => false,
    }
}

pub fn kind_for(path: &str) -> &'static str {
    let ext = path.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "tiff" | "svg" => "image",
        "mp4" | "mov" | "avi" | "mkv" | "webm" | "3gp" => "video",
        "mp3" | "m2a" | "wav" | "ogg" | "opus" | "m4a" | "flac" => "audio",
        "pdf" => "pdf",
        _ => "file",
    }
}

fn escape_label(name: &str) -> String {
    name.replace('\\', "\\\\").replace('[', "\\[").replace(']', "\\]")
}

/// Replace every `MEDIA:` tag in `text` in place, so a file stays where the
/// agent put it (under its heading, inside a sentence).
pub fn render(text: &str) -> Rendered {
    let mut out = String::with_capacity(text.len());
    let mut media: Vec<MediaRef> = Vec::new();
    let mut rest = text;
    while let Some(at) = rest.find("MEDIA:") {
        // A wrapping quote/backtick right before the tag belongs to it.
        let (prefix, opener) = match rest[..at].chars().last() {
            Some(c @ ('`' | '"' | '\'')) => (&rest[..at - c.len_utf8()], Some(c)),
            _ => (&rest[..at], None),
        };
        let after_tag = &rest[at + "MEDIA:".len()..];
        let skipped = after_tag.len() - after_tag.trim_start_matches([' ', '\t']).len();
        let body = &after_tag[skipped..];
        let Some((len, raw, quoted)) = capture(body) else {
            out.push_str(&rest[..at + "MEDIA:".len()]);
            rest = after_tag;
            continue;
        };
        let (path, punctuation) = if quoted {
            (unquote(&raw), String::new())
        } else {
            split_trailing_punctuation(&unquote(&raw))
        };
        if !is_plausible(&path) {
            out.push_str(&rest[..at + "MEDIA:".len()]);
            rest = after_tag;
            continue;
        }
        let mut consumed = at + "MEDIA:".len() + skipped + len;
        // Swallow a closing quote matching the opener.
        if let Some(open) = opener
            && rest[consumed..].starts_with(open)
        {
            consumed += open.len_utf8();
        }
        let index = match media.iter().position(|m| m.path == path) {
            Some(existing) => existing,
            None => {
                media.push(MediaRef {
                    name: display_name(&path),
                    kind: kind_for(&path),
                    path: path.clone(),
                });
                media.len() - 1
            }
        };
        let item = &media[index];
        let label = escape_label(&item.name);
        let reference = if item.kind == "image" {
            format!("![{label}](media:{index})")
        } else {
            format!("[{label}](media:{index})")
        };
        out.push_str(prefix);
        out.push_str(&reference);
        out.push_str(&punctuation);
        rest = &rest[consumed..];
    }
    out.push_str(rest);
    Rendered { text: out, media }
}

/// Turn parsed refs into DTOs with fetch URLs.
pub fn to_dtos(media: &[MediaRef], profile: &str, session_id: &str) -> Vec<HermesMediaDto> {
    media
        .iter()
        .map(|m| HermesMediaDto {
            path: m.path.clone(),
            name: m.name.clone(),
            kind: m.kind.to_string(),
            url: servable_path(&m.path).map(|_| media_url(profile, session_id, &m.path)),
        })
        .collect()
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

pub fn media_url(profile: &str, session_id: &str, path: &str) -> String {
    format!(
        "/api/hermes/agents/{}/threads/{}/media?path={}",
        percent_encode(profile),
        percent_encode(session_id),
        percent_encode(path)
    )
}

/// An absolute path the host could serve (`~/` expanded), or `None` for a
/// relative or malformed one.
pub fn servable_path(path: &str) -> Option<PathBuf> {
    if path.contains('\0') || path.len() > 4096 {
        return None;
    }
    let expanded = if let Some(rest) = path.strip_prefix("~/") {
        dirs::home_dir()?.join(rest)
    } else {
        PathBuf::from(path)
    };
    if !expanded.is_absolute() || expanded.components().any(|c| matches!(c, Component::ParentDir)) {
        return None;
    }
    Some(expanded)
}

const SENSITIVE_NAMES: &[&str] = &[
    "auth.json",
    "auth.lock",
    "credentials",
    "config.yaml",
    ".anthropic_oauth.json",
    "google_token.json",
    "google_client_secret.json",
    "google_oauth_pending.json",
    "google_oauth.json",
    "webhook_subscriptions.json",
    ".env",
    ".op.env",
    ".envrc",
    "vault.key",
    "vault.json.enc",
    ".netrc",
    "_netrc",
    ".pgpass",
    ".npmrc",
    ".pypirc",
    ".git-credentials",
    "state.db",
    "state.db-wal",
    "state.db-shm",
    "kanban.db",
    "response_store.db",
];

/// Credential trees, matched as consecutive path components anywhere.
const SENSITIVE_DIR_RUNS: &[&[&str]] = &[
    &[".ssh"],
    &[".aws"],
    &[".gnupg"],
    &[".kube"],
    &[".docker"],
    &[".azure"],
    &[".config", "gh"],
    &[".config", "gcloud"],
    &["mcp-tokens"],
    &["pairing"],
    &["whatsapp", "session"],
    &["matrix", "store"],
    &["browser-profile"],
    &["browser-profiles"],
    &["webapp"],
    &["library", "keychains"],
    &["library", "cookies"],
];

/// Hermes's own credential and control files, plus well-known credential
/// trees. Case-insensitive, on every component of the path.
pub fn is_sensitive(path: &Path) -> bool {
    let parts: Vec<String> = path
        .components()
        .filter_map(|c| match c {
            Component::Normal(part) => Some(part.to_string_lossy().to_ascii_lowercase()),
            _ => None,
        })
        .collect();
    if let Some(name) = parts.last()
        && (SENSITIVE_NAMES.contains(&name.as_str()) || name.starts_with(".env."))
    {
        return true;
    }
    SENSITIVE_DIR_RUNS.iter().any(|run| {
        parts
            .windows(run.len())
            .any(|window| window.iter().zip(run.iter()).all(|(a, b)| a == b))
    })
}

/// Content-Type to serve, and whether it may render inline. Anything that can
/// carry script on Uriel's origin (HTML, SVG, XML) is never inline.
pub fn serve_type(path: &Path) -> (&'static str, bool) {
    let ext = path
        .extension()
        .map(|e| e.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "png" => ("image/png", true),
        "jpg" | "jpeg" => ("image/jpeg", true),
        "gif" => ("image/gif", true),
        "webp" => ("image/webp", true),
        "bmp" => ("image/bmp", true),
        "mp4" => ("video/mp4", true),
        "mov" => ("video/quicktime", true),
        "webm" => ("video/webm", true),
        "mp3" => ("audio/mpeg", true),
        "wav" => ("audio/wav", true),
        "ogg" | "opus" => ("audio/ogg", true),
        "m4a" => ("audio/mp4", true),
        "flac" => ("audio/flac", true),
        "pdf" => ("application/pdf", true),
        "txt" | "md" | "csv" | "tsv" | "json" | "yaml" | "yml" => ("text/plain; charset=utf-8", true),
        _ => ("application/octet-stream", false),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn line_tags_become_references() {
        let text = "**Sample assets**\nMEDIA:/tmp/uriel-assets/sample-4x5.png\nMEDIA:/tmp/uriel-assets/sample-9x16.png\n\n**Download all**\nMEDIA:/tmp/uriel-assets/sample-review.zip";
        let rendered = render(text);
        assert_eq!(rendered.media.len(), 3);
        assert_eq!(rendered.media[0].name, "sample-4x5.png");
        assert_eq!(rendered.media[0].kind, "image");
        assert_eq!(rendered.media[2].kind, "file");
        assert!(rendered.text.contains("![sample-4x5.png](media:0)"));
        assert!(rendered.text.contains("[sample-review.zip](media:2)"));
        assert!(!rendered.text.contains("MEDIA:"));
        // Paths with spaces stay whole.
        assert_eq!(rendered.media[0].path, "/tmp/uriel-assets/sample-4x5.png");
    }

    #[test]
    fn inline_quoted_and_punctuated_forms() {
        let r = render("Here it is: MEDIA:/tmp/report.pdf. Also `MEDIA:/tmp/a b.png` and MEDIA:\"/tmp/stop!.md\"");
        let paths: Vec<&str> = r.media.iter().map(|m| m.path.as_str()).collect();
        assert_eq!(paths, vec!["/tmp/report.pdf", "/tmp/a b.png", "/tmp/stop!.md"]);
        assert!(r.text.starts_with("Here it is: [report.pdf](media:0)."), "{}", r.text);
        assert!(r.text.contains("![a b.png](media:1)"), "{}", r.text);
    }

    #[test]
    fn non_paths_stay_prose_and_duplicates_share_an_index() {
        let r = render("MEDIA: ... is a tag. MEDIA:/tmp/x.png then MEDIA:/tmp/x.png");
        assert_eq!(r.media.len(), 1);
        assert!(r.text.starts_with("MEDIA: ... is a tag."));
        assert_eq!(r.text.matches("(media:0)").count(), 2);
    }

    #[test]
    fn text_without_tags_is_unchanged() {
        let r = render("plain **markdown** with /tmp/paths.png that are not tags");
        assert!(r.media.is_empty());
        assert_eq!(r.text, "plain **markdown** with /tmp/paths.png that are not tags");
    }

    #[test]
    fn urls_and_servability() {
        let dtos = to_dtos(
            &render("MEDIA:/tmp/a b.png MEDIA:relative/x.pdf").media,
            "demo-agent",
            "s_1",
        );
        assert_eq!(
            dtos[0].url.as_deref(),
            Some("/api/hermes/agents/demo-agent/threads/s_1/media?path=%2Ftmp%2Fa%20b.png")
        );
        assert_eq!(dtos[1].url, None);
        assert!(servable_path("/a/../etc/passwd").is_none());
        assert!(servable_path("~/x.png").is_some());
    }

    #[test]
    fn credential_stores_are_sensitive() {
        for p in [
            "/Users/a/.ssh/id_rsa",
            "/Users/a/.hermes/.env",
            "/Users/a/.hermes/profiles/demo-agent/auth.json",
            "/x/.config/gh/hosts.yml",
            "/Users/a/.hermes/mcp-tokens/s.json",
            "/Users/a/project/.env.local",
            "/Users/a/.hermes/state.db",
            "/Users/a/Library/Keychains/login.keychain-db",
        ] {
            assert!(is_sensitive(Path::new(p)), "{p}");
        }
        for p in ["/tmp/uriel-assets/x.png", "/Users/a/.hermes/cache/images/y.png"] {
            assert!(!is_sensitive(Path::new(p)), "{p}");
        }
    }

    #[test]
    fn scriptable_types_never_render_inline() {
        assert_eq!(serve_type(Path::new("/a.html")), ("application/octet-stream", false));
        assert_eq!(serve_type(Path::new("/a.svg")), ("application/octet-stream", false));
        assert_eq!(serve_type(Path::new("/a.PNG")), ("image/png", true));
    }
}
