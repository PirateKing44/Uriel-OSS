//! Hand a conversation's worktrees to a new conversation.
//!
//! When a chat runs out of context, the user starts a new chat that continues
//! on the same branch in the same folder. Worktree records are owned by one
//! conversation (parking, deletion and runtime validation all key on it), so
//! the records move to the new chat instead of being shared. Git identity
//! (path, branch, base) never changes.

use super::parking_service::{STATE_PARKED, STATE_READY};
use crate::{ProjectService, WorktreeError};

const HANDOFF_OPERATION: &str = "worktree_handoff";

impl ProjectService {
    /// Move every worktree `from` owns to `to`. Returns how many moved.
    ///
    /// Fails closed when `from` owns no worktree, belongs to a team, has a
    /// worktree awaiting recovery or an integration in progress, or when
    /// either conversation has a turn running.
    pub async fn hand_off_conversation_worktrees(
        &self,
        user_id: &str,
        from: &str,
        to: &str,
    ) -> Result<usize, WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        let records = self.store.get_worktrees(user_id, from).await?;
        if records.is_empty() || records.iter().any(|record| record.team_id.is_some()) {
            return Err(WorktreeError::OwnershipMismatch);
        }
        let pending = self.store.pending_integrations_for_recovery().await?;
        if records.iter().any(|record| {
            !matches!(record.state.as_str(), STATE_READY | STATE_PARKED)
                || pending
                    .iter()
                    .any(|receipt| receipt.repository_root == record.repository_root)
        }) {
            return Err(WorktreeError::RecoveryRequired);
        }
        let activity = self
            .worktree_activity
            .get()
            .ok_or(WorktreeError::IntegrationBusy)?
            .clone();
        let _reservation = activity.reserve(HANDOFF_OPERATION, &[from.to_owned(), to.to_owned()])?;
        // A preview reviewed for the old chat names it as the source; it
        // cannot be applied on the new chat's behalf, so close it.
        for record in &records {
            self.reject_reviews_for(record, "worktree_handed_off").await?;
        }
        let moved = self.store.transfer_worktrees(user_id, from, to).await?;
        Ok(moved as usize)
    }
}
