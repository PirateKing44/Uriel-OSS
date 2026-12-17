//! Git identity of a session folder, read straight from `.git` without
//! running `git`.
//!
//! Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/project/AgentSessionScanner.ts` (`readGitIdentities`),
//! `packages/shared/src/git.ts` (`parseOriginUrlFromGitConfig`,
//! `isBareGitConfig`, `normalizeGitRemoteUrl`) and
//! `packages/source-control-core/src/server/SourceControlProvider.ts`
//! (`repositoryPathFromRemoteUrl`).
//!
//! Not ported: t3's per-host spellings of a repository key (Azure DevOps) and
//! its blocked-file deadline, which exists to survive macOS privacy prompts on
//! `cat`; Uriel reads the files directly.

use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use regex::Regex;

/// Largest `.git` file read; git configs are small.
const MAX_GIT_FILE_BYTES: u64 = 1024 * 1024;

/// What `.git` says about a folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GitIdentity {
    /// No `.git` entry, or an unreadable pointer.
    NotGit,
    /// A linked worktree of another checkout; the checkout is offered instead.
    Worktree,
    /// A real checkout (or a bare repository's own worktree).
    Repository {
        /// Lower-case `host/owner/name` of the origin, `None` without a remote.
        remote_key: Option<String>,
        /// `owner/name` of the origin for display.
        repository: Option<String>,
    },
}

fn read_small(path: &Path) -> String {
    use std::io::Read;
    let Ok(file) = std::fs::File::open(path) else {
        return String::new();
    };
    let mut text = String::new();
    let _ = file.take(MAX_GIT_FILE_BYTES).read_to_string(&mut text);
    text
}

/// Resolve the git identity of `directory`.
pub fn read_git_identity(directory: &Path) -> GitIdentity {
    let git_path = directory.join(".git");
    let Ok(metadata) = std::fs::metadata(&git_path) else {
        return GitIdentity::NotGit;
    };
    let mut linked_worktree = false;
    let git_dir: PathBuf = if metadata.is_dir() {
        git_path
    } else {
        let pointer = read_small(&git_path);
        let Some(target) = pointer
            .lines()
            .find_map(|line| line.strip_prefix("gitdir:"))
            .map(str::trim)
            .filter(|target| !target.is_empty())
        else {
            return GitIdentity::NotGit;
        };
        let git_dir = directory.join(target);
        let is_worktree_dir = git_dir
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|name| name == "worktrees");
        if is_worktree_dir {
            let common = read_small(&git_dir.join("commondir"));
            let common = common.trim();
            if common.is_empty() {
                return GitIdentity::Worktree;
            }
            linked_worktree = true;
            git_dir.join(common)
        } else {
            git_dir
        }
    };
    let config = read_small(&git_dir.join("config"));
    // A bare repository has no main checkout, so its linked worktrees are
    // offered on their own.
    if linked_worktree && !is_bare_git_config(&config) {
        return GitIdentity::Worktree;
    }
    let origin = parse_origin_url_from_git_config(&config);
    GitIdentity::Repository {
        remote_key: origin.as_deref().map(normalize_git_remote_url),
        repository: repository_path_from_remote_url(origin.as_deref()),
    }
}

/// Logical config lines, with `\` continuations joined and comments left for
/// the caller; a quoted value that never closes is dropped.
fn git_config_lines(config: &str) -> Vec<String> {
    let mut lines = Vec::new();
    let mut pending = String::new();
    let mut quoted = false;
    for line in config.lines() {
        let mut continued = false;
        if line.ends_with('\\') || !pending.is_empty() {
            let mut chars = line.chars().peekable();
            while let Some(ch) = chars.next() {
                match ch {
                    '\\' => {
                        if chars.peek().is_none() {
                            continued = true;
                        } else {
                            chars.next();
                        }
                    }
                    '"' => quoted = !quoted,
                    '#' | ';' if !quoted => break,
                    _ => {}
                }
            }
        }
        if continued {
            pending.push_str(&line[..line.len() - 1]);
            continue;
        }
        if !quoted {
            lines.push(format!("{pending}{line}"));
        }
        pending.clear();
        quoted = false;
    }
    if !pending.is_empty() && !quoted {
        lines.push(pending);
    }
    lines
}

fn parse_git_config_value(raw: &str) -> String {
    let mut out = String::new();
    let mut quoted = false;
    let mut chars = raw.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '\\' if chars.peek().is_some() => out.push(chars.next().unwrap_or_default()),
            '"' => quoted = !quoted,
            '#' | ';' if !quoted => break,
            _ => out.push(ch),
        }
    }
    out.trim().to_owned()
}

/// Git's boolean parser: words, or integers inside the signed 32-bit range.
fn is_true_git_config_value(value: &str) -> bool {
    if matches!(value, "true" | "yes" | "on") {
        return true;
    }
    static NUMERIC: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^([+-]?)(0x[0-9a-f]+|0[0-7]*|[1-9][0-9]*)([kmg]?)$").expect("static regex"));
    let Some(caps) = NUMERIC.captures(value) else {
        return false;
    };
    let digits = &caps[2];
    let magnitude: i128 = if let Some(hex) = digits.strip_prefix("0x") {
        i128::from_str_radix(hex, 16).unwrap_or(i128::MAX)
    } else if digits.starts_with('0') {
        i128::from_str_radix(digits, 8).unwrap_or(i128::MAX)
    } else {
        digits.parse().unwrap_or(i128::MAX)
    };
    let scale: i128 = match &caps[3] {
        "k" => 1024,
        "m" => 1024 * 1024,
        "g" => 1024 * 1024 * 1024,
        _ => 1,
    };
    let sign = if &caps[1] == "-" { -1 } else { 1 };
    let number = magnitude.saturating_mul(scale).saturating_mul(sign);
    number != 0 && (-2_147_483_648..=2_147_483_647).contains(&number)
}

/// `core.bare` is set to a true value.
pub fn is_bare_git_config(config: &str) -> bool {
    static HEADER: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\[\s*([^\]]*?)\s*\](.*)$").expect("static regex"));
    static BARE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)^bare\s*(?:=(.*)|[#;].*)?$").expect("static regex"));
    let mut in_core = false;
    let mut bare = false;
    for raw in git_config_lines(config) {
        let mut line = raw.trim().to_owned();
        // Git accepts the first setting on the section header's own line.
        if let Some(header) = HEADER.captures(&line) {
            in_core = header[1].eq_ignore_ascii_case("core");
            line = header[2].trim().to_owned();
        }
        if !in_core {
            continue;
        }
        let Some(caps) = BARE.captures(&line) else {
            continue;
        };
        let value = match caps.get(1) {
            None => "true".to_owned(),
            Some(value) => parse_git_config_value(value.as_str()).to_lowercase(),
        };
        bare = is_true_git_config_value(&value);
    }
    bare
}

/// The `origin` remote's URL, else the first remote's.
pub fn parse_origin_url_from_git_config(config: &str) -> Option<String> {
    static HEADER: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?i)^\[\s*remote(?:\s+"([^"]+)"|\.([^\]\s]+))\s*\](.*)$"#).expect("static regex")
    });
    static URL: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^url\s*=\s*(.*)$").expect("static regex"));
    static CONTINUATION: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\\\r?\n[ \t]*").expect("static regex"));
    let joined = CONTINUATION.replace_all(config, "");
    let mut section: Option<String> = None;
    let mut origin: Option<String> = None;
    let mut first_remote: Option<String> = None;
    for raw in joined.lines() {
        let mut line = raw.trim().to_owned();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        // Git preserves case in quoted remote subsections but lowercases
        // legacy dotted ones.
        if let Some(header) = HEADER.captures(&line) {
            section = header
                .get(1)
                .map(|quoted| quoted.as_str().to_owned())
                .or_else(|| header.get(2).map(|dotted| dotted.as_str().to_lowercase()));
            line = header[3].trim().to_owned();
        } else if line.starts_with('[') {
            section = None;
            continue;
        }
        let Some(section) = section.as_deref() else {
            continue;
        };
        let Some(caps) = URL.captures(&line) else {
            continue;
        };
        let url = parse_git_config_value(&caps[1]);
        if url.is_empty() {
            continue;
        }
        if section == "origin" {
            origin.get_or_insert(url);
        } else {
            first_remote.get_or_insert(url);
        }
    }
    origin.or(first_remote)
}

fn lower_case_remote(value: &str) -> String {
    let trimmed = value.trim().trim_end_matches('/');
    let without_suffix = if trimmed.len() >= 4 && trimmed[trimmed.len() - 4..].eq_ignore_ascii_case(".git") {
        &trimmed[..trimmed.len() - 4]
    } else {
        trimmed
    };
    without_suffix.to_lowercase()
}

/// Host and repository path a remote names, lower case and without a port, or
/// `None` for a remote that names no host (a local path).
pub fn parse_git_remote_repository(value: &str) -> Option<(String, String)> {
    static SCHEME: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^(?:ssh|https?|git)://").expect("static regex"));
    static DRIVE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[a-z]:").expect("static regex"));
    static SCP: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)^(?:[a-z0-9._-]+@)?([^@:/\\\s]+):/?([^/\s]+(?:/[^/\s]+)+)$").expect("static regex")
    });
    let normalized = lower_case_remote(value);
    if SCHEME.is_match(&normalized) {
        let url = url::Url::parse(&normalized).ok()?;
        let segments: Vec<&str> = url.path().split('/').filter(|segment| !segment.is_empty()).collect();
        let host = url.host_str()?;
        return (!host.is_empty() && segments.len() > 1).then(|| (host.to_owned(), segments.join("/")));
    }
    // A userless one-letter prefix is a Windows drive, not an SCP host.
    if DRIVE.is_match(&normalized) {
        return None;
    }
    let caps = SCP.captures(&normalized)?;
    Some((caps[1].to_owned(), caps[2].to_owned()))
}

/// `host/path` for a remote that names a host, otherwise the remote itself,
/// lower case.
pub fn normalize_git_remote_url(value: &str) -> String {
    match parse_git_remote_repository(value) {
        Some((host, path)) => format!("{host}/{path}"),
        None => lower_case_remote(value),
    }
}

/// `owner/name` (any depth) of a remote URL, for display.
pub fn repository_path_from_remote_url(url: Option<&str>) -> Option<String> {
    // user@host:path, host:path (not `host::`), or scheme://host/path.
    static PREFIX: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?iu)^(?:(?:ssh|https?|git)://[^/]+/|[^@/\s]+@[^:/\s]+:|[^@:/\\\s]{2,}:)").expect("static regex")
    });
    let trimmed = url?.trim();
    if trimmed.is_empty() {
        return None;
    }
    let prefix = PREFIX.find(trimmed)?;
    let rest = &trimmed[prefix.end()..];
    if rest.starts_with(':') {
        return None;
    }
    let rest = rest.trim_end_matches('/');
    let rest = if rest.len() >= 4 && rest[rest.len() - 4..].eq_ignore_ascii_case(".git") {
        &rest[..rest.len() - 4]
    } else {
        rest
    };
    let valid = rest.split('/').count() >= 2
        && rest
            .split('/')
            .all(|segment| !segment.is_empty() && !segment.chars().any(char::is_whitespace));
    valid.then(|| rest.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn write(path: &Path, text: &str) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    }

    #[test]
    fn reads_the_origin_of_real_checkouts_and_skips_linked_worktrees() {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("repo");
        write(
            &repo.join(".git/config"),
            "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = git@github.com:pingdotgg/t3code.git\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n",
        );
        let worktree_git_dir = repo.join(".git/worktrees/wt");
        write(&worktree_git_dir.join("commondir"), "../..\n");
        let worktree = dir.path().join("worktree");
        write(
            &worktree.join(".git"),
            &format!("gitdir: {}\n", worktree_git_dir.display()),
        );
        let no_remote = dir.path().join("noremote");
        write(&no_remote.join(".git/config"), "[core]\n");
        let submodule_git_dir = repo.join(".git/modules/vendor");
        write(
            &submodule_git_dir.join("config"),
            "[remote \"origin\"]\n\turl = ssh://gitlab.com/pingdotgg/libs/vendor.git\n",
        );
        let submodule = dir.path().join("submodule");
        write(
            &submodule.join(".git"),
            &format!("gitdir: {}\n", submodule_git_dir.display()),
        );
        let plain = dir.path().join("plain");
        fs::create_dir_all(&plain).unwrap();

        assert_eq!(
            read_git_identity(&repo),
            GitIdentity::Repository {
                remote_key: Some("github.com/pingdotgg/t3code".into()),
                repository: Some("pingdotgg/t3code".into()),
            }
        );
        assert_eq!(read_git_identity(&worktree), GitIdentity::Worktree);
        assert_eq!(
            read_git_identity(&no_remote),
            GitIdentity::Repository {
                remote_key: None,
                repository: None
            }
        );
        assert_eq!(
            read_git_identity(&submodule),
            GitIdentity::Repository {
                remote_key: Some("gitlab.com/pingdotgg/libs/vendor".into()),
                repository: Some("pingdotgg/libs/vendor".into()),
            }
        );
        assert_eq!(read_git_identity(&plain), GitIdentity::NotGit);
    }

    #[test]
    fn offers_a_bare_repositorys_worktrees_on_their_own() {
        let dir = tempfile::tempdir().unwrap();
        let bare = dir.path().join("bare");
        let bare_git = bare.join(".git");
        write(
            &bare_git.join("config"),
            "[core] bare = \"true\" ; bare repository\n[remote \"origin\"]\nurl = git@github.com:pingdotgg/t3code.git\n",
        );
        let dev = bare.join("dev");
        let git_dir = bare_git.join("worktrees/dev");
        write(&git_dir.join("commondir"), "../..\n");
        write(&dev.join(".git"), &format!("gitdir: {}\n", git_dir.display()));

        assert_eq!(
            read_git_identity(&dev),
            GitIdentity::Repository {
                remote_key: Some("github.com/pingdotgg/t3code".into()),
                repository: Some("pingdotgg/t3code".into()),
            }
        );
    }

    #[test]
    fn a_worktree_pointer_without_commondir_is_a_worktree() {
        let dir = tempfile::tempdir().unwrap();
        let git_dir = dir.path().join("main/.git/worktrees/x");
        fs::create_dir_all(&git_dir).unwrap();
        let folder = dir.path().join("x");
        write(&folder.join(".git"), &format!("gitdir: {}\n", git_dir.display()));
        assert_eq!(read_git_identity(&folder), GitIdentity::Worktree);
        // An empty pointer file is not git at all.
        let broken = dir.path().join("broken");
        write(&broken.join(".git"), "garbage\n");
        assert_eq!(read_git_identity(&broken), GitIdentity::NotGit);
    }

    #[test]
    fn bare_config_values_follow_git_booleans() {
        assert!(is_bare_git_config("[core]\nbare\n"));
        assert!(is_bare_git_config("[core]\nbare = yes\n"));
        assert!(is_bare_git_config("[core]\nbare = 2\n"));
        assert!(!is_bare_git_config("[core]\nbare = false\n"));
        assert!(!is_bare_git_config("[core]\nbare = 0\n"));
        assert!(!is_bare_git_config("[other]\nbare = true\n"));
    }

    #[test]
    fn origin_wins_over_other_remotes_and_urls_normalise() {
        let config = "[remote \"upstream\"]\n\turl = https://github.com/a/b.git\n[remote \"origin\"]\n\turl = git@github.com:Owner/Repo.git\n";
        let origin = parse_origin_url_from_git_config(config).unwrap();
        assert_eq!(origin, "git@github.com:Owner/Repo.git");
        assert_eq!(normalize_git_remote_url(&origin), "github.com/owner/repo");
        assert_eq!(
            repository_path_from_remote_url(Some(&origin)).as_deref(),
            Some("Owner/Repo")
        );
        assert_eq!(
            parse_origin_url_from_git_config("[remote \"upstream\"]\nurl = https://h.com/a/b\n").as_deref(),
            Some("https://h.com/a/b")
        );
        assert_eq!(parse_origin_url_from_git_config("[core]\n"), None);
        // Same repository over https and ssh groups together.
        assert_eq!(
            normalize_git_remote_url("https://github.com/Owner/Repo.git"),
            normalize_git_remote_url("ssh://git@github.com/owner/repo")
        );
        assert_eq!(normalize_git_remote_url("/srv/git/local.git"), "/srv/git/local");
        assert_eq!(repository_path_from_remote_url(Some("/srv/git/local.git")), None);
    }
}
