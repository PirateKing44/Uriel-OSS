use serde::{Deserialize, Serialize};

/// Immutable reviewed identities with a monotonic application journal. The
/// receipt ID doubles as the idempotency key for explicit user approval.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, sqlx::FromRow)]
pub struct WorktreeIntegration {
    pub integration_id: String,
    pub user_id: String,
    pub project_id: String,
    pub source_conversation_id: String,
    pub target_conversation_id: Option<String>,
    pub repository_root: String,
    pub target_path: String,
    pub target_branch_ref: String,
    pub source_head: String,
    pub target_head: String,
    pub result_head: Option<String>,
    pub state: String,
    pub error_code: Option<String>,
    pub approved_at: Option<i64>,
    pub created_at: i64,
    pub updated_at: i64,
}
