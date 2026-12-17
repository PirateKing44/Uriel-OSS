//! GitHub remote URL and pull request URL parsing, and validation of the
//! parts inlined into requests.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-github/src/urls.ts`.

use std::sync::LazyLock;

use aionui_api_types::{ChangeRequestRef, ForgeRepository};
use regex::Regex;

static SEGMENT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[A-Za-z0-9_.-]+$").unwrap());
static HTTP_REMOTE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^https?://(?:[^@/]+@)?([^/:]+(?::\d+)?)/(.+)$").unwrap());
static SSH_REMOTE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:ssh|git)://(?:[^@/]+@)?([^/:]+)(?::\d+)?/(.+)$").unwrap());
static SCP_REMOTE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(?:[^@/:]+@)?([^/:]+):(.+)$").unwrap());
static PULL_URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^https?://([^/]+)/([^/]+)/([^/]+)/pull/(\d+)(?:[/?#].*)?$").unwrap());

/// Host, owner and repository name addressed by a URL.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GitHubLocation {
    /// Lowercase host name.
    pub host: String,
    pub owner: String,
    /// Repository name without a `.git` suffix.
    pub name: String,
}

/// A pull request address parsed from a web URL.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedPullRequestUrl {
    pub location: GitHubLocation,
    pub number: u64,
}

/// Whether GitHub permits `value` as an owner or repository segment (and it is not a dot path).
pub fn is_segment(value: &str) -> bool {
    SEGMENT.is_match(value) && value != "." && value != ".."
}

/// Validate a pull request before its owner, name and number are inlined into
/// a GraphQL document, a `gh` argument or an API path.
pub fn checked_repository(reference: &ChangeRequestRef) -> Result<&ForgeRepository, String> {
    let ForgeRepository { owner, name, .. } = &reference.repository;
    if !is_segment(owner) || !is_segment(name) {
        return Err(format!("forge-github: invalid repository {owner}/{name}"));
    }
    if reference.number == 0 || reference.number > (1 << 53) {
        return Err(format!(
            "forge-github: invalid pull request number {}",
            reference.number
        ));
    }
    Ok(&reference.repository)
}

/// Parse a Git remote URL: `http(s)://[user@]host[:port]/owner/name`,
/// `ssh://` and `git://` forms, and scp-like `[user@]host:owner/name`, each
/// with an optional `.git` suffix or trailing slash. HTTP(S) ports belong to
/// the host identity; SSH and Git transport ports do not.
pub fn parse_remote_url(url: &str) -> Option<GitHubLocation> {
    let trimmed = url.trim();
    let captures = HTTP_REMOTE
        .captures(trimmed)
        .or_else(|| SSH_REMOTE.captures(trimmed))
        .or_else(|| {
            if trimmed.contains("://") {
                None
            } else {
                SCP_REMOTE.captures(trimmed)
            }
        })?;
    let (host, path) = (&captures[1], &captures[2]);
    let path = path.trim_end_matches('/');
    let path = match path.len().checked_sub(4) {
        Some(at) if path.is_char_boundary(at) && path[at..].eq_ignore_ascii_case(".git") => &path[..at],
        _ => path,
    };
    let parts: Vec<&str> = path.split('/').collect();
    let [owner, name] = parts[..] else {
        return None;
    };
    (is_segment(owner) && is_segment(name)).then(|| GitHubLocation {
        host: host.to_lowercase(),
        owner: owner.to_owned(),
        name: name.to_owned(),
    })
}

/// Parse a pull request web URL such as `https://github.com/owner/name/pull/12/files`.
pub fn parse_pull_request_url(url: &str) -> Option<ParsedPullRequestUrl> {
    let captures = PULL_URL.captures(url.trim())?;
    let number: u64 = captures[4].parse().ok()?;
    let (owner, name) = (&captures[2], &captures[3]);
    if !is_segment(owner) || !is_segment(name) || number == 0 || number > (1 << 53) {
        return None;
    }
    Some(ParsedPullRequestUrl {
        location: GitHubLocation {
            host: captures[1].to_lowercase(),
            owner: owner.to_owned(),
            name: name.to_owned(),
        },
        number,
    })
}

#[cfg(test)]
#[path = "urls_test.rs"]
mod tests;
