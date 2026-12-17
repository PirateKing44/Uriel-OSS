//! Literal GitHub CLI references, with shell quoting and command separators preserved.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-session/src/references.ts`.
//!
//! Differences from upstream: `shell-quote` is replaced by [`crate::shell`];
//! a reference that needs `gh` to resolve an unqualified repository carries a
//! structured [`Lookup`] instead of a shell command string, because Uriel runs
//! the lookup as a direct `gh` spawn, not through a shell; that lookup never
//! carries the command's `NAME=value` assignments, because the host runs it
//! outside the agent's sandbox (a `GH_HOST` with a valid host already yields a
//! URL, and the lookup's own `--repo` overrides `GH_REPO`); and the
//! `/bin/zsh -lc '<script>'` wrapper Codex puts around every command is
//! unwrapped first (see [`ghReferences`] callers in `commands.rs`).

use std::sync::LazyLock;

use regex::Regex;

use crate::shell::{Token, tokenize};

/// `gh pr view <selector> --repo <repo> --json url`, run by the host to learn the host name.
///
/// Deliberately has no environment: assignments written before `gh` in an
/// agent's command (`DYLD_INSERT_LIBRARIES=…`, `GH_CONFIG_DIR=…`, proxies) must
/// never reach a process the host spawns.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Lookup {
    pub selector: String,
    pub repo: String,
}

/// One PR explicitly selected by a supported GitHub CLI invocation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GhReference {
    /// Canonical URL when the command supplies its host, otherwise `None`.
    pub url: Option<String>,
    /// Read-only lookup for an unqualified repository in the first simple command, otherwise `None`.
    pub lookup: Option<Lookup>,
}

const VALUE_OPTIONS: &[&str] = &[
    "--json",
    "--jq",
    "-q",
    "--template",
    "-t",
    "--title",
    "--body",
    "-b",
    "--body-file",
    "-F",
    "--base",
    "-B",
    "--add-assignee",
    "--add-label",
    "--add-project",
    "--add-reviewer",
    "--milestone",
    "-m",
    "--remove-assignee",
    "--remove-label",
    "--remove-project",
    "--remove-reviewer",
    "--branch",
];
const BOOLEAN_OPTIONS: &[&str] = &[
    "--comments",
    "-c",
    "--web",
    "-w",
    "--detach",
    "-d",
    "--force",
    "-f",
    "--recurse-submodules",
    "--remove-milestone",
];
const SEPARATORS: &[&str] = &["&&", "||", ";", "|", "|&", "&"];

static REPOSITORY: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:([a-z\d.-]+(?::\d+)?)/)?([a-z\d_-]+)/([a-z\d_.-]+)$").unwrap());
static GH_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\bgh\b").unwrap());
static ENV_ASSIGNMENT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[A-Za-z_][A-Za-z\d_]*=").unwrap());
static PR_URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(https?://[^\s/]+/[^\s/]+/[^\s/]+/pull/[1-9]\d*)(?:[/?#].*)?$").unwrap());
static HOST: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[a-z\d.-]+(?::\d+)?$").unwrap());
static NUMBER: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[1-9]\d*$").unwrap());

/// Read explicit URL selectors or numeric selectors with `--repo`/`-R`.
///
/// Shell expansion, multiline scripts, substitutions, and unsupported options
/// are excluded. Unqualified repositories can be resolved only for a single
/// simple command, optionally piped to an output filter; compound commands
/// may change the CLI environment.
pub fn gh_references(command: &str) -> Vec<GhReference> {
    // A reference needs a `gh` word; skip tokenizing commands that never name it.
    if !GH_WORD.is_match(command) {
        return Vec::new();
    }
    if command.contains(['\r', '\n', '`']) || command.contains("$(") {
        return Vec::new();
    }
    let Some(tokens) = tokenize(command) else {
        return Vec::new();
    };
    let compound = tokens.iter().enumerate().any(|(index, token)| match token {
        Token::Op(op) => {
            ["&&", "||", ";", "&"].contains(op)
                || (["|", "|&"].contains(op)
                    && !matches!(tokens.get(index + 1), Some(Token::Word(next)) if ["head", "tail", "cat"].contains(&next.as_str())))
        }
        _ => false,
    });
    let mut references = Vec::new();
    let mut words: Vec<String> = Vec::new();
    let mut first = true;
    let mut unsupported = false;
    let mut flush = |words: &mut Vec<String>, first: &mut bool, unsupported: &mut bool| {
        if !*unsupported && let Some(reference) = reference_of(words, *first && !compound) {
            references.push(reference);
        }
        words.clear();
        *first = false;
        *unsupported = false;
    };
    let mut index = 0;
    while index < tokens.len() {
        match &tokens[index] {
            Token::Word(word) => words.push(word.clone()),
            Token::Op(op) if SEPARATORS.contains(op) => flush(&mut words, &mut first, &mut unsupported),
            Token::Op(">&")
                if words.last().map(String::as_str) == Some("2")
                    && matches!(tokens.get(index + 1), Some(Token::Word(w)) if w == "1") =>
            {
                words.pop();
                index += 1;
            }
            _ => unsupported = true,
        }
        index += 1;
    }
    flush(&mut words, &mut first, &mut unsupported);
    references
}

fn reference_of(words: &[String], allow_lookup: bool) -> Option<GhReference> {
    let mut environment: Vec<&str> = Vec::new();
    let mut executable = usize::from(words.first().map(String::as_str) == Some("env"));
    for word in &words[executable..] {
        if !ENV_ASSIGNMENT.is_match(word) {
            break;
        }
        environment.push(word);
        executable += 1;
    }
    if words.get(executable).map(String::as_str) != Some("gh") {
        return None;
    }
    let mut repository: Option<&str> = None;
    #[derive(PartialEq)]
    enum Take {
        None,
        Repo,
        Value,
    }
    let mut take = Take::None;
    let mut positional: Vec<&str> = Vec::new();
    for arg in &words[executable + 1..] {
        let arg = arg.as_str();
        match take {
            Take::Repo => {
                repository = Some(arg);
                take = Take::None;
                continue;
            }
            Take::Value => {
                take = Take::None;
                continue;
            }
            Take::None => {}
        }
        if arg == "--repo" || arg == "-R" {
            take = Take::Repo;
        } else if let Some(value) = arg.strip_prefix("--repo=") {
            repository = Some(value);
        } else if arg.starts_with("-R") && arg.len() > 2 {
            repository = Some(&arg[2..]);
        } else {
            let option = arg.split('=').next().unwrap_or(arg);
            if VALUE_OPTIONS.contains(&option) {
                if !arg.contains('=') {
                    take = Take::Value;
                }
            } else if !BOOLEAN_OPTIONS.contains(&option) {
                if arg.starts_with('-') {
                    return None;
                }
                positional.push(arg);
            }
        }
    }
    if take != Take::None {
        return None;
    }
    let [resource, operation, selector] = positional[..] else {
        return None;
    };
    if resource != "pr" || !["view", "edit", "checkout"].contains(&operation) {
        return None;
    }
    if let Some(captures) = PR_URL.captures(selector) {
        return Some(GhReference {
            url: Some(captures[1].to_owned()),
            lookup: None,
        });
    }
    let repository = repository?;
    if !NUMBER.is_match(selector) || selector.parse::<u64>().ok().filter(|n| *n <= (1 << 53)).is_none() {
        return None;
    }
    let trimmed = repository
        .strip_prefix("https://")
        .or_else(|| repository.strip_prefix("http://"))
        .unwrap_or(repository);
    let trimmed = trimmed.strip_suffix(".git").unwrap_or(trimmed);
    let captures = REPOSITORY.captures(trimmed)?;
    if &captures[3] == "." || &captures[3] == ".." {
        return None;
    }
    let (owner, name) = (&captures[2], &captures[3]);
    let host = captures.get(1).map(|m| m.as_str().to_owned()).or_else(|| {
        environment
            .iter()
            .rev()
            .find_map(|entry| entry.strip_prefix("GH_HOST="))
            .map(str::to_owned)
    });
    if let Some(host) = host.filter(|h| HOST.is_match(h)) {
        return Some(GhReference {
            url: Some(format!("https://{host}/{owner}/{name}/pull/{selector}")),
            lookup: None,
        });
    }
    Some(GhReference {
        url: None,
        lookup: allow_lookup.then(|| Lookup {
            selector: selector.to_owned(),
            repo: repository.to_owned(),
        }),
    })
}

#[cfg(test)]
#[path = "references_test.rs"]
mod tests;
