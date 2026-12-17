//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/session-query/session-log-export/src/archive.ts` (layout idea only).
//!
//! DeepSeek streams a ZIP of session logs, `subagents/<id>/` descendants and
//! content-addressed attachments. Uriel's ZIP is smaller: the conversation as
//! Markdown, each referenced attachment under `attachments/`, and the transcript
//! of every related conversation (team member) under `members/`. No manifest.
//! Built in memory on a blocking thread; attachment reads are bounded.

use std::collections::HashSet;
use std::io::{Cursor, Write};
use std::path::{Path, PathBuf};

use zip::CompressionMethod;
use zip::write::SimpleFileOptions;

use super::markdown::{Segment, Turn, format_markdown};

/// Largest single attachment packed into an archive.
pub const MAX_ATTACHMENT_BYTES: u64 = 25 * 1024 * 1024;
/// Largest total of attachment bytes packed into an archive.
pub const MAX_TOTAL_ATTACHMENT_BYTES: u64 = 200 * 1024 * 1024;

/// One conversation's transcript, ready to render.
pub struct Transcript {
    pub title: String,
    pub turns: Vec<Turn>,
}

/// A related conversation packed as `members/<slug>-<id8>.md`.
pub struct Member {
    pub id: String,
    pub transcript: Transcript,
}

/// Lowercase ASCII slug of at most 40 characters; `untitled` when nothing is left.
pub fn slug(name: &str) -> String {
    let mut out = String::new();
    let mut dash = true;
    for ch in name.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            dash = false;
        } else if !dash {
            out.push('-');
            dash = true;
        }
        if out.len() >= 40 {
            break;
        }
    }
    let out = out.trim_matches('-').to_owned();
    if out.is_empty() { "untitled".to_owned() } else { out }
}

/// Archive entry file name for an attachment: no separators, no control characters, bounded.
fn safe_entry_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '/' | '\\' | ':') {
                '_'
            } else {
                c
            }
        })
        .collect();
    let cleaned = cleaned.trim().trim_start_matches('.').to_owned();
    let cleaned: String = cleaned.chars().take(120).collect();
    if cleaned.is_empty() {
        "attachment".to_owned()
    } else {
        cleaned
    }
}

/// Canonical files the exporter may read: inside one of `roots` and a regular file.
fn readable_attachment(path: &str, roots: &[PathBuf]) -> Option<(PathBuf, u64)> {
    let candidate = Path::new(path);
    if !candidate.is_absolute() {
        return None;
    }
    let canonical = candidate.canonicalize().ok()?;
    if !roots.iter().any(|root| canonical.starts_with(root)) {
        return None;
    }
    let meta = std::fs::metadata(&canonical).ok()?;
    meta.is_file().then_some((canonical, meta.len()))
}

/// Fill in sizes and archive links for the attachments of `turns`, returning the files to pack
/// as `(entry name, source path)`. Files outside `roots`, oversized files and files past the
/// total budget keep a plain label.
pub fn plan_attachments(turns: &mut [Turn], roots: &[PathBuf]) -> Vec<(String, PathBuf)> {
    let mut planned: Vec<(String, PathBuf)> = Vec::new();
    let mut seen: Vec<(PathBuf, String)> = Vec::new();
    let mut total = 0u64;
    let mut used_names: HashSet<String> = HashSet::new();
    for turn in turns {
        for segment in &mut turn.segments {
            let Segment::User { attachments, .. } = segment else {
                continue;
            };
            for attachment in attachments.iter_mut() {
                let Some((source, size)) = readable_attachment(&attachment.path, roots) else {
                    continue;
                };
                attachment.bytes = Some(size);
                if let Some((_, entry)) = seen.iter().find(|(path, _)| *path == source) {
                    attachment.href = Some(entry.clone());
                    continue;
                }
                if size > MAX_ATTACHMENT_BYTES || total + size > MAX_TOTAL_ATTACHMENT_BYTES {
                    continue;
                }
                total += size;
                let entry = unique_entry_name(&attachment.name, planned.len() + 1, &mut used_names);
                attachment.href = Some(entry.clone());
                seen.push((source.clone(), entry.clone()));
                planned.push((entry, source));
            }
        }
    }
    planned
}

fn unique_entry_name(name: &str, index: usize, used: &mut HashSet<String>) -> String {
    let base = format!("attachments/{index:03}-{}", safe_entry_name(name));
    let mut candidate = base.clone();
    let mut suffix = 2;
    while !used.insert(candidate.clone()) {
        candidate = format!("{base}-{suffix}");
        suffix += 1;
    }
    candidate
}

/// Build the archive bytes: `conversation.md`, planned attachments, and one Markdown per member.
pub fn build_zip(
    transcript: &Transcript,
    attachments: &[(String, PathBuf)],
    members: &[Member],
) -> Result<Vec<u8>, String> {
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    let io = |e: std::io::Error| e.to_string();
    let zip_err = |e: zip::result::ZipError| e.to_string();

    writer.start_file("conversation.md", deflated).map_err(zip_err)?;
    writer
        .write_all(format_markdown(&transcript.title, &transcript.turns).as_bytes())
        .map_err(io)?;

    for (entry, source) in attachments {
        // Already-compressed media gains nothing from deflate; store everything under attachments/.
        writer.start_file(entry.as_str(), stored).map_err(zip_err)?;
        let mut file = std::fs::File::open(source).map_err(io)?;
        std::io::copy(&mut file, &mut writer).map_err(io)?;
    }

    let mut used = HashSet::new();
    for member in members {
        let short: String = member
            .id
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .take(8)
            .collect();
        let mut entry = format!("members/{}-{short}.md", slug(&member.transcript.title));
        let mut suffix = 2;
        while !used.insert(entry.clone()) {
            entry = format!("members/{}-{short}-{suffix}.md", slug(&member.transcript.title));
            suffix += 1;
        }
        writer.start_file(entry.as_str(), deflated).map_err(zip_err)?;
        writer
            .write_all(format_markdown(&member.transcript.title, &member.transcript.turns).as_bytes())
            .map_err(io)?;
    }

    let cursor = writer.finish().map_err(zip_err)?;
    Ok(cursor.into_inner())
}
