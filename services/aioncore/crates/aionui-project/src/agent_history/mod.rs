//! Claude Code and Codex session history on the host: discovery, parsing and
//! the recent-thread selection the importer uses.
//!
//! Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/project/AgentSessionScanner.ts` (`recentThreads` /
//! `prepareRecentThreads`). The submodules name the other upstream functions
//! they carry. Everything here is read-only blocking file IO; callers run it
//! on a blocking thread.

mod discover;
mod git_identity;
mod transcript;

use std::collections::HashSet;
use std::path::Path;

pub use discover::{
    AgentHomes, CwdRead, MAX_TRANSCRIPTS_PER_SOURCE, TranscriptFile, discover_claude_transcripts,
    discover_codex_transcripts, is_excluded_project_path, read_codex_thread_names, read_transcript_cwd,
};
pub use git_identity::{GitIdentity, read_git_identity};
pub use transcript::{
    AgentSource, AgentThread, MAX_IMPORTED_MESSAGES, MessageRole, ThreadMessage, TranscriptInput, parse_transcript,
};

/// Only sessions this recent are imported.
pub const RECENT_THREAD_WINDOW_MS: i64 = 30 * 24 * 60 * 60 * 1000;
/// Transcripts imported per project.
pub const MAX_IMPORT_TRANSCRIPTS: usize = 100;
/// Bytes of transcripts read per project.
pub const MAX_IMPORT_BYTES: u64 = 1024 * 1024 * 1024;
/// Largest single transcript read into memory. t3 allows 4 GiB; Uriel reads the
/// file whole, so it stops lower.
pub const MAX_IMPORTED_TRANSCRIPT_BYTES: u64 = 64 * 1024 * 1024;

/// A session ready to become a Uriel conversation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImportableThread {
    pub thread: AgentThread,
    pub transcript: TranscriptFile,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RecentThreads {
    /// Newest first.
    pub threads: Vec<ImportableThread>,
    /// Sessions in this folder that could not be read or had nothing to import.
    pub skipped: usize,
}

fn same_folder(a: &Path, b: &Path) -> bool {
    match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
        (Ok(a), Ok(b)) => a == b,
        _ => a == b,
    }
}

/// Sessions run in `workspace_root` within the last 30 days, parsed and
/// de-duplicated by session id.
pub fn recent_threads(homes: &AgentHomes, user_home: &Path, workspace_root: &Path, now_ms: i64) -> RecentThreads {
    let mut result = RecentThreads::default();
    let root = std::fs::canonicalize(workspace_root).unwrap_or_else(|_| workspace_root.to_path_buf());
    if is_excluded_project_path(&root, user_home) || is_excluded_project_path(workspace_root, user_home) {
        return result;
    }
    let cutoff = now_ms - RECENT_THREAD_WINDOW_MS;
    let (claude, _) = discover_claude_transcripts(&homes.claude);
    let (codex, _) = discover_codex_transcripts(&homes.codex);

    let mut eligible: Vec<(AgentSource, TranscriptFile)> = claude
        .into_iter()
        .map(|file| (AgentSource::Claude, file))
        .chain(codex.into_iter().map(|file| (AgentSource::Codex, file)))
        .filter(|(_, file)| file.mtime_ms >= cutoff && file.mtime_ms <= now_ms && file.size > 0)
        .filter(|(source, file)| match read_transcript_cwd(&file.path, *source) {
            CwdRead::Found(cwd) => Path::new(cwd.trim()).is_absolute() && same_folder(Path::new(cwd.trim()), &root),
            CwdRead::Excluded | CwdRead::NotFound => false,
        })
        .collect();
    eligible.sort_by(|a, b| b.1.mtime_ms.cmp(&a.1.mtime_ms).then_with(|| a.1.path.cmp(&b.1.path)));

    let codex_names = read_codex_thread_names(&homes.codex);
    let mut seen: HashSet<(AgentSource, String)> = HashSet::new();
    let mut bytes_remaining = MAX_IMPORT_BYTES;
    let mut transcripts_remaining = MAX_IMPORT_TRANSCRIPTS;
    for (source, file) in eligible {
        if transcripts_remaining == 0 || file.size > MAX_IMPORTED_TRANSCRIPT_BYTES || file.size > bytes_remaining {
            result.skipped += 1;
            continue;
        }
        transcripts_remaining -= 1;
        bytes_remaining -= file.size;
        let Ok(bytes) = std::fs::read(&file.path) else {
            result.skipped += 1;
            continue;
        };
        let contents = String::from_utf8_lossy(&bytes);
        let stem = file.path.file_stem().and_then(|stem| stem.to_str()).unwrap_or_default();
        let Some(mut thread) = parse_transcript(&TranscriptInput {
            source,
            fallback_session_id: stem,
            last_active_ms: file.mtime_ms,
            contents: &contents,
        }) else {
            result.skipped += 1;
            continue;
        };
        // A copied or resumed session can repeat; keep the newest only.
        if !seen.insert((source, thread.session_id.clone())) {
            continue;
        }
        if source == AgentSource::Codex
            && let Some(name) = codex_names.get(&thread.session_id)
        {
            thread.title.clone_from(name);
        }
        result.threads.push(ImportableThread {
            thread,
            transcript: file,
        });
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::fs;
    use std::time::{Duration, SystemTime};

    const DAY: u64 = 24 * 60 * 60;

    fn now_ms() -> i64 {
        i64::try_from(
            SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_millis(),
        )
        .unwrap()
    }

    fn write(path: &Path, lines: &[String], age_secs: u64) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, lines.join("\n")).unwrap();
        fs::File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_modified(SystemTime::now() - Duration::from_secs(age_secs))
            .unwrap();
    }

    fn claude_lines(cwd: &Path, session: &str, prompt: &str) -> Vec<String> {
        vec![
            json!({"type":"user","cwd":cwd,"sessionId":session,"message":{"content":prompt}}).to_string(),
            json!({"type":"assistant","cwd":cwd,"sessionId":session,"message":{"content":"Done"}}).to_string(),
        ]
    }

    fn codex_lines(cwd: &Path, session: &str, prompt: &str) -> Vec<String> {
        vec![
            json!({"type":"session_meta","payload":{"id":session,"cwd":cwd}}).to_string(),
            json!({"type":"event_msg","payload":{"type":"user_message","message":prompt}}).to_string(),
        ]
    }

    fn fixture() -> (tempfile::TempDir, AgentHomes, std::path::PathBuf, std::path::PathBuf) {
        // Outside the system temp dir, which is an excluded folder.
        let base = std::env::current_dir()
            .unwrap()
            .join("target")
            .join("agent-history-tests");
        fs::create_dir_all(&base).unwrap();
        let home = tempfile::tempdir_in(base).unwrap();
        let project = home.path().join("code/app");
        let other = home.path().join("code/other");
        fs::create_dir_all(&project).unwrap();
        fs::create_dir_all(&other).unwrap();
        let homes = AgentHomes {
            claude: home.path().join(".claude"),
            codex: home.path().join(".codex"),
        };
        (home, homes, project, other)
    }

    #[test]
    fn imports_recent_sessions_of_the_selected_project_only() {
        let (home, homes, project, other) = fixture();
        write(
            &homes
                .claude
                .join("projects/-app/11111111-1111-4111-8111-111111111111.jsonl"),
            &claude_lines(&project, "11111111-1111-4111-8111-111111111111", "Fix login"),
            3_600,
        );
        write(
            &homes.claude.join("projects/-app/old.jsonl"),
            &claude_lines(&project, "22222222-2222-4222-8222-222222222222", "Too old"),
            40 * DAY,
        );
        write(
            &homes.claude.join("projects/-other/other.jsonl"),
            &claude_lines(&other, "33333333-3333-4333-8333-333333333333", "Elsewhere"),
            3_600,
        );
        write(
            &homes
                .codex
                .join("sessions/2026/11/08/rollout-2026-11-08T10-00-00-abc.jsonl"),
            &codex_lines(&project, "thread-codex-1", "Add tests"),
            60,
        );
        fs::write(
            homes.codex.join("session_index.jsonl"),
            "{\"id\":\"thread-codex-1\",\"thread_name\":\"Test work\"}\n",
        )
        .unwrap();

        let recent = recent_threads(&homes, home.path(), &project, now_ms());

        assert_eq!(recent.skipped, 0);
        let summary: Vec<_> = recent
            .threads
            .iter()
            .map(|t| (t.thread.source, t.thread.session_id.as_str(), t.thread.title.as_str()))
            .collect();
        assert_eq!(
            summary,
            [
                (AgentSource::Codex, "thread-codex-1", "Test work"),
                (AgentSource::Claude, "11111111-1111-4111-8111-111111111111", "Fix login"),
            ]
        );
    }

    #[test]
    fn duplicate_session_ids_import_once_and_unparseable_sessions_count_as_skipped() {
        let (home, homes, project, _) = fixture();
        let id = "44444444-4444-4444-8444-444444444444";
        write(
            &homes.claude.join("projects/-app/a.jsonl"),
            &claude_lines(&project, id, "Original"),
            7_200,
        );
        write(
            &homes.claude.join("projects/-app/b.jsonl"),
            &claude_lines(&project, id, "Copy"),
            60,
        );
        write(
            &homes.claude.join("projects/-app/empty-chat.jsonl"),
            &[json!({"type":"assistant","cwd":project,"message":{"content":"No user turn"}}).to_string()],
            60,
        );

        let recent = recent_threads(&homes, home.path(), &project, now_ms());

        assert_eq!(recent.threads.len(), 1);
        assert_eq!(recent.threads[0].thread.title, "Copy");
        assert_eq!(recent.skipped, 1);
    }

    #[test]
    fn excluded_workspaces_import_nothing() {
        let (home, homes, _, _) = fixture();
        write(
            &homes.claude.join("projects/-h/a.jsonl"),
            &claude_lines(home.path(), "s", "In home"),
            60,
        );
        assert!(
            recent_threads(&homes, home.path(), home.path(), now_ms())
                .threads
                .is_empty()
        );
    }
}
