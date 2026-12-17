//! Recognition of shell commands and output that bind pull requests to a conversation.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-session/src/commands.ts`.
//!
//! Differences from upstream: `commandOf` is replaced by
//! [`crate::tool_calls`] (Uriel stores tool calls as message rows, not as
//! `bash` events), and [`unwrap_shell_wrapper`] strips the
//! `/bin/zsh -lc '<script>'` wrapper Codex puts around commands. Rust `regex`
//! has no look-ahead, so the URL pattern consumes the delimiter after the
//! number instead of asserting it.

use std::sync::LazyLock;

use regex::Regex;

use crate::references::gh_references;
use crate::shell::{Token, tokenize};

/// One branch a `git push` output reported as updated.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PushedRef {
    /// Remote as `git push` printed it after `To`.
    pub remote: String,
    /// Branch name on the remote.
    pub branch: String,
}

/// How the URLs a command prints bind to the conversation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UrlEvidence {
    /// `gh pr create`: every pull request URL in the output.
    Created,
    /// `gh pr view/edit/checkout`: the URL the command names and its own URL in the output.
    Referenced,
}

/// What a command and its output can bind.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandEvidence {
    pub urls: Option<UrlEvidence>,
    pub pushes: bool,
    /// Pull request URLs the command line itself names.
    pub named: Vec<String>,
}

static CREATE_COMMAND: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\bgh\s+pr\s+(?:create|new)\b").unwrap());
static REFERENCE_COMMAND: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\bgh\s+pr\s+(?:view|edit|checkout)\b").unwrap());
static OWN_URL_LINE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"^(?:url:\s+)?(https?://[^\s"'<>]+?/pull/\d+)/?$"#).unwrap());
static OWN_URL_MEMBER: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#""url"\s*:\s*"(https?://[^\s"'<>]+?/pull/\d+)/?""#).unwrap());
static PUSH_COMMAND: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\bgit(?:\s+(?:-[Cc]\s+\S+|--[\w-]+(?:=\S+)?))*\s+push\b").unwrap());
static CHANGE_REQUEST_URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"\b(https?://[^\s"'<>]+?/pull/\d+)(?:[^\w-]|$)"#).unwrap());
static PUSH_TARGET_LINE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^To (\S+)$").unwrap());
static PUSH_REF_LINE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^ [ +*=] (\[[^\]]+\]|\S+) +\S+ -> (\S+)(?: \(.*\))?$").unwrap());

/// Strip `<shell> -lc '<script>'` (Codex wraps every command this way; the
/// wrapper shape comes from `session_agent.rs` tests recorded from codex 0.145.0).
pub fn unwrap_shell_wrapper(command: &str) -> String {
    let trimmed = command.trim();
    if let Some(tokens) = tokenize(trimmed)
        && let [Token::Word(shell), Token::Word(flag), Token::Word(script)] = tokens.as_slice()
        && matches!(shell.rsplit('/').next(), Some("sh" | "bash" | "zsh"))
        && flag.starts_with('-')
        && flag.ends_with('c')
        && flag[1..].chars().all(|c| c.is_ascii_alphabetic())
    {
        return script.clone();
    }
    command.to_owned()
}

/// Classify the binding evidence a command and its output can carry.
///
/// `gh pr create` (or `gh pr new`) prints the pull request URL; `gh pr view`,
/// `edit` and `checkout` act on one pull request, which a URL or a number with
/// an explicit repository and host can name. `git push`, with or without
/// leading `-C`, `-c` and long options, prints the updated refs. When a
/// command does both, the URLs a result prints bind as created. The match is
/// textual, so quoted mentions also classify; the result parsers then find no
/// evidence in their output.
pub fn command_evidence(command: &str) -> Option<CommandEvidence> {
    let command = unwrap_shell_wrapper(command);
    let create = CREATE_COMMAND.is_match(&command);
    let references = gh_references(&command);
    let reference = REFERENCE_COMMAND.is_match(&command) || !references.is_empty();
    let pushes = PUSH_COMMAND.is_match(&command);
    if !create && !reference && !pushes {
        return None;
    }
    let mut named: Vec<String> = Vec::new();
    for url in references.into_iter().filter_map(|r| r.url) {
        if !named.contains(&url) {
            named.push(url);
        }
    }
    Some(CommandEvidence {
        urls: if create {
            Some(UrlEvidence::Created)
        } else if reference {
            Some(UrlEvidence::Referenced)
        } else {
            None
        },
        pushes,
        named,
    })
}

fn distinct(urls: impl Iterator<Item = String>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for url in urls {
        if !out.contains(&url) {
            out.push(url);
        }
    }
    out
}

/// Find GitHub pull request URLs in command output, distinct and in order of first appearance.
pub fn change_request_urls(text: &str) -> Vec<String> {
    distinct(CHANGE_REQUEST_URL.captures_iter(text).map(|c| c[1].to_owned()))
}

/// Find the URLs that `gh pr view/edit/checkout` output prints for the pull
/// request it acts on: gh's `url:` field or a URL alone on a line before the
/// `--` line that starts a description, and JSON `url` members. Links in a
/// description or in other fields name other pages.
pub fn own_change_request_urls(text: &str) -> Vec<String> {
    let mut urls = Vec::new();
    for line in text.lines() {
        if line == "--" {
            break;
        }
        if let Some(captures) = OWN_URL_LINE.captures(line.trim()) {
            urls.push(captures[1].to_owned());
        }
    }
    urls.extend(OWN_URL_MEMBER.captures_iter(text).map(|c| c[1].to_owned()));
    distinct(urls.into_iter())
}

/// Find branches that `git push` output reports as created, updated, forced,
/// or already up to date. Each ref line belongs to the nearest preceding
/// `To <remote>` line. Rejected and deleted refs, new tags, and explicit refs
/// outside `refs/heads/` are excluded. Unqualified tag updates cannot be
/// distinguished from branch updates and are included.
pub fn pushed_branches(text: &str) -> Vec<PushedRef> {
    let mut pushed: Vec<PushedRef> = Vec::new();
    let mut remote: Option<String> = None;
    for line in text.lines() {
        if let Some(target) = PUSH_TARGET_LINE.captures(line) {
            remote = Some(target[1].to_owned());
            continue;
        }
        let (Some(remote), Some(reference)) = (remote.as_ref(), PUSH_REF_LINE.captures(line)) else {
            continue;
        };
        if &reference[1] == "[new tag]" {
            continue;
        }
        let destination = &reference[2];
        let branch = destination.strip_prefix("refs/heads/").unwrap_or(destination);
        if branch.starts_with("refs/") {
            continue;
        }
        let entry = PushedRef {
            remote: remote.clone(),
            branch: branch.to_owned(),
        };
        if !pushed.contains(&entry) {
            pushed.push(entry);
        }
    }
    pushed
}

/// Compare two pull request URLs ignoring scheme, letter case, query,
/// fragment and trailing slashes.
pub fn same_change_request_url(left: &str, right: &str) -> bool {
    url_identity(left) == url_identity(right)
}

fn url_identity(url: &str) -> String {
    let without_scheme = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
        .or_else(|| url.strip_prefix("HTTPS://"))
        .or_else(|| url.strip_prefix("HTTP://"))
        .unwrap_or(url);
    let end = without_scheme.find(['?', '#']).unwrap_or(without_scheme.len());
    without_scheme[..end].trim_end_matches('/').to_lowercase()
}

#[cfg(test)]
#[path = "commands_test.rs"]
mod tests;
