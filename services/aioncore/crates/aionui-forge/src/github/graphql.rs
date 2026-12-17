//! GitHub GraphQL documents and their mapping into provider-neutral results.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge-github/src/graphql.ts`. The query strings are
//! verbatim. The zod schemas become serde structs with the same strictness.
//!
//! Not ported: the check-page continuation (`CHECKS_QUERY`,
//! `mapCheckPageResponse`) for pull requests with more than 100 check
//! contexts. A snapshot carries the first page and `checks_truncated`, which
//! is how upstream polling behaves too.

use std::collections::HashSet;

use aionui_api_types::{
    ChangeRequestCheck, ChangeRequestRef, ChangeRequestSnapshot, ChangeRequestState, CheckState, ChecksRollup,
    ForgeFailure, ForgeFailureCode, ForgeRepository, MergeMethod, Mergeability, ReviewDecision,
};
use serde::Deserialize;
use serde_json::{Map, Value};

use super::urls::checked_repository;

const CHECK_FIELDS: &str = "pageInfo { hasNextPage endCursor }
  nodes {
    __typename
    ... on CheckRun {
      id databaseId name status conclusion detailsUrl startedAt completedAt
      checkSuite { app { id } workflowRun { event workflow { id name } } }
    }
    ... on StatusContext { context state targetUrl createdAt }
  }";

fn pull_request_fields() -> String {
    format!(
        "number url title state isDraft updatedAt closedAt
  author {{ login }}
  headRefName headRefOid baseRefName additions deletions mergeable mergeStateStatus reviewDecision
  reviewThreads(first: 100) {{ nodes {{ isResolved }} }}
  commits(last: 1) {{ nodes {{ commit {{ statusCheckRollup {{ id state contexts(first: 100) {{
    {CHECK_FIELDS}
  }} }} }} }} }}"
    )
}

const REPOSITORY_FIELDS: &str =
    "squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed viewerPermission viewerDefaultMergeMethod";

/// Head-branch lookup; variables `owner`, `name` and `branch` are passed as strings.
pub const HEAD_QUERY: &str = "query($owner: String!, $name: String!, $branch: String!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    pullRequests(headRefName: $branch, states: OPEN, first: 20, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { number isCrossRepository } }
  }
}";

/// GitHub merge states in which the merge button works.
const MERGEABLE_NOW: &[&str] = &["CLEAN", "HAS_HOOKS", "UNSTABLE"];
/// Repository permissions that may merge.
const MERGERS: &[&str] = &["ADMIN", "MAINTAIN", "WRITE"];

/// Merge methods in menu order, with the setting that allows each and GitHub's name for it.
const METHODS: [(MergeMethod, &str); 3] = [
    (MergeMethod::Squash, "SQUASH"),
    (MergeMethod::Merge, "MERGE"),
    (MergeMethod::Rebase, "REBASE"),
];

/// Canonical identity of a pull request across providers: `<forge>:<host>/<owner>/<name>#<number>`, lowercase.
pub fn change_request_key(reference: &ChangeRequestRef) -> String {
    let ForgeRepository {
        forge,
        host,
        owner,
        name,
    } = &reference.repository;
    format!("{forge}:{host}/{owner}/{name}#{}", reference.number).to_lowercase()
}

/// One batched snapshot query and the pull request behind each alias.
#[derive(Debug, Clone)]
pub struct SnapshotQuery {
    /// GraphQL document with one aliased field per pull request.
    pub document: String,
    /// Pull requests keyed by alias path `r<i>.p<j>`, in document order.
    pub targets: Vec<(String, ChangeRequestRef)>,
}

/// Build one query that reads every pull request in `refs`, grouped by
/// repository. Owners, names and numbers are validated before they are inlined.
pub fn snapshot_query(refs: &[ChangeRequestRef]) -> Result<SnapshotQuery, String> {
    let mut repositories: Vec<(String, ForgeRepository, Vec<ChangeRequestRef>)> = Vec::new();
    for reference in refs {
        let repository = checked_repository(reference)?;
        let id = format!("{}/{}", repository.owner, repository.name).to_lowercase();
        let index = match repositories.iter().position(|(existing, ..)| *existing == id) {
            Some(index) => index,
            None => {
                repositories.push((id, repository.clone(), Vec::new()));
                repositories.len() - 1
            }
        };
        let numbers = &mut repositories[index].2;
        if !numbers.iter().any(|existing| existing.number == reference.number) {
            numbers.push(reference.clone());
        }
    }
    let mut targets = Vec::new();
    let mut fields = Vec::new();
    for (r, (_, repository, numbers)) in repositories.iter().enumerate() {
        let mut pulls = Vec::new();
        for (p, reference) in numbers.iter().enumerate() {
            pulls.push(format!(
                "p{p}: pullRequest(number: {}) {{ ...ChangeRequestFields }}",
                reference.number
            ));
            targets.push((format!("r{r}.p{p}"), reference.clone()));
        }
        // `JSON.stringify` of a validated segment is the segment in quotes.
        fields.push(format!(
            "r{r}: repository(owner: \"{}\", name: \"{}\") {{ {REPOSITORY_FIELDS} {} }}",
            repository.owner,
            repository.name,
            pulls.join(" ")
        ));
    }
    Ok(SnapshotQuery {
        document: format!(
            "query {{ {} }}\nfragment ChangeRequestFields on PullRequest {{ {} }}",
            fields.join(" "),
            pull_request_fields()
        ),
        targets,
    })
}

// ---- response shapes --------------------------------------------------------------------------

#[derive(Deserialize)]
struct Login {
    login: String,
}

#[derive(Deserialize)]
struct Thread {
    #[serde(rename = "isResolved")]
    is_resolved: bool,
}

#[derive(Deserialize)]
struct Threads {
    nodes: Vec<Thread>,
}

#[derive(Deserialize)]
struct PageInfo {
    #[serde(rename = "hasNextPage")]
    has_next_page: bool,
}

#[derive(Deserialize)]
struct Contexts {
    #[serde(rename = "pageInfo")]
    page_info: PageInfo,
    nodes: Vec<Value>,
}

#[derive(Deserialize)]
struct Rollup {
    #[allow(dead_code)]
    id: String,
    state: String,
    contexts: Contexts,
}

#[derive(Deserialize)]
struct CommitNode {
    commit: CommitInner,
}

#[derive(Deserialize)]
struct CommitInner {
    #[serde(rename = "statusCheckRollup")]
    status_check_rollup: Option<Rollup>,
}

#[derive(Deserialize)]
struct Commits {
    nodes: Vec<CommitNode>,
}

#[derive(Deserialize)]
struct PullRequestNode {
    url: String,
    title: String,
    state: String,
    #[serde(rename = "isDraft")]
    is_draft: bool,
    #[serde(rename = "updatedAt")]
    updated_at: String,
    #[serde(rename = "closedAt")]
    closed_at: Option<String>,
    author: Option<Login>,
    #[serde(rename = "headRefName")]
    head_ref_name: String,
    #[serde(rename = "headRefOid")]
    head_ref_oid: String,
    #[serde(rename = "baseRefName")]
    base_ref_name: String,
    additions: u64,
    deletions: u64,
    mergeable: String,
    #[serde(rename = "mergeStateStatus")]
    merge_state_status: String,
    #[serde(rename = "reviewDecision")]
    review_decision: Option<String>,
    #[serde(rename = "reviewThreads")]
    review_threads: Threads,
    commits: Commits,
}

#[derive(Deserialize)]
struct RepositorySettings {
    #[serde(rename = "squashMergeAllowed")]
    squash: bool,
    #[serde(rename = "mergeCommitAllowed")]
    merge_commit: bool,
    #[serde(rename = "rebaseMergeAllowed")]
    rebase: bool,
    #[serde(rename = "viewerPermission")]
    viewer_permission: Option<String>,
    #[serde(rename = "viewerDefaultMergeMethod")]
    viewer_default: String,
}

#[derive(Deserialize)]
struct AppId {
    id: String,
}

#[derive(Deserialize)]
struct WorkflowId {
    id: String,
    name: String,
}

#[derive(Deserialize)]
struct WorkflowRun {
    event: String,
    workflow: WorkflowId,
}

#[derive(Deserialize)]
struct CheckSuite {
    app: Option<AppId>,
    #[serde(rename = "workflowRun")]
    workflow_run: Option<WorkflowRun>,
}

#[derive(Deserialize)]
struct CheckRun {
    id: String,
    #[serde(rename = "databaseId")]
    database_id: Option<u64>,
    name: String,
    status: String,
    conclusion: Option<String>,
    #[serde(rename = "detailsUrl")]
    details_url: Option<String>,
    #[serde(rename = "startedAt")]
    started_at: Option<String>,
    #[serde(rename = "completedAt")]
    completed_at: Option<String>,
    #[serde(rename = "checkSuite")]
    check_suite: Option<CheckSuite>,
}

#[derive(Deserialize)]
struct StatusContext {
    context: String,
    #[serde(rename = "createdAt")]
    created_at: String,
    state: String,
    #[serde(rename = "targetUrl")]
    target_url: Option<String>,
}

struct GraphqlError {
    kind: Option<String>,
    path: Option<Vec<Value>>,
    message: String,
}

struct GraphqlResponse<'a> {
    data: Option<&'a Map<String, Value>>,
    errors: Vec<GraphqlError>,
}

/// Distinguish GraphQL response fields from HTTP error bodies.
pub fn has_graphql_fields(body: &Value) -> bool {
    body.as_object()
        .is_some_and(|o| o.contains_key("data") || o.contains_key("errors"))
}

fn parse_response(body: &Value) -> Option<GraphqlResponse<'_>> {
    let object = body.as_object().filter(|_| has_graphql_fields(body))?;
    let data = match object.get("data") {
        None | Some(Value::Null) => None,
        Some(Value::Object(map)) => {
            if !map.values().all(|v| v.is_null() || v.is_object()) {
                return None;
            }
            Some(map)
        }
        Some(_) => return None,
    };
    let mut errors = Vec::new();
    match object.get("errors") {
        None => {}
        Some(Value::Array(list)) => {
            for entry in list {
                let entry = entry.as_object()?;
                let path = match entry.get("path") {
                    None => None,
                    Some(Value::Array(path)) if path.iter().all(|p| p.is_string() || p.is_number()) => {
                        Some(path.clone())
                    }
                    Some(_) => return None,
                };
                errors.push(GraphqlError {
                    kind: entry.get("type").and_then(Value::as_str).map(str::to_owned),
                    path,
                    message: entry.get("message")?.as_str()?.to_owned(),
                });
            }
        }
        Some(_) => return None,
    }
    Some(GraphqlResponse { data, errors })
}

fn failure(code: ForgeFailureCode, message: impl Into<String>) -> ForgeFailure {
    ForgeFailure {
        code,
        message: message.into(),
    }
}

fn path_segment(entry: &GraphqlError, index: usize) -> Option<String> {
    entry
        .path
        .as_ref()?
        .get(index)
        .map(|v| v.as_str().map_or_else(|| v.to_string(), str::to_owned))
}

/// Map a snapshot response, including GitHub's partial-error form, into one
/// result per alias target. Path-scoped errors apply to their repository or
/// pull request; errors without a path apply to every unresolved target. A
/// repository without readable merge settings offers no merge.
pub fn map_snapshot_response(
    body: &Value,
    query: &SnapshotQuery,
) -> Vec<(ChangeRequestRef, Result<ChangeRequestSnapshot, ForgeFailure>)> {
    let parsed = parse_response(body);
    let repositories: HashSet<&str> = query
        .targets
        .iter()
        .filter_map(|(alias, _)| alias.split('.').next())
        .collect();
    query
        .targets
        .iter()
        .map(|(alias, reference)| {
            let Some(parsed) = &parsed else {
                return (
                    reference.clone(),
                    Err(failure(ForgeFailureCode::Unavailable, "unexpected GitHub response")),
                );
            };
            let (repository_alias, pull_alias) = alias.split_once('.').unwrap_or((alias, ""));
            let error = parsed
                .errors
                .iter()
                .find(|entry| {
                    path_segment(entry, 0).as_deref() == Some(repository_alias)
                        && (entry.path.as_ref().is_some_and(|p| p.len() == 1)
                            || path_segment(entry, 1).as_deref() == Some(pull_alias))
                })
                .or_else(|| {
                    parsed.errors.iter().find(|entry| {
                        entry.path.is_none()
                            || path_segment(entry, 0).is_none_or(|first| !repositories.contains(first.as_str()))
                    })
                });
            let repository_value = parsed.data.and_then(|d| d.get(repository_alias));
            let raw = repository_value.and_then(|r| r.get(pull_alias));
            let settings = repository_value.and_then(|r| serde_json::from_value::<RepositorySettings>(r.clone()).ok());
            let node = raw.map(|raw| serde_json::from_value::<PullRequestNode>(raw.clone()));
            let result = if let Some(Ok(node)) = node {
                to_snapshot(reference, node, settings.as_ref())
            } else if let Some(error) = error {
                Err(failure(
                    if error.kind.as_deref() == Some("NOT_FOUND") {
                        ForgeFailureCode::NotFound
                    } else {
                        ForgeFailureCode::Unavailable
                    },
                    error.message.clone(),
                ))
            } else if matches!(raw, None | Some(Value::Null)) {
                Err(failure(ForgeFailureCode::NotFound, "pull request not found"))
            } else {
                Err(failure(ForgeFailureCode::Unavailable, "unexpected pull request fields"))
            };
            (reference.clone(), result)
        })
        .collect()
}

/// Map a head-branch lookup of [`HEAD_QUERY`] into same-repository open pull requests.
/// Returns none when `branch` is the default branch.
pub fn map_head_response(
    body: &Value,
    repository: &ForgeRepository,
    branch: &str,
) -> Result<Vec<ChangeRequestRef>, String> {
    let unexpected = || "forge-github: unexpected GitHub response to the head branch lookup".to_owned();
    let data = body.get("data").and_then(Value::as_object).ok_or_else(unexpected)?;
    let found = match data.get("repository") {
        Some(Value::Null) => {
            return Err(format!(
                "forge-github: repository {}/{} is not visible",
                repository.owner, repository.name
            ));
        }
        Some(Value::Object(found)) => found,
        _ => return Err(unexpected()),
    };
    let default_branch = match found.get("defaultBranchRef") {
        Some(Value::Null) => None,
        Some(Value::Object(r)) => Some(r.get("name").and_then(Value::as_str).ok_or_else(unexpected)?),
        _ => return Err(unexpected()),
    };
    let nodes = found
        .get("pullRequests")
        .and_then(|p| p.get("nodes"))
        .and_then(Value::as_array)
        .ok_or_else(unexpected)?;
    if default_branch == Some(branch) {
        return Ok(Vec::new());
    }
    let mut refs = Vec::new();
    for node in nodes {
        let number = node.get("number").and_then(Value::as_u64).ok_or_else(unexpected)?;
        let cross = node
            .get("isCrossRepository")
            .and_then(Value::as_bool)
            .ok_or_else(unexpected)?;
        if !cross {
            refs.push(ChangeRequestRef {
                repository: repository.clone(),
                number,
            });
        }
    }
    Ok(refs)
}

fn to_snapshot(
    reference: &ChangeRequestRef,
    node: PullRequestNode,
    settings: Option<&RepositorySettings>,
) -> Result<ChangeRequestSnapshot, ForgeFailure> {
    let unexpected_checks = || failure(ForgeFailureCode::Unavailable, "unexpected GitHub check fields");
    let state = match node.state.as_str() {
        "OPEN" => ChangeRequestState::Open,
        "CLOSED" => ChangeRequestState::Closed,
        "MERGED" => ChangeRequestState::Merged,
        _ => return Err(failure(ForgeFailureCode::Unavailable, "unexpected pull request fields")),
    };
    let rollup = node
        .commits
        .nodes
        .first()
        .and_then(|n| n.commit.status_check_rollup.as_ref());
    // Newest check per identity, in first-seen order.
    let mut latest: Vec<(String, i64, ChangeRequestCheck)> = Vec::new();
    let mut retain = |key: String, order: i64, check: ChangeRequestCheck| match latest
        .iter_mut()
        .find(|(existing, ..)| *existing == key)
    {
        Some(previous) if order > previous.1 => *previous = (key, order, check),
        Some(_) => {}
        None => latest.push((key, order, check)),
    };
    let mut unknown_context = false;
    for context in rollup.map(|r| r.contexts.nodes.as_slice()).unwrap_or_default() {
        let typename = context.get("__typename").and_then(Value::as_str);
        if typename == Some("CheckRun")
            && let Ok(run) = serde_json::from_value::<CheckRun>(context.clone())
        {
            let suite = run.check_suite.as_ref();
            let workflow = suite.and_then(|s| s.workflow_run.as_ref());
            // A queued run may have neither a database id nor timestamps. Retain such runs by
            // node id rather than guessing their age.
            let key = match run.database_id {
                None => serde_json::json!(["unranked-run", run.id]).to_string(),
                Some(_) => serde_json::json!([
                    "run",
                    run.name,
                    suite.and_then(|s| s.app.as_ref()).map(|a| &a.id),
                    workflow.map(|w| &w.workflow.id),
                    workflow.map(|w| &w.event)
                ])
                .to_string(),
            };
            retain(
                key,
                run.database_id.map_or(0, |id| i64::try_from(id).unwrap_or(i64::MAX)),
                ChangeRequestCheck {
                    name: run.name.clone(),
                    state: check_run_state(&run.status, run.conclusion.as_deref()),
                    url: run.details_url.clone(),
                    workflow: workflow.map(|w| w.workflow.name.clone()),
                    started_at: run.started_at.clone(),
                    completed_at: run.completed_at.clone(),
                },
            );
            continue;
        }
        if typename == Some("StatusContext")
            && let Ok(status) = serde_json::from_value::<StatusContext>(context.clone())
            && let Ok(created) = chrono::DateTime::parse_from_rfc3339(&status.created_at)
        {
            retain(
                serde_json::json!(["status", status.context]).to_string(),
                created.timestamp_millis(),
                ChangeRequestCheck {
                    name: status.context.clone(),
                    state: status_context_state(&status.state),
                    url: status.target_url.clone(),
                    workflow: None,
                    started_at: None,
                    completed_at: None,
                },
            );
            continue;
        }
        if matches!(typename, Some("CheckRun" | "StatusContext")) {
            return Err(unexpected_checks());
        }
        unknown_context = true;
    }
    let checks: Vec<ChangeRequestCheck> = latest.into_iter().map(|(.., check)| check).collect();
    let truncated = rollup.is_some_and(|r| r.contexts.page_info.has_next_page);
    // An incomplete list cannot determine the overall outcome.
    let checks_rollup = if truncated || unknown_context || checks.is_empty() {
        rollup_state(rollup.map(|r| r.state.as_str()))
    } else if checks
        .iter()
        .any(|c| matches!(c.state, CheckState::Failure | CheckState::Cancelled))
    {
        ChecksRollup::Failure
    } else if checks.iter().any(|c| c.state == CheckState::Pending) {
        ChecksRollup::Pending
    } else {
        ChecksRollup::Success
    };
    let merge_ready = settings.is_some_and(|s| MERGERS.contains(&s.viewer_permission.as_deref().unwrap_or("")))
        && state == ChangeRequestState::Open
        && !node.is_draft
        && MERGEABLE_NOW.contains(&node.merge_state_status.as_str());
    Ok(ChangeRequestSnapshot {
        reference: reference.clone(),
        url: node.url,
        title: node.title,
        state,
        draft: node.is_draft,
        author: node.author.map(|a| a.login),
        head_branch: node.head_ref_name,
        head_sha: node.head_ref_oid,
        base_branch: node.base_ref_name,
        additions: node.additions,
        deletions: node.deletions,
        mergeability: match node.mergeable.as_str() {
            "MERGEABLE" => Mergeability::Mergeable,
            "CONFLICTING" => Mergeability::Conflicting,
            _ => Mergeability::Unknown,
        },
        merge_ready,
        merge_methods: settings.map(merge_methods).unwrap_or_default(),
        review_decision: match node.review_decision.as_deref() {
            Some("APPROVED") => ReviewDecision::Approved,
            Some("CHANGES_REQUESTED") => ReviewDecision::ChangesRequested,
            Some("REVIEW_REQUIRED") => ReviewDecision::ReviewRequired,
            _ => ReviewDecision::None,
        },
        checks,
        checks_rollup,
        checks_truncated: truncated,
        unresolved_threads: node.review_threads.nodes.iter().filter(|t| !t.is_resolved).count() as u64,
        updated_at: node.updated_at,
        closed_at: node.closed_at,
    })
}

/// The methods the repository allows, the viewer's default first.
fn merge_methods(settings: &RepositorySettings) -> Vec<MergeMethod> {
    let allowed: Vec<(MergeMethod, &str)> = METHODS
        .iter()
        .copied()
        .filter(|(method, _)| match method {
            MergeMethod::Squash => settings.squash,
            MergeMethod::Merge => settings.merge_commit,
            MergeMethod::Rebase => settings.rebase,
        })
        .collect();
    let usual = allowed.iter().filter(|(_, name)| *name == settings.viewer_default);
    let rest = allowed.iter().filter(|(_, name)| *name != settings.viewer_default);
    usual.chain(rest).map(|(method, _)| *method).collect()
}

/// GitHub enum values outside the documented set read as the most conservative state.
fn check_run_state(status: &str, conclusion: Option<&str>) -> CheckState {
    if status != "COMPLETED" {
        return CheckState::Pending;
    }
    match conclusion {
        Some("SUCCESS") => CheckState::Success,
        Some("ACTION_REQUIRED" | "FAILURE" | "TIMED_OUT" | "STARTUP_FAILURE") => CheckState::Failure,
        Some("CANCELLED") => CheckState::Cancelled,
        Some("SKIPPED") => CheckState::Skipped,
        Some("NEUTRAL") => CheckState::Neutral,
        _ => CheckState::Pending,
    }
}

fn status_context_state(state: &str) -> CheckState {
    match state {
        "SUCCESS" => CheckState::Success,
        "FAILURE" | "ERROR" => CheckState::Failure,
        _ => CheckState::Pending,
    }
}

fn rollup_state(state: Option<&str>) -> ChecksRollup {
    match state {
        None => ChecksRollup::None,
        Some("SUCCESS") => ChecksRollup::Success,
        Some("FAILURE" | "ERROR") => ChecksRollup::Failure,
        Some(_) => ChecksRollup::Pending,
    }
}

#[cfg(test)]
#[path = "graphql_test.rs"]
mod tests;
