//! Find Claude Code and Codex transcripts on the host and read the folder each
//! one was run in.
//!
//! Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/project/AgentSessionScanner.ts` (`discoverClaudeTranscripts`,
//! `discoverCodexTranscripts`, `readCwd`/`extractCwd`, `readCodexThreadNames`,
//! `resolveClaudeConfigDir`, `isExcludedProjectPath`).
//!
//! Layout, as t3 reads it and as verified on the host machine:
//! - Claude Code: `<CLAUDE_CONFIG_DIR or ~/.claude>/projects/*/*.jsonl`
//! - Codex: `<CODEX_HOME or ~/.codex>/sessions/YYYY/MM/DD/rollout-*.jsonl`, with
//!   thread names in `<CODEX_HOME>/session_index.jsonl`

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

use super::transcript::{AgentSource, parse_codex_thread_names};

/// Newest transcripts kept per source.
pub const MAX_TRANSCRIPTS_PER_SOURCE: usize = 5000;
/// Directory reads and stats allowed while listing one source.
const MAX_DISCOVERY_OPERATIONS_PER_SOURCE: usize = MAX_TRANSCRIPTS_PER_SOURCE * 4;
/// Bytes read from the start of one transcript while looking for its folder.
const MAX_TRANSCRIPT_SCAN_BYTES: u64 = 1024 * 1024;
/// Records read from one transcript while looking for its folder.
const MAX_METADATA_RECORDS_PER_TRANSCRIPT: usize = 1_000;
/// Tail of `session_index.jsonl` that is read.
const MAX_CODEX_SESSION_INDEX_BYTES: u64 = 1024 * 1024;

/// Folders that are never offered: scratch space.
const TEMP_PREFIXES: &[&str] = &["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentHomes {
    pub claude: PathBuf,
    pub codex: PathBuf,
}

fn expand_home(value: &str, home: &Path) -> PathBuf {
    match value.strip_prefix("~/") {
        Some(rest) => home.join(rest),
        None if value == "~" => home.to_path_buf(),
        None => PathBuf::from(value),
    }
}

impl AgentHomes {
    /// `CLAUDE_CONFIG_DIR` / `CODEX_HOME` from the host environment, else
    /// `~/.claude` / `~/.codex`.
    pub fn resolve(home: &Path) -> Self {
        Self::resolve_with(home, |name| std::env::var(name).ok())
    }

    pub fn resolve_with(home: &Path, env: impl Fn(&str) -> Option<String>) -> Self {
        let pick = |name: &str, default: &str| {
            env(name)
                .map(|value| value.trim().to_owned())
                .filter(|value| !value.is_empty())
                .map_or_else(|| home.join(default), |value| expand_home(&value, home))
        };
        Self {
            claude: pick("CLAUDE_CONFIG_DIR", ".claude"),
            codex: pick("CODEX_HOME", ".codex"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TranscriptFile {
    pub path: PathBuf,
    pub mtime_ms: i64,
    pub size: u64,
}

fn list(directory: &Path, operations: &mut usize, truncated: &mut bool) -> Vec<PathBuf> {
    if *operations == 0 {
        *truncated = true;
        return Vec::new();
    }
    *operations -= 1;
    std::fs::read_dir(directory)
        .map(|reader| reader.filter_map(Result::ok).map(|entry| entry.path()).collect())
        .unwrap_or_default()
}

fn stat(path: &Path, operations: &mut usize, truncated: &mut bool) -> Option<TranscriptFile> {
    if *operations == 0 {
        *truncated = true;
        return None;
    }
    *operations -= 1;
    let metadata = std::fs::metadata(path).ok()?;
    if !metadata.is_file() {
        return None;
    }
    let mtime_ms = metadata
        .modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()
        .and_then(|duration| i64::try_from(duration.as_millis()).ok())?;
    Some(TranscriptFile {
        path: path.to_path_buf(),
        mtime_ms,
        size: metadata.len(),
    })
}

fn newest_first(mut transcripts: Vec<TranscriptFile>, truncated: &mut bool) -> Vec<TranscriptFile> {
    transcripts.sort_by(|a, b| b.mtime_ms.cmp(&a.mtime_ms).then_with(|| a.path.cmp(&b.path)));
    if transcripts.len() > MAX_TRANSCRIPTS_PER_SOURCE {
        transcripts.truncate(MAX_TRANSCRIPTS_PER_SOURCE);
        *truncated = true;
    }
    transcripts
}

/// `<claude home>/projects/*/*.jsonl`, newest first. The flag is true when a
/// limit was reached.
pub fn discover_claude_transcripts(claude_home: &Path) -> (Vec<TranscriptFile>, bool) {
    let mut operations = MAX_DISCOVERY_OPERATIONS_PER_SOURCE;
    let mut truncated = false;
    let projects = claude_home.join("projects");
    let mut transcripts = Vec::new();
    for project in list(&projects, &mut operations, &mut truncated) {
        if operations == 0 {
            truncated = true;
            break;
        }
        for entry in list(&project, &mut operations, &mut truncated) {
            if entry.extension().is_some_and(|ext| ext == "jsonl") {
                transcripts.extend(stat(&entry, &mut operations, &mut truncated));
            }
        }
    }
    (newest_first(transcripts, &mut truncated), truncated)
}

fn sorted_desc(mut paths: Vec<PathBuf>) -> Vec<PathBuf> {
    paths.sort_by(|a, b| b.cmp(a));
    paths
}

/// `<codex home>/sessions/YYYY/MM/DD/rollout-*.jsonl`, newest day first so old
/// years are never listed once the budget is spent.
pub fn discover_codex_transcripts(codex_home: &Path) -> (Vec<TranscriptFile>, bool) {
    let mut operations = MAX_DISCOVERY_OPERATIONS_PER_SOURCE;
    let mut truncated = false;
    let sessions = codex_home.join("sessions");
    let mut transcripts = Vec::new();
    'days: for year in sorted_desc(list(&sessions, &mut operations, &mut truncated)) {
        for month in sorted_desc(list(&year, &mut operations, &mut truncated)) {
            for day in sorted_desc(list(&month, &mut operations, &mut truncated)) {
                if operations == 0 {
                    truncated = true;
                    break 'days;
                }
                for entry in sorted_desc(list(&day, &mut operations, &mut truncated)) {
                    let rollout = entry
                        .file_name()
                        .and_then(|name| name.to_str())
                        .is_some_and(|name| name.starts_with("rollout-") && name.ends_with(".jsonl"));
                    if rollout {
                        transcripts.extend(stat(&entry, &mut operations, &mut truncated));
                    }
                }
                if transcripts.len() > MAX_TRANSCRIPTS_PER_SOURCE * 2 {
                    truncated = true;
                    break 'days;
                }
            }
        }
    }
    (newest_first(transcripts, &mut truncated), truncated)
}

/// Outcome of looking for a transcript's working folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CwdRead {
    Found(String),
    /// Codex subagent rollouts are part of another thread, never offered.
    Excluded,
    NotFound,
}

fn cwd_of_record(line: &str, source: AgentSource) -> CwdRead {
    let Ok(record) = serde_json::from_str::<serde_json::Value>(line.trim()) else {
        return CwdRead::NotFound;
    };
    let non_empty = |value: Option<&serde_json::Value>| {
        value
            .and_then(serde_json::Value::as_str)
            .filter(|cwd| !cwd.trim().is_empty())
            .map(str::to_owned)
    };
    if let Some(cwd) = non_empty(record.get("cwd")) {
        return CwdRead::Found(cwd);
    }
    if let Some(payload) = record.get("payload").filter(|payload| payload.is_object()) {
        if source == AgentSource::Codex
            && record.get("type").and_then(serde_json::Value::as_str) == Some("session_meta")
            && payload
                .get("source")
                .and_then(serde_json::Value::as_object)
                .is_some_and(|origin| origin.contains_key("subagent") || origin.contains_key("subAgent"))
        {
            return CwdRead::Excluded;
        }
        if let Some(cwd) = non_empty(payload.get("cwd")) {
            return CwdRead::Found(cwd);
        }
    }
    CwdRead::NotFound
}

/// Read leading records until one names the folder the session ran in.
pub fn read_transcript_cwd(path: &Path, source: AgentSource) -> CwdRead {
    let Ok(file) = std::fs::File::open(path) else {
        return CwdRead::NotFound;
    };
    let reader = BufReader::new(file.take(MAX_TRANSCRIPT_SCAN_BYTES));
    for line in reader.split(b'\n').take(MAX_METADATA_RECORDS_PER_TRANSCRIPT) {
        let Ok(line) = line else { return CwdRead::NotFound };
        // A record cut off by the byte cap fails to parse and is skipped.
        let Ok(line) = String::from_utf8(line) else { continue };
        match cwd_of_record(&line, source) {
            CwdRead::NotFound => {}
            found => return found,
        }
    }
    CwdRead::NotFound
}

/// Codex thread names by thread id, from the tail of `session_index.jsonl`.
pub fn read_codex_thread_names(codex_home: &Path) -> HashMap<String, String> {
    let Ok(mut file) = std::fs::File::open(codex_home.join("session_index.jsonl")) else {
        return HashMap::new();
    };
    let Ok(size) = file.metadata().map(|metadata| metadata.len()) else {
        return HashMap::new();
    };
    let start = size.saturating_sub(MAX_CODEX_SESSION_INDEX_BYTES);
    if file.seek(SeekFrom::Start(start)).is_err() {
        return HashMap::new();
    }
    let mut bytes = Vec::new();
    if file.read_to_end(&mut bytes).is_err() {
        return HashMap::new();
    }
    let text = String::from_utf8_lossy(&bytes);
    // A tail read can start mid-record.
    let text = if start > 0 {
        text.split_once('\n').map_or("", |(_, rest)| rest)
    } else {
        &text
    };
    parse_codex_thread_names(text)
}

/// Home itself, the filesystem root, temp folders, Downloads, Codex's scratch
/// folder and anything inside a `worktrees` folder (agent and Uriel chat
/// worktrees) are not projects. Only folders below home are checked for
/// `worktrees`, so a home that itself sits in one still works.
pub fn is_excluded_project_path(path: &Path, home: &Path) -> bool {
    if path == home || path.parent().is_none() {
        return true;
    }
    let temp_dir = std::fs::canonicalize(std::env::temp_dir()).ok();
    if temp_dir.as_deref().is_some_and(|temp| path.starts_with(temp)) {
        return true;
    }
    if TEMP_PREFIXES.iter().any(|prefix| path.starts_with(prefix)) {
        return true;
    }
    if path.starts_with(home.join("Downloads")) || path.starts_with(home.join("Documents").join("Codex")) {
        return true;
    }
    path.strip_prefix(home)
        .unwrap_or(path)
        .components()
        .any(|component| matches!(component, Component::Normal(name) if name == "worktrees"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::time::{Duration, SystemTime};

    pub(crate) fn write_transcript(path: &Path, lines: &[String], modified: SystemTime) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, lines.join("\n")).unwrap();
        fs::File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_modified(modified)
            .unwrap();
    }

    #[test]
    fn homes_follow_the_environment_then_the_defaults() {
        let home = Path::new("/Users/someone");
        let defaults = AgentHomes::resolve_with(home, |_| None);
        assert_eq!(defaults.claude, home.join(".claude"));
        assert_eq!(defaults.codex, home.join(".codex"));
        let overridden = AgentHomes::resolve_with(home, |name| match name {
            "CLAUDE_CONFIG_DIR" => Some("~/cfg/claude".into()),
            "CODEX_HOME" => Some("/data/codex".into()),
            _ => None,
        });
        assert_eq!(overridden.claude, home.join("cfg/claude"));
        assert_eq!(overridden.codex, PathBuf::from("/data/codex"));
        // Blank values count as unset.
        let blank = AgentHomes::resolve_with(home, |_| Some("  ".into()));
        assert_eq!(blank.claude, home.join(".claude"));
    }

    #[test]
    fn discovers_claude_and_codex_layouts_newest_first_and_ignores_other_files() {
        let dir = tempfile::tempdir().unwrap();
        let now = SystemTime::now();
        let older = now - Duration::from_secs(3_600);
        write_transcript(&dir.path().join("claude/projects/-a/one.jsonl"), &["{}".into()], older);
        write_transcript(&dir.path().join("claude/projects/-a/two.jsonl"), &["{}".into()], now);
        write_transcript(&dir.path().join("claude/projects/-a/notes.txt"), &["{}".into()], now);
        write_transcript(
            &dir.path().join("codex/sessions/2026/10/30/rollout-a.jsonl"),
            &["{}".into()],
            now,
        );
        write_transcript(
            &dir.path().join("codex/sessions/2026/10/30/other.jsonl"),
            &["{}".into()],
            now,
        );
        write_transcript(
            &dir.path().join("codex/sessions/2026/10/29/rollout-b.jsonl"),
            &["{}".into()],
            older,
        );

        let (claude, truncated) = discover_claude_transcripts(&dir.path().join("claude"));
        assert!(!truncated);
        let names: Vec<_> = claude
            .iter()
            .map(|t| t.path.file_name().unwrap().to_str().unwrap())
            .collect();
        assert_eq!(names, ["two.jsonl", "one.jsonl"]);
        let (codex, _) = discover_codex_transcripts(&dir.path().join("codex"));
        let names: Vec<_> = codex
            .iter()
            .map(|t| t.path.file_name().unwrap().to_str().unwrap())
            .collect();
        assert_eq!(names, ["rollout-a.jsonl", "rollout-b.jsonl"]);
    }

    #[test]
    fn reads_the_folder_from_a_later_record_and_skips_malformed_lines() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a.jsonl");
        write_transcript(
            &path,
            &[
                "not json".into(),
                r#"{"type":"queue-operation"}"#.into(),
                r#"{"type":"user","cwd":"/work/app"}"#.into(),
            ],
            SystemTime::now(),
        );
        assert_eq!(
            read_transcript_cwd(&path, AgentSource::Claude),
            CwdRead::Found("/work/app".into())
        );
        assert_eq!(
            read_transcript_cwd(&dir.path().join("missing.jsonl"), AgentSource::Claude),
            CwdRead::NotFound
        );
    }

    #[test]
    fn codex_subagent_rollouts_are_excluded_even_when_later_records_name_a_folder() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("rollout-x.jsonl");
        write_transcript(
            &path,
            &[
                r#"{"type":"session_meta","payload":{"id":"x","source":{"subagent":{"thread_spawn":{}}}}}"#.into(),
                r#"{"type":"turn_context","payload":{"cwd":"/work/app"}}"#.into(),
            ],
            SystemTime::now(),
        );
        assert_eq!(read_transcript_cwd(&path, AgentSource::Codex), CwdRead::Excluded);
        // A plain interactive session names its folder in session_meta.
        let plain = dir.path().join("rollout-y.jsonl");
        write_transcript(
            &plain,
            &[r#"{"type":"session_meta","payload":{"id":"y","source":"cli","cwd":"/work/app"}}"#.into()],
            SystemTime::now(),
        );
        assert_eq!(
            read_transcript_cwd(&plain, AgentSource::Codex),
            CwdRead::Found("/work/app".into())
        );
    }

    #[test]
    fn thread_names_come_from_the_session_index() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(
            dir.path().join("session_index.jsonl"),
            "{\"id\":\"t1\",\"thread_name\":\"Named\"}\n",
        )
        .unwrap();
        assert_eq!(
            read_codex_thread_names(dir.path()).get("t1").map(String::as_str),
            Some("Named")
        );
        assert!(read_codex_thread_names(&dir.path().join("nowhere")).is_empty());
    }

    #[test]
    fn excludes_home_temp_downloads_codex_scratch_and_worktrees() {
        let home = Path::new("/Users/someone");
        assert!(is_excluded_project_path(Path::new("/"), home));
        assert!(is_excluded_project_path(home, home));
        assert!(is_excluded_project_path(Path::new("/private/tmp/work"), home));
        assert!(is_excluded_project_path(Path::new("/var/folders/xy/T/work"), home));
        assert!(is_excluded_project_path(Path::new("/Users/someone/Downloads/x"), home));
        assert!(is_excluded_project_path(
            Path::new("/Users/someone/Documents/Codex/2026/run"),
            home
        ));
        assert!(is_excluded_project_path(
            Path::new("/Users/someone/.claude/worktrees/fix"),
            home
        ));
        assert!(!is_excluded_project_path(
            Path::new("/Users/someone/Documents/app"),
            home
        ));
        assert!(!is_excluded_project_path(
            Path::new("/Users/someone/code/worktrees-app"),
            home
        ));
        assert!(!is_excluded_project_path(Path::new("/Users/someone/code/app"), home));
    }
}
