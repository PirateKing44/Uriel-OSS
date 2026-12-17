//! Pull requests linked to a conversation: the status vocabulary and the
//! request/response shapes of `/api/conversations/{id}/pull-requests`.
//!
//! The status vocabulary (`ChangeRequestSnapshot` and friends) follows
//! DeepSeek Harness `packages/experimental/forge/src/types.ts` (MIT, © 2026
//! DeepSeek, commit `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`). All fields
//! serialize as camelCase.

use serde::{Deserialize, Serialize};

/// One repository on a code host.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForgeRepository {
    pub forge: String,
    pub host: String,
    pub owner: String,
    pub name: String,
}

/// One pull request in a repository.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChangeRequestRef {
    pub repository: ForgeRepository,
    pub number: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ChangeRequestState {
    Open,
    Closed,
    Merged,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum CheckState {
    Pending,
    Success,
    Failure,
    Neutral,
    Skipped,
    Cancelled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ChecksRollup {
    None,
    Pending,
    Success,
    Failure,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Mergeability {
    Mergeable,
    Conflicting,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ReviewDecision {
    Approved,
    ChangesRequested,
    ReviewRequired,
    None,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum MergeMethod {
    Merge,
    Squash,
    Rebase,
}

impl MergeMethod {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Merge => "merge",
            Self::Squash => "squash",
            Self::Rebase => "rebase",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChangeRequestCheck {
    pub name: String,
    pub state: CheckState,
    pub url: Option<String>,
    pub workflow: Option<String>,
    pub started_at: Option<String>,
    pub completed_at: Option<String>,
}

/// Status of one pull request at the time GitHub was read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChangeRequestSnapshot {
    #[serde(rename = "ref")]
    pub reference: ChangeRequestRef,
    pub url: String,
    pub title: String,
    pub state: ChangeRequestState,
    pub draft: bool,
    pub author: Option<String>,
    pub head_branch: String,
    pub head_sha: String,
    pub base_branch: String,
    pub additions: u64,
    pub deletions: u64,
    pub mergeability: Mergeability,
    /// GitHub would merge it now for the signed-in user.
    pub merge_ready: bool,
    pub merge_methods: Vec<MergeMethod>,
    pub review_decision: ReviewDecision,
    pub checks: Vec<ChangeRequestCheck>,
    pub checks_rollup: ChecksRollup,
    pub checks_truncated: bool,
    pub unresolved_threads: u64,
    pub updated_at: String,
    pub closed_at: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ForgeFailureCode {
    NotFound,
    Unauthenticated,
    TooLarge,
    Unavailable,
}

/// Why GitHub could not be read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForgeFailure {
    pub code: ForgeFailureCode,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PullRequestOrigin {
    Created,
    Referenced,
    Discovered,
    Tracked,
}

impl PullRequestOrigin {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Created => "created",
            Self::Referenced => "referenced",
            Self::Discovered => "discovered",
            Self::Tracked => "tracked",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "created" => Some(Self::Created),
            "referenced" => Some(Self::Referenced),
            "discovered" => Some(Self::Discovered),
            "tracked" => Some(Self::Tracked),
            _ => None,
        }
    }
}

/// One pull request linked to a conversation, with its last polled status.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullRequestLink {
    pub id: String,
    pub conversation_id: String,
    pub url: String,
    pub origin: PullRequestOrigin,
    pub dismissed: bool,
    pub reference: ChangeRequestRef,
    pub snapshot: Option<ChangeRequestSnapshot>,
    pub failure: Option<ForgeFailure>,
    pub fetched_at: Option<i64>,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullRequestListResponse {
    pub pull_requests: Vec<PullRequestLink>,
}

/// `POST /api/conversations/{id}/pull-requests`: add a pull request by URL.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackPullRequestRequest {
    pub url: String,
}

/// `POST .../{pr_id}/merge`: merge the head commit the user saw.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct MergePullRequestRequest {
    pub method: MergeMethod,
    pub head_sha: String,
}

/// Payload of the `forge.pullRequestChanged` WebSocket event.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullRequestChangedEvent {
    pub conversation_id: String,
    pub pull_request: PullRequestLink,
}

/// WebSocket event name sent when a linked pull request is added or its status changes.
pub const PULL_REQUEST_CHANGED_EVENT: &str = "forge.pullRequestChanged";
