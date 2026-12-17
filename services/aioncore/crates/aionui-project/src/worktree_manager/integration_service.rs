//! Durable review/approval/application protocol. Git never runs from a handler.
use std::path::Path;

use aionui_common::{generate_id, now_ms};
use aionui_db::{WorktreeIntegration, WorktreeRecord};
use tracing::{info, warn};

use super::manager::repository_id;
use super::{IntegrationReview, IntegrationTarget, PreparedIntegration, WorktreeError};
use crate::ProjectService;

#[derive(Debug)]
pub struct ReviewedIntegration {
    pub receipt: WorktreeIntegration,
    pub review: IntegrationReview,
}

impl ProjectService {
    /// Target IDs, never paths, come from the client. None means the recorded
    /// base branch; team members can integrate only into their own leader.
    pub async fn review_worktree_integration(
        &self,
        user: &str,
        project: &str,
        source: &str,
        target: Option<&str>,
        requested_repository_id: Option<&str>,
    ) -> Result<ReviewedIntegration, WorktreeError> {
        let _lock = self.worktree_lock.lock().await;
        self.reconcile_worktrees_locked().await?;
        let (source, target_record, destination) = self
            .integration_participants(user, project, source, target, requested_repository_id)
            .await?;
        let id = generate_id();
        let activity = self
            .worktree_activity
            .get()
            .ok_or(WorktreeError::IntegrationBusy)?
            .clone();
        let ids = self.store.repository_conversations(&source.repository_root).await?;
        let _reservation = activity.reserve(&id, &ids)?;
        let review = self
            .worktree_manager
            .review_integration(target_of(&source), destination.clone())
            .await?;
        let receipt = WorktreeIntegration {
            integration_id: id,
            user_id: user.into(),
            project_id: project.into(),
            source_conversation_id: source.conversation_id,
            target_conversation_id: target_record.map(|r| r.conversation_id),
            repository_root: source.repository_root,
            target_path: destination.path.to_string_lossy().into_owned(),
            target_branch_ref: destination.branch_ref,
            source_head: review.source_head.clone(),
            target_head: review.target_head.clone(),
            result_head: None,
            state: "reviewed".into(),
            error_code: None,
            approved_at: None,
            created_at: now_ms(),
            updated_at: now_ms(),
        };
        self.store.create_integration_review(&receipt).await?;
        Ok(ReviewedIntegration { receipt, review })
    }

    /// Owned task retains the lock and reservation after HTTP disconnect. The
    /// durable prepared receipt/quarantine covers process interruption.
    pub async fn approve_worktree_integration(
        &self,
        user: &str,
        project: &str,
        integration: &str,
        approved: bool,
    ) -> Result<WorktreeIntegration, WorktreeError> {
        if !approved {
            return Err(WorktreeError::ApprovalRequired);
        }
        let service = self.clone();
        let (user, project, integration) = (user.to_owned(), project.to_owned(), integration.to_owned());
        tokio::spawn(async move { service.apply_recorded_integration(&user, &project, &integration).await })
            .await
            .map_err(|e| WorktreeError::TaskJoin { message: e.to_string() })?
    }

    async fn apply_recorded_integration(
        &self,
        user: &str,
        project: &str,
        id: &str,
    ) -> Result<WorktreeIntegration, WorktreeError> {
        let _lock = self.worktree_lock.lock().await;
        self.store
            .get_project(user, project)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        let mut receipt = self
            .store
            .get_integration(user, id)
            .await?
            .filter(|r| r.project_id == project)
            .ok_or(WorktreeError::OwnershipMismatch)?;
        if receipt.state == "applied" {
            return Ok(receipt);
        }
        if receipt.state == "rejected" {
            return Err(WorktreeError::StaleReview);
        }
        self.reconcile_worktrees_locked().await?;
        let (source, _, target) = self
            .integration_participants(
                user,
                project,
                &receipt.source_conversation_id,
                receipt.target_conversation_id.as_deref(),
                Some(&repository_id(Path::new(&receipt.repository_root))),
            )
            .await?;
        if target.path != Path::new(&receipt.target_path)
            || target.branch_ref != receipt.target_branch_ref
            || source.repository_root != receipt.repository_root
        {
            return Err(WorktreeError::OwnershipMismatch);
        }
        let activity = self
            .worktree_activity
            .get()
            .ok_or(WorktreeError::IntegrationBusy)?
            .clone();
        let ids = self.store.repository_conversations(&receipt.repository_root).await?;
        let _reservation = activity.clone().reserve(id, &ids)?;
        if receipt.state == "reviewed" {
            let prepared = match self
                .worktree_manager
                .prepare_integration(
                    target_of(&source),
                    target.clone(),
                    receipt.source_head.clone(),
                    receipt.target_head.clone(),
                )
                .await
            {
                Ok(prepared) => prepared,
                Err(error @ (WorktreeError::StaleReview | WorktreeError::IntegrationConflict)) => {
                    receipt.state = "rejected".into();
                    receipt.error_code = Some(
                        if matches!(error, WorktreeError::StaleReview) {
                            "stale_review"
                        } else {
                            "integration_conflict"
                        }
                        .into(),
                    );
                    self.store.transition_integration(&receipt, "reviewed").await?;
                    return Err(error);
                }
                Err(error) => return Err(error),
            };
            receipt.result_head = Some(prepared.result_head);
            receipt.approved_at = Some(now_ms());
            receipt.state = "prepared".into();
            self.store.transition_integration(&receipt, "reviewed").await?;
            info!(integration_id = id, "integration prepared and recorded");
        }
        activity.quarantine(id, &ids)?;
        let result = receipt.result_head.clone().ok_or(WorktreeError::RecoveryRequired)?;
        let prepared = PreparedIntegration {
            source_head: receipt.source_head.clone(),
            target_head: receipt.target_head.clone(),
            result_head: result,
        };
        let previous = receipt.state.clone();
        match self.worktree_manager.apply_prepared_integration(target, prepared).await {
            Ok(()) => {
                receipt.state = "applied".into();
                receipt.error_code = None;
                // If saving fails, quarantine remains. Startup/retry can observe
                // the exact recorded commit and finish this receipt once only.
                self.store.transition_integration(&receipt, &previous).await?;
                activity.release_quarantine(id)?;
                info!(integration_id = id, "reviewed integration applied");
                Ok(receipt)
            }
            Err(_) => {
                receipt.state = "needs_recovery".into();
                receipt.error_code = Some("integration_interrupted".into());
                self.store.transition_integration(&receipt, &previous).await?;
                warn!(integration_id = id, "integration preserved for explicit recovery");
                Err(WorktreeError::RecoveryRequired)
            }
        }
    }

    /// Startup is observational: block affected agent turns and display the
    /// receipt. Never automatically modify Git or replay an old approval.
    pub async fn recover_integration_journal(&self) -> Result<(), WorktreeError> {
        let _lock = self.worktree_lock.lock().await;
        let activity = self.worktree_activity.get().ok_or(WorktreeError::IntegrationBusy)?;
        for mut receipt in self.store.pending_integrations_for_recovery().await? {
            let ids = self.store.repository_conversations(&receipt.repository_root).await?;
            activity.quarantine(&receipt.integration_id, &ids)?;
            let previous = receipt.state.clone();
            receipt.state = "needs_recovery".into();
            receipt.error_code = Some("integration_interrupted".into());
            self.store.transition_integration(&receipt, &previous).await?;
            warn!(integration_id = %receipt.integration_id, "integration requires recovery after restart");
        }
        Ok(())
    }

    pub async fn worktree_integration_history(
        &self,
        user: &str,
        project: &str,
    ) -> Result<Vec<WorktreeIntegration>, WorktreeError> {
        self.store
            .get_project(user, project)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        Ok(self.store.list_integrations(user, project).await?)
    }

    async fn integration_participants(
        &self,
        user: &str,
        project: &str,
        source: &str,
        target: Option<&str>,
        requested_repository_id: Option<&str>,
    ) -> Result<(WorktreeRecord, Option<WorktreeRecord>, IntegrationTarget), WorktreeError> {
        self.store
            .get_project(user, project)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        let records = self.store.list_worktrees(user, project).await?;
        let source_matches = records
            .iter()
            .filter(|r| r.conversation_id == source && r.state == "ready")
            .filter(|record| {
                requested_repository_id
                    .is_none_or(|requested| repository_id(Path::new(&record.repository_root)) == requested)
            })
            .cloned()
            .collect::<Vec<_>>();
        let [source] = source_matches.as_slice() else {
            return Err(WorktreeError::OwnershipMismatch);
        };
        let source = source.clone();
        match target {
            Some(id) => {
                let target = records
                    .into_iter()
                    .find(|r| {
                        r.conversation_id == id && r.repository_root == source.repository_root && r.state == "ready"
                    })
                    .ok_or(WorktreeError::OwnershipMismatch)?;
                let same_team = source.team_id.is_some()
                    && source.team_id == target.team_id
                    && source.agent_role.as_deref() == Some("teammate");
                let child_to_parent = if let Some(team) = source.team_id.as_deref() {
                    self.store.get_subteam(user, team).await?.is_some_and(|child| {
                        child.state == "ready"
                            && child.project_id == project
                            && Some(child.parent_team_id.as_str()) == target.team_id.as_deref()
                            && source.agent_role.as_deref() == Some("lead")
                    })
                } else {
                    false
                };
                if source.conversation_id == target.conversation_id
                    || !(same_team || child_to_parent)
                    || target.agent_role.as_deref() != Some("lead")
                    || source.repository_root != target.repository_root
                {
                    return Err(WorktreeError::OwnershipMismatch);
                }
                let destination = target_of(&target);
                Ok((source, Some(target), destination))
            }
            None => {
                if let Some(team) = source.team_id.as_deref()
                    && self.store.get_subteam(user, team).await?.is_some()
                {
                    return Err(WorktreeError::OwnershipMismatch);
                }
                if source.team_id.is_some() && source.agent_role.as_deref() != Some("lead") {
                    return Err(WorktreeError::OwnershipMismatch);
                }
                let destination = IntegrationTarget {
                    repository_root: source.repository_root.clone().into(),
                    path: source.repository_root.clone().into(),
                    branch_ref: source.base_ref.clone(),
                };
                Ok((source, None, destination))
            }
        }
    }

    pub async fn worktree_parent_team(&self, user: &str, team: Option<&str>) -> Result<Option<String>, WorktreeError> {
        match team {
            Some(team) => Ok(self.store.get_subteam(user, team).await?.map(|r| r.parent_team_id)),
            None => Ok(None),
        }
    }
}

fn target_of(record: &WorktreeRecord) -> IntegrationTarget {
    IntegrationTarget {
        repository_root: record.repository_root.clone().into(),
        path: record.worktree_path.clone().into(),
        branch_ref: format!("refs/heads/{}", record.branch_name),
    }
}
