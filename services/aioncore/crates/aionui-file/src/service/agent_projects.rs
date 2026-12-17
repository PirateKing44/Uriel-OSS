//! Agent session scan behind `GET /api/fs/agent-projects`.
//!
//! Finds the folders the host user recently worked in with Claude Code or
//! Codex, so first-run onboarding can offer them as projects. Read-only: it
//! never imports or changes the transcripts, and reads only the leading
//! records of each one to find its working directory.
//!
//! Discovery, the exclusions and git identity come from
//! `aionui_project::agent_history`, ported from t3code (MIT, © 2026 T3 Tools
//! Inc., commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`,
//! `apps/server/src/project/AgentSessionScanner.ts`). Like t3, linked git
//! worktrees are not offered (their checkout is), codex subagent rollouts are
//! ignored, and a folder carries its origin remote so the client can group
//! clones of one repository.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};

use aionui_project::agent_history::{
    AgentHomes, AgentSource, CwdRead, GitIdentity, TranscriptFile, discover_claude_transcripts,
    discover_codex_transcripts, is_excluded_project_path, read_git_identity, read_transcript_cwd,
};

use crate::types::{AgentGitIdentity, AgentProjectCandidate, AgentProjectScan, AgentSessionSource};

/// Folders returned, most recently used first.
const MAX_CANDIDATES: usize = 200;

#[derive(Default)]
struct Group {
    sources: BTreeSet<AgentSessionSource>,
    session_count: u32,
    last_active_ms: Option<u64>,
}

fn session_source(source: AgentSource) -> AgentSessionSource {
    match source {
        AgentSource::Claude => AgentSessionSource::Claude,
        AgentSource::Codex => AgentSessionSource::Codex,
    }
}

/// Scan the host's agent homes (`CLAUDE_CONFIG_DIR` / `CODEX_HOME`, else under
/// `home`) and group transcripts by folder.
pub(crate) fn scan_agent_projects_sync(home: &Path) -> AgentProjectScan {
    scan_agent_projects_in(home, &AgentHomes::resolve(home))
}

fn scan_agent_projects_in(home: &Path, homes: &AgentHomes) -> AgentProjectScan {
    let mut truncated = false;
    let mut groups: HashMap<PathBuf, Group> = HashMap::new();

    let (claude, claude_truncated) = discover_claude_transcripts(&homes.claude);
    let (codex, codex_truncated) = discover_codex_transcripts(&homes.codex);
    truncated |= claude_truncated || codex_truncated;
    collect(&mut groups, claude, AgentSource::Claude);
    collect(&mut groups, codex, AgentSource::Codex);

    let home_canonical = std::fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
    let mut candidates: Vec<AgentProjectCandidate> = groups
        .into_iter()
        .filter_map(|(cwd, group)| candidate_for(&cwd, group, &home_canonical))
        .collect();
    // The same folder can be reached through a symlink and its target; keep
    // one row per canonical folder.
    candidates.sort_by(|a, b| a.path.cmp(&b.path).then(b.last_active_ms.cmp(&a.last_active_ms)));
    candidates.dedup_by(|later, kept| {
        if later.path != kept.path {
            return false;
        }
        kept.session_count += later.session_count;
        kept.sources.extend(later.sources.iter().copied());
        kept.sources.sort();
        kept.sources.dedup();
        true
    });
    candidates.sort_by(|a, b| {
        b.last_active_ms
            .cmp(&a.last_active_ms)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    if candidates.len() > MAX_CANDIDATES {
        candidates.truncate(MAX_CANDIDATES);
        truncated = true;
    }
    AgentProjectScan { candidates, truncated }
}

fn collect(groups: &mut HashMap<PathBuf, Group>, transcripts: Vec<TranscriptFile>, source: AgentSource) {
    for transcript in transcripts {
        let CwdRead::Found(cwd) = read_transcript_cwd(&transcript.path, source) else {
            continue;
        };
        let group = groups.entry(PathBuf::from(cwd.trim())).or_default();
        group.sources.insert(session_source(source));
        group.session_count = group.session_count.saturating_add(1);
        group.last_active_ms = group.last_active_ms.max(u64::try_from(transcript.mtime_ms).ok());
    }
}

fn candidate_for(cwd: &Path, group: Group, home: &Path) -> Option<AgentProjectCandidate> {
    if !cwd.is_absolute() {
        return None;
    }
    let canonical = std::fs::canonicalize(cwd).ok()?;
    if !canonical.is_dir() || is_excluded(&canonical, home) {
        return None;
    }
    let git = match read_git_identity(&canonical) {
        // Offer the main checkout, not each linked worktree of it.
        GitIdentity::Worktree => return None,
        GitIdentity::NotGit => None,
        GitIdentity::Repository { remote_key, repository } => Some(AgentGitIdentity { remote_key, repository }),
    };
    let path = display_path(&canonical);
    let name = canonical
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| path.clone());
    Some(AgentProjectCandidate {
        is_git: git.is_some(),
        git,
        path,
        name,
        sources: group.sources.into_iter().collect(),
        session_count: group.session_count,
        last_active_ms: group.last_active_ms,
    })
}

fn is_excluded(path: &Path, home: &Path) -> bool {
    is_excluded_project_path(path, home)
}

fn display_path(path: &Path) -> String {
    crate::path_safety::strip_verbatim_prefix(&path.to_string_lossy())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::{self, File};
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    /// Scan with the default layout under `home`, ignoring the host's
    /// `CLAUDE_CONFIG_DIR` / `CODEX_HOME`.
    fn scan_agent_projects_sync(home: &Path) -> AgentProjectScan {
        scan_agent_projects_in(
            home,
            &AgentHomes {
                claude: home.join(".claude"),
                codex: home.join(".codex"),
            },
        )
    }

    fn epoch_ms(time: SystemTime) -> u64 {
        u64::try_from(time.duration_since(UNIX_EPOCH).unwrap().as_millis()).unwrap()
    }

    fn write_transcript(path: &Path, lines: &[String], modified: SystemTime) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, lines.join("\n")).unwrap();
        File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_modified(modified)
            .unwrap();
    }

    fn claude_record(cwd: &Path) -> String {
        serde_json::json!({ "type": "user", "cwd": cwd.to_str().unwrap() }).to_string()
    }

    fn codex_record(cwd: &Path) -> String {
        serde_json::json!({ "type": "session_meta", "payload": { "id": "x", "cwd": cwd.to_str().unwrap() } })
            .to_string()
    }

    /// A home with its own project folders, outside the system temp dir so
    /// the temp-folder exclusion does not hide them.
    fn fake_home() -> tempfile::TempDir {
        let base = std::env::current_dir()
            .unwrap()
            .join("target")
            .join("agent-projects-tests");
        fs::create_dir_all(&base).unwrap();
        tempfile::tempdir_in(base).unwrap()
    }

    #[test]
    fn groups_claude_and_codex_sessions_by_folder_newest_first() {
        let home = fake_home();
        let alpha = home.path().join("code/alpha");
        let beta = home.path().join("code/beta");
        fs::create_dir_all(alpha.join(".git")).unwrap();
        fs::create_dir_all(&beta).unwrap();
        let now = SystemTime::now();
        let older = now - Duration::from_secs(3_600);

        let claude = home.path().join(".claude/projects");
        // The folder is on the third record, after Claude Code's bookkeeping rows.
        write_transcript(
            &claude.join("-code-alpha/one.jsonl"),
            &[
                r#"{"type":"bridge-session"}"#.into(),
                r#"{"type":"queue-operation"}"#.into(),
                claude_record(&alpha),
            ],
            older,
        );
        write_transcript(&claude.join("-code-alpha/two.jsonl"), &[claude_record(&alpha)], older);
        write_transcript(
            &home.path().join(".codex/sessions/2026/10/30/rollout-a.jsonl"),
            &[codex_record(&beta), r#"{"type":"event_msg"}"#.into()],
            now,
        );
        write_transcript(
            &home.path().join(".codex/sessions/2026/10/29/rollout-b.jsonl"),
            &[codex_record(&alpha)],
            older,
        );

        let scan = scan_agent_projects_sync(home.path());

        assert!(!scan.truncated);
        let names: Vec<&str> = scan.candidates.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names, ["beta", "alpha"]);
        let beta_row = &scan.candidates[0];
        assert_eq!(beta_row.sources, [AgentSessionSource::Codex]);
        assert_eq!(beta_row.session_count, 1);
        assert!(!beta_row.is_git);
        assert_eq!(beta_row.last_active_ms.unwrap() / 1000, epoch_ms(now) / 1000);
        let alpha_row = &scan.candidates[1];
        assert_eq!(
            alpha_row.sources,
            [AgentSessionSource::Claude, AgentSessionSource::Codex]
        );
        assert_eq!(alpha_row.session_count, 3);
        assert!(alpha_row.is_git);
        assert_eq!(alpha_row.path, display_path(&fs::canonicalize(&alpha).unwrap()));
    }

    #[test]
    fn skips_missing_folders_home_worktrees_and_unreadable_records() {
        let home = fake_home();
        let kept = home.path().join("kept");
        let worktree = home.path().join("repo/worktrees/feature");
        fs::create_dir_all(&kept).unwrap();
        fs::create_dir_all(&worktree).unwrap();
        let now = SystemTime::now();
        let claude = home.path().join(".claude/projects");

        write_transcript(&claude.join("a/home.jsonl"), &[claude_record(home.path())], now);
        write_transcript(
            &claude.join("a/gone.jsonl"),
            &[claude_record(&home.path().join("gone"))],
            now,
        );
        write_transcript(&claude.join("a/tree.jsonl"), &[claude_record(&worktree)], now);
        write_transcript(
            &claude.join("a/relative.jsonl"),
            &[r#"{"cwd":"relative/dir"}"#.into()],
            now,
        );
        write_transcript(&claude.join("a/garbage.jsonl"), &["not json".into(), "{".into()], now);
        write_transcript(&claude.join("a/kept.jsonl"), &[claude_record(&kept)], now);
        write_transcript(&claude.join("a/notes.txt"), &[claude_record(&worktree)], now);
        // Codex rows other than session_meta never name the session folder.
        write_transcript(
            &home.path().join(".codex/sessions/2026/10/30/rollout.jsonl"),
            &[serde_json::json!({ "type": "turn_context", "payload": { "cwd": worktree } }).to_string()],
            now,
        );

        let scan = scan_agent_projects_sync(home.path());

        let names: Vec<&str> = scan.candidates.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names, ["kept"]);
    }

    #[test]
    fn empty_home_returns_no_candidates() {
        let home = fake_home();
        let scan = scan_agent_projects_sync(home.path());
        assert!(scan.candidates.is_empty());
        assert!(!scan.truncated);
    }

    #[test]
    fn excludes_temp_folders_and_root() {
        let home = Path::new("/Users/someone");
        assert!(is_excluded(Path::new("/"), home));
        assert!(is_excluded(home, home));
        assert!(is_excluded(Path::new("/private/tmp/work"), home));
        assert!(is_excluded(Path::new("/var/folders/xy/T/work"), home));
        assert!(is_excluded(Path::new("/Users/someone/.claude/worktrees/fix"), home));
        assert!(!is_excluded(Path::new("/Users/someone/code/worktrees-app"), home));
        assert!(!is_excluded(Path::new("/Users/someone/code/app"), home));
    }

    #[test]
    fn reports_the_origin_skips_linked_worktrees_and_subagent_rollouts() {
        let home = fake_home();
        let repo = home.path().join("code/repo");
        let linked = home.path().join("code/repo-wt");
        let plain = home.path().join("code/plain");
        let sub = home.path().join("code/sub");
        fs::create_dir_all(repo.join(".git")).unwrap();
        fs::write(
            repo.join(".git/config"),
            "[remote \"origin\"]\n\turl = git@github.com:pingdotgg/t3code.git\n",
        )
        .unwrap();
        let wt_git = repo.join(".git/worktrees/wt");
        fs::create_dir_all(&wt_git).unwrap();
        fs::write(wt_git.join("commondir"), "../..\n").unwrap();
        fs::create_dir_all(&linked).unwrap();
        fs::write(linked.join(".git"), format!("gitdir: {}\n", wt_git.display())).unwrap();
        fs::create_dir_all(&plain).unwrap();
        fs::create_dir_all(&sub).unwrap();
        let now = SystemTime::now();
        let claude = home.path().join(".claude/projects");
        write_transcript(&claude.join("a/repo.jsonl"), &[claude_record(&repo)], now);
        write_transcript(&claude.join("a/linked.jsonl"), &[claude_record(&linked)], now);
        write_transcript(&claude.join("a/plain.jsonl"), &[claude_record(&plain)], now);
        write_transcript(
            &home.path().join(".codex/sessions/2026/10/30/rollout-s.jsonl"),
            &[serde_json::json!({
                "type": "session_meta",
                "payload": { "id": "s", "cwd": sub.to_str().unwrap(), "source": { "subagent": {} } }
            })
            .to_string()],
            now,
        );

        let scan = scan_agent_projects_sync(home.path());

        let names: Vec<&str> = scan.candidates.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names.len(), 2, "{names:?}");
        let repo_row = scan.candidates.iter().find(|c| c.name == "repo").unwrap();
        assert_eq!(
            repo_row.git,
            Some(AgentGitIdentity {
                remote_key: Some("github.com/pingdotgg/t3code".into()),
                repository: Some("pingdotgg/t3code".into()),
            })
        );
        let plain_row = scan.candidates.iter().find(|c| c.name == "plain").unwrap();
        assert!(plain_row.git.is_none() && !plain_row.is_git);
    }

    #[test]
    fn uses_the_configured_agent_homes() {
        let home = fake_home();
        let project = home.path().join("code/app");
        fs::create_dir_all(&project).unwrap();
        let custom = home.path().join("custom-claude");
        write_transcript(
            &custom.join("projects/x/a.jsonl"),
            &[claude_record(&project)],
            SystemTime::now(),
        );
        let scan = scan_agent_projects_in(
            home.path(),
            &AgentHomes {
                claude: custom,
                codex: home.path().join("no-codex"),
            },
        );
        assert_eq!(scan.candidates.len(), 1);
    }
}
