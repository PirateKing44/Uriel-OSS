//! Streaming transcript reader: lists rollout files and parses them line by line.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/usage/usageTranscriptReader.ts` (`listTranscriptFiles`,
//! `transcriptLineGate`, `readTranscriptRecords`) and its streaming tests.
//!
//! Not ported: incremental resume from a saved byte offset with a guard hash and the
//! `.jsonl.zst` snapshots. Files are re-read whole; the service caches parsed results per
//! `(path, size, mtime)`, so an unchanged file is never re-read.

use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use memchr::memmem;
use walkdir::WalkDir;

use crate::claude::{CLAUDE_USAGE_MARKERS, parse_claude_line};
use crate::codex::{CODEX_USAGE_MARKERS, CodexScanState, parse_codex_line};
use crate::record::UsageRecord;

/// Lines past this size are skipped and counted as malformed rather than held in memory.
const MAX_LINE_BYTES: usize = 256 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TranscriptFormat {
    Claude,
    Codex,
}

#[derive(Debug, Clone)]
pub struct TranscriptFile {
    pub path: PathBuf,
    pub size: u64,
    pub mtime_ms: i64,
}

#[derive(Debug, Default)]
pub struct ListedFiles {
    pub files: Vec<TranscriptFile>,
    pub failed_paths: u64,
}

/// `*.jsonl` files under `root` modified at or after `since_ms`, in a stable name order so
/// first-seen deduplication is deterministic.
pub fn list_transcript_files(root: &Path, since_ms: i64) -> ListedFiles {
    let mut listed = ListedFiles::default();
    for entry in WalkDir::new(root).sort_by_file_name() {
        let entry = match entry {
            Ok(entry) => entry,
            Err(_) => {
                listed.failed_paths += 1;
                continue;
            }
        };
        if !entry.file_type().is_file() || entry.path().extension().and_then(|e| e.to_str()) != Some("jsonl") {
            continue;
        }
        match entry.metadata() {
            Ok(meta) => {
                let mtime_ms = meta
                    .modified()
                    .ok()
                    .and_then(|m| m.duration_since(UNIX_EPOCH).ok())
                    .map_or(0, |d| d.as_millis() as i64);
                if mtime_ms >= since_ms {
                    listed.files.push(TranscriptFile {
                        path: entry.into_path(),
                        size: meta.len(),
                        mtime_ms,
                    });
                }
            }
            Err(_) => listed.failed_paths += 1,
        }
    }
    listed
}

#[derive(Debug, Default)]
pub struct ParsedTranscript {
    pub records: Vec<UsageRecord>,
    pub malformed_records: u64,
}

/// Cheap byte-level filter so lines that cannot carry usage are never JSON-parsed.
struct LineGate(Vec<memmem::Finder<'static>>);

impl LineGate {
    fn new(markers: &[&str]) -> Self {
        Self(
            markers
                .iter()
                .map(|m| memmem::Finder::new(m.as_bytes()).into_owned())
                .collect(),
        )
    }

    fn might_carry_usage(&self, line: &[u8]) -> bool {
        self.0.iter().any(|finder| finder.find(line).is_some())
    }
}

/// Parses one transcript. `None` on open failure: caching it as empty would hide usage until
/// the file's size or mtime changes.
pub fn read_transcript_records(path: &Path, format: TranscriptFormat) -> Option<ParsedTranscript> {
    let file = File::open(path).ok()?;
    let mut reader = BufReader::with_capacity(256 * 1024, file);
    let gate = LineGate::new(match format {
        TranscriptFormat::Claude => CLAUDE_USAGE_MARKERS,
        TranscriptFormat::Codex => CODEX_USAGE_MARKERS,
    });
    let mut state = CodexScanState::new();
    let mut parsed = ParsedTranscript::default();
    let mut line: Vec<u8> = Vec::new();
    let mut skipped_oversized = 0u64;
    loop {
        line.clear();
        match read_line_capped(&mut reader, &mut line) {
            Ok(LineRead::Eof) => break,
            Ok(LineRead::Oversized) => skipped_oversized += 1,
            Ok(LineRead::Line) => {
                let content = trim_line_end(&line);
                if content.is_empty() || !gate.might_carry_usage(content) {
                    continue;
                }
                let Ok(text) = std::str::from_utf8(content) else {
                    continue;
                };
                match format {
                    TranscriptFormat::Claude => parsed.records.extend(parse_claude_line(text)),
                    TranscriptFormat::Codex => parsed.records.extend(parse_codex_line(text, &mut state)),
                }
            }
            Err(_) => return None,
        }
    }
    parsed.malformed_records = state.malformed_records() + skipped_oversized;
    Some(parsed)
}

enum LineRead {
    Line,
    Oversized,
    Eof,
}

/// Reads through the next newline; a line past the cap is consumed but not retained.
fn read_line_capped<R: BufRead>(reader: &mut R, line: &mut Vec<u8>) -> std::io::Result<LineRead> {
    let mut oversized = false;
    let mut any = false;
    loop {
        let (consumed, found_newline) = {
            let buf = reader.fill_buf()?;
            if buf.is_empty() {
                break;
            }
            any = true;
            let (chunk, found) = match memchr::memchr(b'\n', buf) {
                Some(index) => (&buf[..=index], true),
                None => (buf, false),
            };
            if !oversized {
                if line.len() + chunk.len() > MAX_LINE_BYTES {
                    oversized = true;
                    line.clear();
                } else {
                    line.extend_from_slice(chunk);
                }
            }
            (chunk.len(), found)
        };
        reader.consume(consumed);
        if found_newline {
            break;
        }
    }
    Ok(if !any {
        LineRead::Eof
    } else if oversized {
        LineRead::Oversized
    } else {
        LineRead::Line
    })
}

fn trim_line_end(line: &[u8]) -> &[u8] {
    let mut end = line.len();
    while end > 0 && (line[end - 1] == b'\n' || line[end - 1] == b'\r') {
        end -= 1;
    }
    &line[..end]
}

#[cfg(test)]
#[path = "reader_test.rs"]
mod tests;
