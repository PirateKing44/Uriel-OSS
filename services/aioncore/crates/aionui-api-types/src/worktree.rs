use serde::{Deserialize, Serialize};

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReviewWorktreeRequest {
    pub source_conversation_id: String,
    pub target_conversation_id: Option<String>,
    #[serde(default)]
    pub repository_id: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ApproveIntegrationRequest {
    pub approved: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WorktreeChangesResponse {
    pub head_commit: String,
    pub base_commit: String,
    pub dirty: bool,
    pub conflicted: bool,
    pub files: Vec<String>,
    pub patch: String,
    pub patch_truncated: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WorktreeStatusResponse {
    pub parent_team_id: Option<String>,
    pub conversation_id: String,
    pub project_id: String,
    pub team_id: Option<String>,
    pub agent_name: Option<String>,
    pub agent_role: Option<String>,
    pub repository_id: String,
    pub repository_name: String,
    pub worktree_path: String,
    pub branch_name: String,
    pub base_ref: String,
    pub base_commit: String,
    pub head_commit: Option<String>,
    pub state: String,
    pub dirty: bool,
    pub conflicted: bool,
    pub error_code: Option<String>,
    pub checked_at: Option<i64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct IntegrationReceiptResponse {
    pub integration_id: String,
    pub source_conversation_id: String,
    pub target_conversation_id: Option<String>,
    pub repository_id: String,
    pub target_branch_ref: String,
    pub source_head: String,
    pub target_head: String,
    pub result_head: Option<String>,
    pub state: String,
    pub error_code: Option<String>,
    pub approved_at: Option<i64>,
    pub created_at: i64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct IntegrationPreviewResponse {
    pub receipt: IntegrationReceiptResponse,
    pub files: Vec<String>,
    pub patch: String,
    pub patch_truncated: bool,
    pub conflicts: Vec<String>,
    pub already_integrated: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WorktreeRecoveryIssueResponse {
    pub conversation_id: String,
    pub project_id: Option<String>,
    pub agent_name: Option<String>,
    /// Display-only, unverified metadata. Never accepted as an operation target.
    pub reported_path: Option<String>,
    pub error_code: String,
    pub created_at: i64,
    pub checked_at: i64,
    pub resolved_at: Option<i64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WorktreeRecoveryIntegrationResponse {
    pub project_id: String,
    pub receipt: IntegrationReceiptResponse,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct WorktreeRecoveryResponse {
    pub worktrees: Vec<WorktreeStatusResponse>,
    pub issues: Vec<WorktreeRecoveryIssueResponse>,
    pub integrations: Vec<WorktreeRecoveryIntegrationResponse>,
    pub unavailable_projects: Vec<String>,
}
