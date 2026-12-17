use std::{
    collections::{BTreeSet, HashMap},
    path::{Path, PathBuf},
    time::Instant,
};

use aionui_common::now_ms;
use aionui_db::{WorktreeConversation, WorktreeIntegration, WorktreeRecord, WorktreeRecoveryIssue};
use tracing::{info, warn};

use super::parking_service::STATE_PARKED;
use crate::{
    ProjectService, WorkspaceAllocation, WorkspaceRepositoryAllocation, WorktreeAllocation, WorktreeError,
    worktree::manager::repository_key,
};

pub struct WorktreeRecovery {
    pub worktrees: Vec<WorktreeRecord>,
    pub issues: Vec<WorktreeRecoveryIssue>,
    pub integrations: Vec<WorktreeIntegration>,
    pub unavailable_projects: Vec<String>,
}

impl ProjectService {
    /// Whether `path` can host coding worktrees as it stands.
    pub async fn workspace_has_repository(&self, path: PathBuf) -> Result<bool, WorktreeError> {
        self.worktree_manager.workspace_has_repository(path).await
    }

    /// Make `path` a Git repository so new chats can use coding worktrees.
    pub async fn initialize_workspace_repository(&self, path: PathBuf) -> Result<bool, WorktreeError> {
        self.worktree_manager.initialize_repository(path).await
    }

    /// Owner-scoped recovery remains reachable without a live project/sidebar
    /// entry. Diagnostics never grant ownership or authorize a Git operation.
    pub async fn worktree_recovery(&self, user_id: &str) -> Result<WorktreeRecovery, WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        self.reconcile_worktrees_locked().await?;
        let worktrees = self.store.owned_worktrees(user_id).await?;
        let issues = self.store.worktree_issues(user_id).await?;
        let integrations = self.store.owned_pending_integrations(user_id).await?;
        let project_ids: BTreeSet<_> = worktrees
            .iter()
            .map(|r| &r.project_id)
            .chain(issues.iter().filter_map(|r| r.project_id.as_ref()))
            .chain(integrations.iter().map(|r| &r.project_id))
            .collect();
        let mut unavailable_projects = Vec::new();
        for id in project_ids {
            if self.store.get_project(user_id, id).await?.is_none() {
                unavailable_projects.push(id.clone());
            }
        }
        Ok(WorktreeRecovery {
            worktrees,
            issues,
            integrations,
            unavailable_projects,
        })
    }

    async fn record_recovery_issue(
        &self,
        conversation: &WorktreeConversation,
        code: &str,
    ) -> Result<(), WorktreeError> {
        let extra = serde_json::from_str::<serde_json::Value>(&conversation.extra).ok();
        // Retain just the reported location, not arbitrary extra fields that
        // may contain credentials or prompts. This path is display-only.
        let reported_path = extra
            .as_ref()
            .and_then(|value| {
                value
                    .get("worktree")
                    .and_then(|meta| meta.get("path"))
                    .or_else(|| {
                        value
                            .get("worktrees")
                            .and_then(|worktrees| worktrees.as_array())
                            .and_then(|worktrees| worktrees.first())
                            .and_then(|meta| meta.get("path"))
                    })
                    .or_else(|| value.get("workspace"))
            })
            .and_then(|value| value.as_str())
            .map(|value| value.chars().take(4096).collect());
        self.store
            .record_worktree_issue(&WorktreeRecoveryIssue {
                user_id: conversation.user_id.clone(),
                conversation_id: conversation.conversation_id.clone(),
                project_id: conversation.project_id.clone(),
                agent_name: conversation.agent_name.clone(),
                reported_path,
                error_code: code.into(),
                created_at: now_ms(),
                checked_at: now_ms(),
                resolved_at: None,
            })
            .await?;
        warn!(conversation_id = %conversation.conversation_id, error_code = code, "worktree recovery issue recorded");
        Ok(())
    }
    /// Also gate shared/new conversations, which might not have existed when
    /// integration reserved the repository's conversation IDs. The same lock
    /// serializes this preflight with Git application; unresolved receipts keep
    /// new runtimes from writing into a repository awaiting recovery.
    pub async fn validate_workspace_integration(
        &self,
        project_id: Option<&str>,
        workspace: Option<&str>,
    ) -> Result<(), WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        let path = workspace.and_then(|p| std::fs::canonicalize(p).ok());
        if self
            .store
            .pending_integrations_for_recovery()
            .await?
            .iter()
            .any(|receipt| {
                project_id == Some(receipt.project_id.as_str())
                    || path.as_ref().is_some_and(|p| p.starts_with(&receipt.repository_root))
            })
        {
            return Err(WorktreeError::RecoveryRequired);
        }
        Ok(())
    }

    /// Verify the persisted runtime workspace before starting/reusing an agent.
    /// This never allocates a replacement for missing or mismatched work.
    pub async fn validate_runtime_worktree(&self, user_id: &str, conversation_id: &str) -> Result<(), WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        let conversations = self.store.worktree_conversations_for_recovery().await?;
        let candidate = conversations
            .iter()
            .find(|c| c.user_id == user_id && c.conversation_id == conversation_id)
            .ok_or(WorktreeError::OwnershipMismatch)?;
        if let Some(team) = candidate.team_id.as_deref()
            && let Some(child) = self.store.get_subteam(user_id, team).await?
            && child.state != "ready"
        {
            return Err(WorktreeError::OwnershipMismatch);
        }
        let expected = metadata_records(candidate).ok_or(WorktreeError::OwnershipMismatch)?;
        let records = self.store.get_worktrees(user_id, conversation_id).await?;
        if records.len() != expected.len() {
            return Err(WorktreeError::OwnershipMismatch);
        }
        let pending = self.store.pending_integrations_for_recovery().await?;
        for record in records {
            let expected = expected
                .iter()
                .find(|expected| expected.repository_root == record.repository_root)
                .ok_or(WorktreeError::OwnershipMismatch)?;
            if self.store.get_project(user_id, &record.project_id).await?.is_none()
                || !same_identity(&record, expected)
                || !membership_matches(&record, candidate)
            {
                return Err(WorktreeError::OwnershipMismatch);
            }
            if pending
                .iter()
                .any(|receipt| receipt.repository_root == record.repository_root)
            {
                return Err(WorktreeError::RecoveryRequired);
            }
            if record.state == STATE_PARKED {
                // Unarchived, but the eager restore did not run or failed:
                // rebuild from the branch before the agent starts.
                self.restore_record_locked(record.clone()).await?;
            }
            self.worktree_manager.verify(allocation_from_record(&record)).await?;
        }
        Ok(())
    }

    pub(crate) async fn allocate_recorded_worktree(
        &self,
        user_id: &str,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        self.allocate_team_worktree(user_id, repository_root, project_id, conversation_id, None)
            .await
    }

    pub async fn allocate_team_worktree(
        &self,
        user_id: &str,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
        team_id: Option<&str>,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        let waiting = Instant::now();
        let _guard = self.worktree_lock.lock().await;
        info!(
            conversation_id,
            wait_ms = waiting.elapsed().as_millis() as u64,
            "conversation worktree lock acquired"
        );
        self.allocate_team_worktree_locked(user_id, repository_root, project_id, conversation_id, team_id, None)
            .await
    }

    /// Allocate a single worktree or a composite workspace containing one
    /// linked worktree for every nested repository.
    pub async fn allocate_team_workspace(
        &self,
        user_id: &str,
        source_root: PathBuf,
        project_id: String,
        conversation_id: String,
        team_id: Option<&str>,
    ) -> Result<WorkspaceAllocation, WorktreeError> {
        let source_root = std::fs::canonicalize(&source_root)
            .map_err(|error| WorktreeError::io("canonicalize workspace root", error))?;
        let discovery = Instant::now();
        let repositories = self
            .worktree_manager
            .discover_workspace_repositories(source_root.clone())
            .await?;
        info!(
            conversation_id,
            repository_count = repositories.len(),
            discovery_ms = discovery.elapsed().as_millis() as u64,
            "conversation workspace repositories discovered"
        );
        if let [(relative, repository_root)] = repositories.as_slice()
            && relative == Path::new(".")
        {
            let allocation = self
                .allocate_team_worktree(user_id, repository_root.clone(), project_id, conversation_id, team_id)
                .await?;
            return Ok(WorkspaceAllocation {
                source_root,
                workspace_path: allocation.worktree_path.clone(),
                repositories: vec![WorkspaceRepositoryAllocation {
                    relative_path: PathBuf::from("."),
                    allocation,
                }],
                shared_paths: Vec::new(),
                multi_root: false,
            });
        }

        let waiting = Instant::now();
        let _guard = self.worktree_lock.lock().await;
        info!(
            conversation_id,
            wait_ms = waiting.elapsed().as_millis() as u64,
            "conversation worktree lock acquired"
        );
        let mut allocations = Vec::with_capacity(repositories.len());
        for (relative_path, repository_root) in repositories {
            let key = repository_key(&relative_path)?;
            let allocation = self
                .allocate_team_worktree_locked(
                    user_id,
                    repository_root,
                    project_id.clone(),
                    conversation_id.clone(),
                    team_id,
                    Some(key),
                )
                .await?;
            allocations.push(WorkspaceRepositoryAllocation {
                relative_path,
                allocation,
            });
        }
        let composing = Instant::now();
        let (workspace_path, shared_paths) = self
            .worktree_manager
            .compose_workspace(
                source_root.clone(),
                project_id,
                conversation_id.clone(),
                allocations.clone(),
            )
            .await?;
        info!(
            conversation_id,
            repository_count = allocations.len(),
            shared_path_count = shared_paths.len(),
            compose_ms = composing.elapsed().as_millis() as u64,
            "composite conversation workspace ready"
        );
        Ok(WorkspaceAllocation {
            source_root,
            workspace_path,
            repositories: allocations,
            shared_paths,
            multi_root: true,
        })
    }

    #[allow(clippy::too_many_arguments)]
    async fn allocate_team_worktree_locked(
        &self,
        user_id: &str,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
        team_id: Option<&str>,
        repository_key: Option<String>,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        let project = self
            .store
            .get_project(user_id, &project_id)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        let root = std::fs::canonicalize(&repository_root)
            .map_err(|e| WorktreeError::io("canonicalize recorded repository", e))?;
        let root_text = root.to_string_lossy().into_owned();
        let mut record = if let Some(record) = self
            .store
            .get_project_worktree(user_id, &conversation_id, &project_id, &root_text)
            .await?
        {
            record
        } else {
            let single_repository = repository_key.is_none();
            let mut planned = match repository_key {
                Some(repository_key) => {
                    self.worktree_manager
                        .plan_collection_conversation(
                            repository_root,
                            project_id.clone(),
                            conversation_id,
                            repository_key,
                            Some(project.name.clone()),
                        )
                        .await?
                }
                None => {
                    self.worktree_manager
                        .plan_conversation(
                            repository_root,
                            project_id.clone(),
                            conversation_id,
                            Some(project.name.clone()),
                        )
                        .await?
                }
            };
            if let Some(team) = team_id
                && let Some(seed) = self.store.get_subteam(user_id, team).await?
            {
                if seed.project_id != project_id || seed.state == "failed" {
                    warn!(project_id, seed_project_id=%seed.project_id, state=%seed.state, base_ref=%planned.base_ref, seed_base_ref=%seed.base_ref, "subteam worktree identity rejected");
                    return Err(WorktreeError::OwnershipMismatch);
                }
                // Preserve the original branch for single-repository children.
                if single_repository {
                    planned.base_ref = seed.base_ref.clone();
                }
                // Every repository starts from the matching parent leader's
                // immutable snapshot recorded with the child-team intent.
                // Older single-repository children retain the legacy field.
                planned.base_commit = match seed.base_commits_json.as_deref() {
                    Some(encoded) => serde_json::from_str::<std::collections::BTreeMap<String, String>>(encoded)
                        .ok()
                        .and_then(|commits| commits.get(planned.repository_root.to_string_lossy().as_ref()).cloned())
                        .ok_or(WorktreeError::OwnershipMismatch)?,
                    None => seed.base_commit,
                };
            }
            self.store
                .claim_worktree(&record_from_allocation(user_id, &planned))
                .await?
        };
        // Reuse the immutable persisted base even when main has advanced. Never
        // silently replace a previously allocated worktree that went missing.
        if record.state != "allocating" && !Path::new(&record.worktree_path).exists() {
            record.state = "missing".into();
            record.error_code = Some("worktree_missing".into());
            record.checked_at = Some(now_ms());
            self.store.observe_worktree(&record).await?;
            return Err(WorktreeError::OwnershipMismatch);
        }
        match self
            .worktree_manager
            .allocate_planned(allocation_from_record(&record))
            .await
        {
            Ok(allocation) => {
                let observed = self.worktree_manager.verify(allocation.clone()).await?;
                record.state = "ready".into();
                record.head_commit = Some(observed.head_commit);
                record.dirty = observed.dirty;
                record.conflicted = observed.conflicted;
                record.error_code = None;
                record.checked_at = Some(now_ms());
                self.store.observe_worktree(&record).await?;
                info!(
                    conversation_id = %record.conversation_id,
                    repository_root = %record.repository_root,
                    "recorded worktree allocation"
                );
                Ok(allocation)
            }
            Err(error) => {
                record.state = "error".into();
                record.error_code = Some("worktree_allocation_failed".into());
                record.checked_at = Some(now_ms());
                self.store.observe_worktree(&record).await?;
                Err(error)
            }
        }
    }

    /// Upgrade adoption plus read-only Git reconciliation. No checkout, reset,
    /// deletion or automatic allocation is performed during recovery.
    pub async fn reconcile_worktrees(&self) -> Result<Vec<WorktreeRecord>, WorktreeError> {
        let _guard = self.worktree_lock.lock().await;
        self.reconcile_worktrees_locked().await
    }

    pub(crate) async fn reconcile_worktrees_locked(&self) -> Result<Vec<WorktreeRecord>, WorktreeError> {
        let conversations = self.store.worktree_conversations_for_recovery().await?;
        let by_id: HashMap<_, _> = conversations.iter().map(|c| (c.conversation_id.as_str(), c)).collect();
        for conversation in &conversations {
            let existing = self
                .store
                .get_worktrees(&conversation.user_id, &conversation.conversation_id)
                .await?;
            match metadata_records(conversation) {
                Some(expected) => {
                    for record in expected {
                        if existing
                            .iter()
                            .any(|existing| existing.repository_root == record.repository_root)
                        {
                            continue;
                        }
                        // An adoption collision must not transfer ownership. Leave
                        // the original ledger entry untouched and report the ID.
                        if let Err(error) = self.store.claim_worktree(&record).await {
                            if error.is_unique_violation() || matches!(error, aionui_db::DbError::Conflict(_)) {
                                self.record_recovery_issue(conversation, "worktree_adoption_collision")
                                    .await?;
                            } else if matches!(error, aionui_db::DbError::NotFound(_)) {
                                self.record_recovery_issue(conversation, "worktree_owner_missing")
                                    .await?;
                            } else {
                                return Err(error.into());
                            }
                        }
                    }
                }
                None => {
                    self.record_recovery_issue(conversation, "worktree_metadata_incomplete")
                        .await?;
                }
            }
        }
        let mut records = self.store.all_worktrees_for_recovery().await?;
        for record in &mut records {
            // A parked worktree has no folder by design; its branch is the
            // durable copy until the conversation is unarchived.
            if record.state == STATE_PARKED {
                continue;
            }
            record.checked_at = Some(now_ms());
            record.error_code = None;
            let conversation = by_id.get(record.conversation_id.as_str()).copied();
            let project_exists = self
                .store
                .get_project(&record.user_id, &record.project_id)
                .await?
                .is_some();
            let owner_matches = project_exists
                && conversation.is_some_and(|c| {
                    c.user_id == record.user_id && c.project_id.as_deref() == Some(record.project_id.as_str())
                });
            // Once a team owns this work, losing/changing the roster link must
            // not turn it into a standalone chat eligible for a direct base merge.
            let member_matches = conversation.is_some_and(|c| membership_matches(record, c));
            let metadata_matches = conversation
                .and_then(metadata_records)
                .is_some_and(|metadata| metadata.iter().any(|meta| same_identity(record, meta)));
            if let Some(c) = conversation.filter(|_| owner_matches && member_matches) {
                record.team_id.clone_from(&c.team_id);
                record.agent_id.clone_from(&c.agent_id);
                record.agent_name.clone_from(&c.agent_name);
                record.agent_role.clone_from(&c.agent_role);
            }
            let verified = self.worktree_manager.verify(allocation_from_record(record)).await;
            match verified {
                Ok(state) => {
                    record.head_commit = Some(state.head_commit);
                    record.dirty = state.dirty;
                    record.conflicted = state.conflicted;
                    record.state = if !owner_matches || !member_matches {
                        "orphaned"
                    } else if !metadata_matches {
                        "mismatch"
                    } else {
                        "ready"
                    }
                    .into();
                    if !owner_matches {
                        record.error_code = Some("worktree_owner_missing".into());
                    } else if !member_matches {
                        record.error_code = Some("worktree_team_membership_missing".into());
                    } else if !metadata_matches {
                        record.error_code = Some("worktree_metadata_mismatch".into());
                    }
                }
                Err(_) => {
                    record.state = if Path::new(&record.worktree_path).exists() {
                        "mismatch"
                    } else {
                        "missing"
                    }
                    .into();
                    record.error_code = Some(format!("worktree_{}", record.state));
                    // Unknown must never be interpreted as a clean checkout.
                    record.head_commit = None;
                    record.dirty = true;
                }
            }
            self.store.observe_worktree(record).await?;
            if record.state != "ready" {
                warn!(conversation_id = %record.conversation_id, state = %record.state, "worktree recovery requires review");
            }
        }
        for conversation in &conversations {
            let owned: Vec<_> = records
                .iter()
                .filter(|record| {
                    record.user_id == conversation.user_id && record.conversation_id == conversation.conversation_id
                })
                .collect();
            if !owned.is_empty()
                && owned
                    .iter()
                    .all(|record| record.state == "ready" || record.state == STATE_PARKED)
            {
                // A multi-root issue resolves only when every repository owned
                // by the conversation is verified and ready.
                self.store
                    .resolve_worktree_issue(&conversation.user_id, &conversation.conversation_id)
                    .await?;
            }
        }
        info!(count = records.len(), "worktree reconciliation completed");
        Ok(records)
    }

    pub async fn recorded_worktrees(
        &self,
        user_id: &str,
        project_id: &str,
    ) -> Result<Vec<WorktreeRecord>, WorktreeError> {
        self.store
            .get_project(user_id, project_id)
            .await?
            .ok_or(WorktreeError::OwnershipMismatch)?;
        // Refresh is read-only with respect to Git. Canonical records ensure
        // missing roots remain visible instead of disappearing from the UI.
        self.reconcile_worktrees().await?;
        Ok(self.store.list_worktrees(user_id, project_id).await?)
    }
}

pub(super) fn allocation_from_record(record: &WorktreeRecord) -> WorktreeAllocation {
    WorktreeAllocation {
        project_id: record.project_id.clone(),
        conversation_id: record.conversation_id.clone(),
        repository_root: PathBuf::from(&record.repository_root),
        worktree_path: PathBuf::from(&record.worktree_path),
        worktree_name: record.worktree_name.clone(),
        branch_name: record.branch_name.clone(),
        base_ref: record.base_ref.clone(),
        base_commit: record.base_commit.clone(),
        reused: true,
    }
}

fn record_from_allocation(user_id: &str, allocation: &WorktreeAllocation) -> WorktreeRecord {
    WorktreeRecord {
        conversation_id: allocation.conversation_id.clone(),
        user_id: user_id.into(),
        project_id: allocation.project_id.clone(),
        repository_root: allocation.repository_root.to_string_lossy().into_owned(),
        worktree_path: allocation.worktree_path.to_string_lossy().into_owned(),
        worktree_name: allocation.worktree_name.clone(),
        branch_name: allocation.branch_name.clone(),
        base_ref: allocation.base_ref.clone(),
        base_commit: allocation.base_commit.clone(),
        team_id: None,
        agent_id: None,
        agent_name: None,
        agent_role: None,
        state: "allocating".into(),
        head_commit: None,
        dirty: false,
        conflicted: false,
        error_code: None,
        checked_at: None,
        created_at: now_ms(),
        updated_at: now_ms(),
    }
}

fn metadata_records(conversation: &WorktreeConversation) -> Option<Vec<WorktreeRecord>> {
    let extra: serde_json::Value = serde_json::from_str(&conversation.extra).ok()?;
    if let Some(metadata) = extra.get("worktrees").and_then(serde_json::Value::as_array) {
        if extra.get("workspace_kind").and_then(serde_json::Value::as_str) != Some("multi_root") || metadata.is_empty()
        {
            return None;
        }
        return metadata
            .iter()
            .map(|meta| record_from_metadata(conversation, meta))
            .collect();
    }
    let meta = extra.get("worktree")?;
    if extra.get("workspace")?.as_str()? != meta.get("path")?.as_str()? {
        return None;
    }
    Some(vec![record_from_metadata(conversation, meta)?])
}

fn record_from_metadata(conversation: &WorktreeConversation, meta: &serde_json::Value) -> Option<WorktreeRecord> {
    let allocation = WorktreeAllocation {
        project_id: conversation.project_id.clone()?,
        conversation_id: conversation.conversation_id.clone(),
        repository_root: PathBuf::from(meta.get("repository_root")?.as_str()?),
        worktree_path: PathBuf::from(meta.get("path")?.as_str()?),
        worktree_name: meta.get("name")?.as_str()?.into(),
        branch_name: meta.get("branch")?.as_str()?.into(),
        base_ref: meta.get("base_ref")?.as_str()?.into(),
        base_commit: meta.get("base_commit")?.as_str()?.into(),
        reused: true,
    };
    let mut record = record_from_allocation(&conversation.user_id, &allocation);
    record.team_id.clone_from(&conversation.team_id);
    record.agent_id.clone_from(&conversation.agent_id);
    record.agent_name.clone_from(&conversation.agent_name);
    record.agent_role.clone_from(&conversation.agent_role);
    Some(record)
}

fn same_identity(a: &WorktreeRecord, b: &WorktreeRecord) -> bool {
    a.user_id == b.user_id
        && a.project_id == b.project_id
        && a.conversation_id == b.conversation_id
        && a.repository_root == b.repository_root
        && a.worktree_path == b.worktree_path
        && a.branch_name == b.branch_name
        && a.worktree_name == b.worktree_name
        && a.base_ref == b.base_ref
        && a.base_commit == b.base_commit
}

fn membership_matches(record: &WorktreeRecord, conversation: &WorktreeConversation) -> bool {
    record.team_id.is_none() || record.team_id == conversation.team_id
}
