//! Keep conversation worktrees in step with archiving and deletion.
//!
//! - An archived conversation's clean worktree is parked: its folder is
//!   removed, its branch and ledger row are kept (state `parked`).
//! - An unarchived conversation's parked worktree is rebuilt from its branch.
//! - A deleted conversation's clean worktree is removed; its branch is kept
//!   only when it holds commits its base does not.
//!
//! Ledger rows are never deleted here: a parked row is the record of where a
//! kept branch lives, and deployments check that rows survive a restart.

use std::{path::Path, sync::Arc};

use aionui_common::{OnConversationDelete, now_ms};
use aionui_db::{WorktreeConversation, WorktreeRecord};
use async_trait::async_trait;
use tracing::{info, warn};

use super::lifecycle::allocation_from_record;
use super::parking::{ParkOutcome, ReleaseOutcome};
use crate::{ProjectService, WorktreeError};

const PARK_OPERATION: &str = "worktree_park";
pub(crate) const STATE_PARKED: &str = "parked";
pub(crate) const STATE_READY: &str = "ready";

/// Counts from one synchronization pass, for logs and tests.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct WorktreeSyncReport {
    pub parked: usize,
    pub restored: usize,
    /// Archived worktrees left on disk because they hold uncommitted work.
    pub kept_uncommitted: usize,
    /// Archived worktrees left on disk because they are checked out on a
    /// branch other than their recorded one.
    pub kept_off_branch: usize,
    /// Worktrees skipped this pass (busy, awaiting recovery, or failed).
    pub deferred: usize,
}

impl ProjectService {
    /// Park the worktrees of archived conversations and restore those of
    /// conversations back in use. `user_id = None` covers every user (startup).
    pub async fn sync_archived_worktrees(&self, user_id: Option<&str>) -> Result<WorktreeSyncReport, WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        let conversations = self.store.worktree_conversations_for_recovery().await?;
        let mut report = WorktreeSyncReport::default();
        for conversation in conversations
            .iter()
            .filter(|c| user_id.is_none_or(|user| c.user_id == user))
        {
            let records = self
                .store
                .get_worktrees(&conversation.user_id, &conversation.conversation_id)
                .await?;
            for record in records {
                if conversation.archived_at.is_some() && record.state == STATE_READY {
                    self.park_record(conversation, record, &mut report).await?;
                } else if conversation.archived_at.is_none() && record.state == STATE_PARKED {
                    match self.restore_record_locked(record).await {
                        Ok(()) => report.restored += 1,
                        Err(error) => {
                            report.deferred += 1;
                            warn!(
                                conversation_id = %conversation.conversation_id,
                                error = %error,
                                "could not restore parked worktree; will retry when the chat starts"
                            );
                        }
                    }
                }
            }
        }
        if report != WorktreeSyncReport::default() {
            info!(
                parked = report.parked,
                restored = report.restored,
                kept_uncommitted = report.kept_uncommitted,
                kept_off_branch = report.kept_off_branch,
                deferred = report.deferred,
                "worktree archive sync completed"
            );
        }
        Ok(report)
    }

    async fn park_record(
        &self,
        conversation: &WorktreeConversation,
        mut record: WorktreeRecord,
        report: &mut WorktreeSyncReport,
    ) -> Result<(), WorktreeError> {
        let pending = self.store.pending_integrations_for_recovery().await?;
        if pending
            .iter()
            .any(|receipt| receipt.repository_root == record.repository_root)
            || self.hosts_other_worktrees(&record).await?
        {
            report.deferred += 1;
            return Ok(());
        }
        // Fail closed: without the runtime gate, or while a turn could still
        // write into the folder, leave it for a later pass.
        let Some(activity) = self.worktree_activity.get() else {
            report.deferred += 1;
            return Ok(());
        };
        let Ok(_reservation) = activity
            .clone()
            .reserve(PARK_OPERATION, std::slice::from_ref(&conversation.conversation_id))
        else {
            report.deferred += 1;
            return Ok(());
        };
        match self.worktree_manager.park(allocation_from_record(&record)).await {
            Ok(ParkOutcome::Parked { head_commit }) => {
                mark_parked(&mut record, head_commit);
                self.store.observe_worktree(&record).await?;
                self.reject_stale_reviews(&record).await?;
                report.parked += 1;
            }
            Ok(ParkOutcome::KeptUncommitted) => report.kept_uncommitted += 1,
            Ok(ParkOutcome::KeptOffBranch) => report.kept_off_branch += 1,
            Err(error) => {
                report.deferred += 1;
                warn!(conversation_id = %record.conversation_id, error = %error, "could not park archived worktree");
            }
        }
        Ok(())
    }

    /// Whether another chat's worktree was cut from inside this one (a chat
    /// started in a worktree folder). Removing the folder would strand it.
    async fn hosts_other_worktrees(&self, record: &WorktreeRecord) -> Result<bool, WorktreeError> {
        let folder = Path::new(&record.worktree_path);
        Ok(self.store.all_worktrees_for_recovery().await?.iter().any(|other| {
            other.conversation_id != record.conversation_id && Path::new(&other.repository_root).starts_with(folder)
        }))
    }

    /// Rebuild one parked worktree. Callers hold `worktree_lock`.
    pub(crate) async fn restore_record_locked(&self, mut record: WorktreeRecord) -> Result<(), WorktreeError> {
        self.worktree_manager
            .restore(allocation_from_record(&record), record.head_commit.clone())
            .await?;
        let state = self
            .worktree_manager
            .inspect(record.worktree_path.clone().into())
            .await?;
        record.state = STATE_READY.into();
        record.head_commit = Some(state.head_commit);
        record.dirty = state.dirty;
        record.conflicted = state.conflicted;
        record.error_code = None;
        record.checked_at = Some(now_ms());
        self.store.observe_worktree(&record).await?;
        Ok(())
    }

    /// An unapproved integration preview can no longer be applied once its
    /// worktree is gone; close it so it does not linger as open work.
    async fn reject_stale_reviews(&self, record: &WorktreeRecord) -> Result<(), WorktreeError> {
        self.reject_reviews_for(record, "worktree_parked").await
    }

    /// Close the unapproved integration previews that name this record's
    /// conversation, recording `error_code` as the reason.
    pub(crate) async fn reject_reviews_for(
        &self,
        record: &WorktreeRecord,
        error_code: &str,
    ) -> Result<(), WorktreeError> {
        let reviews = self
            .store
            .list_integrations(&record.user_id, &record.project_id)
            .await?;
        for mut review in reviews.into_iter().filter(|review| {
            review.state == "reviewed"
                && review.repository_root == record.repository_root
                && (review.source_conversation_id == record.conversation_id
                    || review.target_conversation_id.as_deref() == Some(record.conversation_id.as_str()))
        }) {
            review.state = "rejected".into();
            review.error_code = Some(error_code.into());
            if let Err(error) = self.store.transition_integration(&review, "reviewed").await {
                warn!(integration_id = %review.integration_id, error = %error, "could not close stale integration preview");
            }
        }
        Ok(())
    }

    /// Remove a deleted conversation's clean worktrees. The agent process has
    /// already been stopped by the delete path.
    pub async fn release_conversation_worktrees(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<(), WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        for mut record in self.store.get_worktrees(user_id, conversation_id).await? {
            if record.state != STATE_READY || self.hosts_other_worktrees(&record).await? {
                continue;
            }
            match self.worktree_manager.release(allocation_from_record(&record)).await? {
                ReleaseOutcome::Released { head_commit, .. } => {
                    mark_parked(&mut record, head_commit);
                    self.store.observe_worktree(&record).await?;
                    self.reject_stale_reviews(&record).await?;
                }
                ReleaseOutcome::KeptUncommitted => info!(
                    conversation_id = %conversation_id,
                    "kept deleted conversation's worktree: it has uncommitted changes"
                ),
            }
        }
        Ok(())
    }
}

fn mark_parked(record: &mut WorktreeRecord, head_commit: String) {
    record.state = STATE_PARKED.into();
    record.head_commit = Some(head_commit);
    record.dirty = false;
    record.conflicted = false;
    record.error_code = None;
    record.checked_at = Some(now_ms());
}

/// Releases a conversation's worktrees when the conversation is deleted.
/// Register after the task manager's hook so the agent is stopped first.
pub struct WorktreeDeleteHook {
    project: Arc<ProjectService>,
}

impl WorktreeDeleteHook {
    pub fn new(project: Arc<ProjectService>) -> Self {
        Self { project }
    }
}

#[async_trait]
impl OnConversationDelete for WorktreeDeleteHook {
    async fn on_conversation_deleted(&self, user_id: &str, conversation_id: &str) {
        if let Err(error) = self
            .project
            .release_conversation_worktrees(user_id, conversation_id)
            .await
        {
            warn!(conversation_id = %conversation_id, error = %error, "could not release deleted conversation's worktree");
        }
    }
}
