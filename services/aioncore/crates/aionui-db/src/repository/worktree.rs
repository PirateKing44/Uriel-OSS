use async_trait::async_trait;

use crate::{DbError, WorktreeConversation, WorktreeIntegration, WorktreeRecord, WorktreeRecoveryIssue};

/// Worktree ownership is part of the project store's persistence boundary.
/// User-facing reads/writes are owner-scoped; the all-record reads are solely
/// for local startup reconciliation and must never be exposed directly by HTTP.
#[async_trait]
pub trait IWorktreeStore: Send + Sync {
    async fn get_subteam(&self, _user: &str, _child: &str) -> Result<Option<crate::SubteamRecord>, DbError> {
        Ok(None)
    }
    /// Claim immutable identity before allocation. Exact retries return the
    /// existing row (including its original base); collisions fail closed.
    async fn claim_worktree(&self, record: &WorktreeRecord) -> Result<WorktreeRecord, DbError>;
    /// Compatibility lookup for single-repository conversations. Multi-root
    /// callers must use `get_project_worktree` or `get_worktrees`.
    async fn get_worktree(&self, user_id: &str, conversation_id: &str) -> Result<Option<WorktreeRecord>, DbError>;
    async fn get_project_worktree(
        &self,
        user_id: &str,
        conversation_id: &str,
        project_id: &str,
        repository_root: &str,
    ) -> Result<Option<WorktreeRecord>, DbError>;
    async fn get_worktrees(&self, user_id: &str, conversation_id: &str) -> Result<Vec<WorktreeRecord>, DbError>;
    async fn list_worktrees(&self, user_id: &str, project_id: &str) -> Result<Vec<WorktreeRecord>, DbError>;
    async fn owned_worktrees(&self, user_id: &str) -> Result<Vec<WorktreeRecord>, DbError>;
    async fn record_worktree_issue(&self, issue: &WorktreeRecoveryIssue) -> Result<(), DbError>;
    async fn resolve_worktree_issue(&self, user_id: &str, conversation_id: &str) -> Result<(), DbError>;
    async fn worktree_issues(&self, user_id: &str) -> Result<Vec<WorktreeRecoveryIssue>, DbError>;
    async fn owned_pending_integrations(&self, user_id: &str) -> Result<Vec<WorktreeIntegration>, DbError>;
    async fn all_worktrees_for_recovery(&self) -> Result<Vec<WorktreeRecord>, DbError>;
    async fn worktree_conversations_for_recovery(&self) -> Result<Vec<WorktreeConversation>, DbError>;
    /// Update observation and membership only, never immutable Git identity.
    async fn observe_worktree(&self, record: &WorktreeRecord) -> Result<(), DbError>;
    /// Move every worktree record one conversation owns to another
    /// conversation of the same user (a new chat continuing on the same
    /// branch). Git identity is unchanged. Returns the number of records moved.
    async fn transfer_worktrees(&self, user_id: &str, from: &str, to: &str) -> Result<u64, DbError>;
    async fn create_integration_review(&self, record: &WorktreeIntegration) -> Result<(), DbError>;
    async fn get_integration(
        &self,
        user_id: &str,
        integration_id: &str,
    ) -> Result<Option<WorktreeIntegration>, DbError>;
    async fn list_integrations(&self, user_id: &str, project_id: &str) -> Result<Vec<WorktreeIntegration>, DbError>;
    async fn pending_integrations_for_recovery(&self) -> Result<Vec<WorktreeIntegration>, DbError>;
    /// Internal runtime-gate input, not a user-visible cross-owner read.
    async fn repository_conversations(&self, repository_root: &str) -> Result<Vec<String>, DbError>;
    /// Compare-and-swap a permitted journal transition. Immutable review fields
    /// cannot change, and a result commit can be recorded only once.
    async fn transition_integration(&self, record: &WorktreeIntegration, expected_state: &str) -> Result<(), DbError>;
}
