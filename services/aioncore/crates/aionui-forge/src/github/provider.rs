//! GitHub implementation of the forge provider contract.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-github/src/provider.ts` (and the contract in
//! `packages/experimental/forge/src/types.ts`).
//!
//! Not ported: the diff and file-content reads, review submission (`review.ts`)
//! and the `gh auth status` readiness probe. Uriel already has worktree review
//! and merge; a failed sign-in surfaces through the failure on each poll.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock};

use aionui_api_types::{
    ChangeRequestRef, ChangeRequestSnapshot, ForgeFailure, ForgeFailureCode, ForgeRepository, MergeMethod,
};
use async_trait::async_trait;
use regex::Regex;
use serde_json::Value;

use super::gh::{GhError, GhOutput, GhRunner};
use super::graphql::{
    HEAD_QUERY, change_request_key, has_graphql_fields, map_head_response, map_snapshot_response, snapshot_query,
};
use super::urls::{checked_repository, parse_pull_request_url, parse_remote_url};
use crate::references::Lookup;

static AUTHENTICATION: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)gh auth login|authentication|bad credentials|HTTP 401").unwrap());
static HTTP_STATUS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\(HTTP (\d{3})\)").unwrap());
static COMMIT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^(?:[0-9a-f]{40}|[0-9a-f]{64})$").unwrap());
static PR_URL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^https?://[^\s/]+/[^\s/]+/[^\s/]+/pull/[1-9]\d*/?$").unwrap());

/// Why a provider could not change a pull request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActionFailureCode {
    /// Credentials are missing or rejected.
    Unauthenticated,
    /// The head moved past the confirmed commit.
    Stale,
    /// The host refused or could not be reached.
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActionFailure {
    pub code: ActionFailureCode,
    pub message: String,
}

pub type FetchResults = Vec<(ChangeRequestRef, Result<ChangeRequestSnapshot, ForgeFailure>)>;

/// Host-specific access to pull requests.
#[async_trait]
pub trait ForgeProvider: Send + Sync {
    fn repository_from_remote(&self, url: &str) -> Option<ForgeRepository>;
    fn change_request_from_url(&self, url: &str) -> Option<ChangeRequestRef>;
    fn change_request_url(&self, reference: &ChangeRequestRef) -> String;
    /// Read several pull requests, returning one result per requested reference.
    async fn fetch(&self, refs: &[ChangeRequestRef]) -> FetchResults;
    /// Open pull requests whose head is `branch`, excluding the default branch and forks.
    async fn find_by_head(&self, repository: &ForgeRepository, branch: &str) -> Result<Vec<ChangeRequestRef>, String>;
    /// Resolve `gh pr view <selector> --repo <repo>` to the pull request URL.
    async fn lookup_url(&self, lookup: &Lookup, cwd: Option<PathBuf>) -> Result<String, String>;
    /// Mark a draft ready for review; `None` once the host accepted it.
    async fn mark_ready(&self, reference: &ChangeRequestRef) -> Option<ActionFailure>;
    /// Merge while the head is still `head_sha`; `None` once merged.
    async fn merge(&self, reference: &ChangeRequestRef, method: MergeMethod, head_sha: &str) -> Option<ActionFailure>;
}

/// Reads GitHub and GitHub Enterprise pull requests through a `gh` runner.
pub struct GitHubProvider {
    gh: Arc<dyn GhRunner>,
    hosts: Vec<String>,
}

impl GitHubProvider {
    /// `hosts`: host names this provider serves, such as `github.com` and Enterprise hosts.
    pub fn new(gh: Arc<dyn GhRunner>, hosts: &[String]) -> Self {
        Self {
            gh,
            hosts: hosts.iter().map(|h| h.to_lowercase()).collect(),
        }
    }

    fn serves(&self, host: &str) -> bool {
        self.hosts.contains(&host.to_lowercase())
    }

    fn host_failure(&self, host: &str) -> Option<ForgeFailure> {
        (!self.serves(host)).then(|| ForgeFailure {
            code: ForgeFailureCode::Unavailable,
            message: format!("forge-github: host \"{host}\" is not configured"),
        })
    }

    async fn run(&self, args: Vec<String>) -> Result<GhOutput, GhError> {
        self.gh.run(&args, None).await
    }

    /// Run one changing `gh` command; a refusal or a `gh` that cannot run becomes a failure.
    async fn act(&self, args: Vec<String>) -> Option<ActionFailure> {
        let output = match self.run(args).await {
            Ok(output) => output,
            Err(error) => {
                return Some(ActionFailure {
                    code: ActionFailureCode::Failed,
                    message: error.to_string(),
                });
            }
        };
        if output.exit_code == 0 {
            return None;
        }
        let (message, status) = refusal(&output);
        let code = if status.as_deref() == Some("409") {
            ActionFailureCode::Stale
        } else if AUTHENTICATION.is_match(&output.stderr) {
            ActionFailureCode::Unauthenticated
        } else {
            ActionFailureCode::Failed
        };
        Some(ActionFailure { code, message })
    }

    async fn fetch_host(&self, host: &str, refs: &[ChangeRequestRef]) -> FetchResults {
        let all_failed = |failure: ForgeFailure| -> FetchResults {
            refs.iter().map(|r| (r.clone(), Err(failure.clone()))).collect()
        };
        let query = match snapshot_query(refs) {
            Ok(query) => query,
            Err(message) => {
                return all_failed(ForgeFailure {
                    code: ForgeFailureCode::Unavailable,
                    message,
                });
            }
        };
        let args = ["api", "graphql", "--hostname", host, "-f"]
            .map(String::from)
            .into_iter();
        let output = match self
            .run(args.chain([format!("query={}", query.document)]).collect())
            .await
        {
            Ok(output) => output,
            Err(error) => {
                let code = if matches!(error, GhError::OutputLimit(_)) {
                    ForgeFailureCode::TooLarge
                } else {
                    ForgeFailureCode::Unavailable
                };
                return all_failed(ForgeFailure {
                    code,
                    message: error.to_string(),
                });
            }
        };
        let body = parse_json(&output.stdout);
        if has_graphql_fields(&body) {
            return map_snapshot_response(&body, &query);
        }
        all_failed(response_failure(&output, &body))
    }
}

#[async_trait]
impl ForgeProvider for GitHubProvider {
    fn repository_from_remote(&self, url: &str) -> Option<ForgeRepository> {
        let location = parse_remote_url(url).filter(|l| self.serves(&l.host))?;
        Some(ForgeRepository {
            forge: "github".into(),
            host: location.host,
            owner: location.owner,
            name: location.name,
        })
    }

    fn change_request_from_url(&self, url: &str) -> Option<ChangeRequestRef> {
        let parsed = parse_pull_request_url(url).filter(|p| self.serves(&p.location.host))?;
        Some(ChangeRequestRef {
            repository: ForgeRepository {
                forge: "github".into(),
                host: parsed.location.host,
                owner: parsed.location.owner,
                name: parsed.location.name,
            },
            number: parsed.number,
        })
    }

    fn change_request_url(&self, reference: &ChangeRequestRef) -> String {
        let ForgeRepository { host, owner, name, .. } = &reference.repository;
        format!("https://{host}/{owner}/{name}/pull/{}", reference.number)
    }

    async fn fetch(&self, refs: &[ChangeRequestRef]) -> FetchResults {
        let mut by_host: Vec<(String, Vec<ChangeRequestRef>)> = Vec::new();
        let mut results: HashMap<String, Result<ChangeRequestSnapshot, ForgeFailure>> = HashMap::new();
        for reference in refs {
            let host = reference.repository.host.clone();
            if let Some(failure) = self.host_failure(&host) {
                results.insert(change_request_key(reference), Err(failure));
            } else if let Some((_, group)) = by_host.iter_mut().find(|(existing, _)| *existing == host) {
                group.push(reference.clone());
            } else {
                by_host.push((host, vec![reference.clone()]));
            }
        }
        for (host, group) in by_host {
            for (reference, result) in self.fetch_host(&host, &group).await {
                results.insert(change_request_key(&reference), result);
            }
        }
        refs.iter()
            .map(|reference| {
                let result = results.remove(&change_request_key(reference)).unwrap_or_else(|| {
                    Err(ForgeFailure {
                        code: ForgeFailureCode::Unavailable,
                        message: "no result for pull request".into(),
                    })
                });
                (reference.clone(), result)
            })
            .collect()
    }

    async fn find_by_head(&self, repository: &ForgeRepository, branch: &str) -> Result<Vec<ChangeRequestRef>, String> {
        if let Some(failure) = self.host_failure(&repository.host) {
            return Err(failure.message);
        }
        let args = ["api", "graphql", "--hostname", &repository.host, "-f"]
            .map(String::from)
            .into_iter()
            .chain([
                format!("query={HEAD_QUERY}"),
                "-f".into(),
                format!("owner={}", repository.owner),
                "-f".into(),
                format!("name={}", repository.name),
                "-f".into(),
                format!("branch={branch}"),
            ]);
        let output = self.run(args.collect()).await.map_err(|e| e.to_string())?;
        let body = parse_json(&output.stdout);
        if !has_graphql_fields(&body) {
            return Err(format!(
                "forge-github: head branch lookup failed: {}",
                response_failure(&output, &body).message
            ));
        }
        map_head_response(&body, repository, branch)
    }

    async fn lookup_url(&self, lookup: &Lookup, cwd: Option<PathBuf>) -> Result<String, String> {
        let args: Vec<String> = ["pr", "view", &lookup.selector, "--repo", &lookup.repo, "--json", "url"]
            .map(String::from)
            .to_vec();
        let output = self.gh.run(&args, cwd).await.map_err(|e| e.to_string())?;
        if output.exit_code != 0 {
            return Err(refusal(&output).0);
        }
        let url = parse_json(&output.stdout)
            .get("url")
            .and_then(Value::as_str)
            .filter(|url| PR_URL.is_match(url))
            .map(str::to_owned);
        url.ok_or_else(|| "gh did not return a pull request url".to_owned())
    }

    /// Mark a draft ready for review with `gh pr ready`; one already ready stays ready.
    async fn mark_ready(&self, reference: &ChangeRequestRef) -> Option<ActionFailure> {
        let repository = match checked_repository(reference) {
            Ok(repository) => repository,
            Err(message) => {
                return Some(ActionFailure {
                    code: ActionFailureCode::Failed,
                    message,
                });
            }
        };
        if let Some(failure) = self.host_failure(&repository.host) {
            return Some(ActionFailure {
                code: ActionFailureCode::Failed,
                message: failure.message,
            });
        }
        let target = format!("{}/{}/{}", repository.host, repository.owner, repository.name);
        self.act(
            ["pr", "ready", &reference.number.to_string(), "--repo", &target]
                .map(String::from)
                .to_vec(),
        )
        .await
    }

    /// Merge through the REST merge endpoint with the expected head commit, so GitHub
    /// refuses with 409 once new commits arrived. Unlike `gh pr merge`, it never enables
    /// auto-merge, never joins a merge queue, and never deletes the head branch.
    async fn merge(&self, reference: &ChangeRequestRef, method: MergeMethod, head_sha: &str) -> Option<ActionFailure> {
        let failed = |message: String| {
            Some(ActionFailure {
                code: ActionFailureCode::Failed,
                message,
            })
        };
        let repository = match checked_repository(reference) {
            Ok(repository) => repository,
            Err(message) => return failed(message),
        };
        if let Some(failure) = self.host_failure(&repository.host) {
            return failed(failure.message);
        }
        if !COMMIT.is_match(head_sha) {
            return failed(format!("forge-github: invalid head commit {head_sha:?}"));
        }
        let endpoint = format!(
            "repos/{}/{}/pulls/{}/merge",
            repository.owner, repository.name, reference.number
        );
        self.act(
            [
                "api".to_owned(),
                "--hostname".into(),
                repository.host.clone(),
                "--method".into(),
                "PUT".into(),
                endpoint,
                "-f".into(),
                format!("merge_method={}", method.as_str()),
                "-f".into(),
                format!("sha={head_sha}"),
            ]
            .to_vec(),
        )
        .await
    }
}

/// Why `gh` refused: GitHub's message, else its first diagnostic line, with the HTTP status it names.
fn refusal(output: &GhOutput) -> (String, Option<String>) {
    let message = host_message(&output.stdout)
        .or_else(|| first_line(&output.stderr))
        .unwrap_or_else(|| format!("gh exited with {}", output.exit_code));
    (message, HTTP_STATUS.captures(&output.stderr).map(|c| c[1].to_owned()))
}

/// The `message` of the JSON error body `gh api` prints for a failed request.
fn host_message(stdout: &str) -> Option<String> {
    let body = parse_json(stdout);
    let message = body.get("message")?.as_str()?;
    (!message.trim().is_empty()).then(|| message.to_owned())
}

fn response_failure(output: &GhOutput, body: &Value) -> ForgeFailure {
    let detail = body.get("message").and_then(Value::as_str).and_then(first_line);
    let message = first_line(&output.stderr).or(detail).unwrap_or_else(|| {
        if output.exit_code == 0 {
            "unexpected GitHub response".into()
        } else {
            format!("gh exited with {}", output.exit_code)
        }
    });
    let code = if AUTHENTICATION.is_match(&message) {
        ForgeFailureCode::Unauthenticated
    } else {
        ForgeFailureCode::Unavailable
    };
    ForgeFailure { code, message }
}

/// `gh` prints diagnostics instead of JSON when a request fails before GitHub answers.
fn parse_json(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or(Value::Null)
}

fn first_line(text: &str) -> Option<String> {
    text.lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(str::to_owned)
}

#[cfg(test)]
#[path = "provider_test.rs"]
mod tests;
