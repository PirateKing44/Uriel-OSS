use serde::{Deserialize, Serialize};

/// Durable identity plus the last observed Git state. Observation never changes
/// the original base or transfers ownership to a different conversation/user.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, sqlx::FromRow)]
pub struct WorktreeRecord {
    pub conversation_id: String,
    pub user_id: String,
    pub project_id: String,
    pub repository_root: String,
    pub worktree_path: String,
    pub worktree_name: String,
    pub branch_name: String,
    pub base_ref: String,
    pub base_commit: String,
    pub team_id: Option<String>,
    pub agent_id: Option<String>,
    pub agent_name: Option<String>,
    pub agent_role: Option<String>,
    pub state: String,
    pub head_commit: Option<String>,
    pub dirty: bool,
    pub conflicted: bool,
    pub error_code: Option<String>,
    pub checked_at: Option<i64>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// Persisted conversation metadata for upgrade adoption and ownership refresh.
/// Internal only: the service must validate its paths against Git before use.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct WorktreeConversation {
    pub conversation_id: String,
    pub user_id: String,
    pub project_id: Option<String>,
    pub extra: String,
    pub team_id: Option<String>,
    pub agent_id: Option<String>,
    pub agent_name: Option<String>,
    pub agent_role: Option<String>,
    /// Set while the conversation is archived; its clean worktrees are parked.
    pub archived_at: Option<i64>,
}

/// Unverified metadata is retained for diagnosis only, never used as a Git target.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct WorktreeRecoveryIssue {
    pub user_id: String,
    pub conversation_id: String,
    pub project_id: Option<String>,
    pub agent_name: Option<String>,
    pub reported_path: Option<String>,
    pub error_code: String,
    pub created_at: i64,
    pub checked_at: i64,
    pub resolved_at: Option<i64>,
}
