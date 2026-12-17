use super::*;
use aionui_api_types::{CreateSubteamRequest, SubteamResponse, TeamAgentInput};
use aionui_db::{DbError, SubteamRecord};

pub(super) fn response(row: SubteamRecord) -> SubteamResponse {
    SubteamResponse {
        child_team_id: row.child_team_id,
        parent_team_id: row.parent_team_id,
        project_id: row.project_id,
        name: row.name,
        brief: row.brief,
        base_commit: row.base_commit,
        state: row.state,
    }
}

impl TeamSessionService {
    /// A review item, not a prompt: never wakes or steers the parent runtime.
    /// Stable per-commit identity makes repeated delivery safe.
    pub async fn handoff_subteam(&self, user: &str, child: &str, summary: &str) -> Result<TeamTaskResponse, TeamError> {
        if summary.trim().is_empty() || summary.len() > 16000 {
            return Err(TeamError::InvalidRequest(
                "A bounded handoff summary is required".into(),
            ));
        }
        let relation = self
            .repo
            .get_subteam(user, child)
            .await?
            .filter(|r| r.state == "ready")
            .ok_or_else(|| TeamError::TeamNotFound(child.into()))?;
        self.load_owned_team(user, &relation.parent_team_id).await?;
        let child_team = self.load_owned_team(user, child).await?;
        let project = self
            .project_service
            .read()
            .ok()
            .and_then(|p| p.clone())
            .ok_or_else(|| TeamError::InvalidRequest("Worktree service unavailable".into()))?;
        let records = project
            .recorded_worktrees(user, &relation.project_id)
            .await
            .map_err(|_| TeamError::InvalidRequest("Worktrees unavailable for handoff".into()))?;
        let leader = records
            .iter()
            .find(|r| {
                r.team_id.as_deref() == Some(child) && r.agent_role.as_deref() == Some("lead") && r.state == "ready"
            })
            .ok_or_else(|| TeamError::InvalidRequest("Subteam leader worktree unavailable".into()))?;
        if leader.dirty || leader.conflicted {
            return Err(TeamError::InvalidRequest(
                "Commit or resolve the subteam leader changes before handoff".into(),
            ));
        }
        let head = leader
            .head_commit
            .as_deref()
            .ok_or_else(|| TeamError::InvalidRequest("Subteam commit unavailable".into()))?;
        let id = format!("subteam-review-{child}-{head}");
        if let Some(row) = self.repo.find_task_by_id(user, &relation.parent_team_id, &id).await? {
            return Ok(task_to_response(&TeamTask::from_row(&row)?));
        }
        let now = now_ms();
        let row = aionui_db::models::TeamTaskRow {
            id, team_id: relation.parent_team_id.clone(), subject: format!("Review subteam: {}", child_team.name),
            description: Some(format!("Subteam: {child}\nSource conversation: {}\nCommit: {head}\n\nReported summary (not independently verified):\n{}\n\nReview the exact commit in Worktrees before integrating. This item does not authorize a merge.", leader.conversation_id, summary.trim())),
            status: "pending".into(), owner: None, blocked_by: "[]".into(), blocks: "[]".into(),
            metadata: Some(serde_json::json!({"subteam_id":child,"source_conversation_id":leader.conversation_id,"source_head":head}).to_string()),
            created_at: now, updated_at: now,
        };
        if let Err(error) = self.repo.create_task(user, &row).await {
            if !error.is_unique_violation() {
                return Err(error.into());
            }
            let existing = self
                .repo
                .find_task_by_id(user, &relation.parent_team_id, &row.id)
                .await?
                .ok_or_else(|| TeamError::TaskNotFound(row.id.clone()))?;
            return Ok(task_to_response(&TeamTask::from_row(&existing)?));
        }
        let task = task_to_response(&TeamTask::from_row(&row)?);
        TeamEventEmitter::new(relation.parent_team_id.clone(), user.into(), self.broadcaster.clone())
            .broadcast_task_changed(task.clone(), aionui_api_types::TeamTaskChange::Created);
        info!(parent_team_id=%relation.parent_team_id, child_team_id=child, task_id=%row.id, "subteam handoff queued for review; no parent prompt sent");
        Ok(task)
    }

    pub async fn list_subteams(&self, user: &str, parent: &str) -> Result<Vec<SubteamResponse>, TeamError> {
        self.load_owned_team(user, parent).await?;
        Ok(self
            .repo
            .list_subteams(user, parent)
            .await?
            .into_iter()
            .map(response)
            .collect())
    }

    /// Keep provisioning alive across a lost HTTP response. Request identity
    /// and partial failure are durable; a retry never creates another team.
    pub async fn create_subteam(
        self: &Arc<Self>,
        user: String,
        parent: String,
        req: CreateSubteamRequest,
    ) -> Result<TeamResponse, TeamError> {
        let service = self.clone();
        tokio::spawn(async move { service.create_subteam_inner(&user, &parent, req).await })
            .await
            .map_err(|_| {
                TeamError::InvalidRequest(
                    "Subteam creation interrupted; check the parent inventory before retrying".into(),
                )
            })?
    }

    async fn create_subteam_inner(
        &self,
        user: &str,
        parent: &str,
        req: CreateSubteamRequest,
    ) -> Result<TeamResponse, TeamError> {
        if req.name.trim().is_empty()
            || req.name.len() > 160
            || req.brief.trim().is_empty()
            || req.brief.len() > 16000
            || req.request_id.len() < 8
            || req.request_id.len() > 80
            || !req.request_id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
        {
            return Err(TeamError::InvalidRequest(
                "A name, assignment brief, and valid request identifier are required".into(),
            ));
        }
        // Lock roster edits, not agent turns: a busy parent's agents
        // keep running. Each child has its own runtime/scheduler/turn IDs.
        let lock = self
            .add_agent_locks
            .entry(parent.into())
            .or_insert_with(|| Arc::new(tokio::sync::Mutex::new(())))
            .clone();
        let _guard = lock.lock().await;
        let parent_row = self
            .repo
            .get_team(user, parent)
            .await?
            .ok_or_else(|| TeamError::TeamNotFound(parent.into()))?;
        let parent_team = Team::from_row(&parent_row)?;
        let retry_intent = if let Some(existing) = self
            .repo
            .list_subteams(user, parent)
            .await?
            .into_iter()
            .find(|r| r.request_id == req.request_id)
        {
            if existing.name != req.name.trim() || existing.brief != req.brief.trim() {
                return Err(
                    DbError::Conflict("Subteam request identifier was reused with different input".into()).into(),
                );
            }
            if existing.state == "ready" {
                return self.get_team(user, &existing.child_team_id).await;
            }
            Some(existing)
        } else {
            None
        };
        if parent_row.workspace_mode != "isolated" || self.repo.get_subteam(user, parent).await?.is_some() {
            return Err(TeamError::InvalidRequest(
                "Subteams require a top-level team with isolated Git worktrees".into(),
            ));
        }
        let project_id = parent_row
            .project_id
            .clone()
            .ok_or_else(|| TeamError::InvalidRequest("Parent team has no project".into()))?;
        let project = self
            .project_service
            .read()
            .ok()
            .and_then(|p| p.clone())
            .ok_or_else(|| TeamError::InvalidRequest("Worktree service unavailable".into()))?;
        let records = project.recorded_worktrees(user, &project_id).await.map_err(|_| {
            TeamError::InvalidRequest("Parent worktrees require recovery before creating a subteam".into())
        })?;
        let lead = parent_team
            .agents
            .iter()
            .find(|a| a.role == TeammateRole::Lead)
            .ok_or_else(|| TeamError::InvalidRequest("Parent leader unavailable".into()))?;
        let leader_records = records
            .iter()
            .filter(|r| {
                r.conversation_id == lead.conversation_id && r.team_id.as_deref() == Some(parent) && r.state == "ready"
            })
            .collect::<Vec<_>>();
        let [base, ..] = leader_records.as_slice() else {
            return Err(TeamError::InvalidRequest("Parent leader worktree unavailable".into()));
        };
        if leader_records.iter().any(|record| record.head_commit.is_none()) {
            return Err(TeamError::InvalidRequest(
                "Every parent leader repository needs a starting commit before creating a subteam".into(),
            ));
        }
        let base_commit = base
            .head_commit
            .clone()
            .ok_or_else(|| TeamError::InvalidRequest("Parent leader commit unavailable".into()))?;
        let mut base_commits = std::collections::BTreeMap::new();
        for record in &leader_records {
            base_commits.insert(
                record.repository_root.clone(),
                record
                    .head_commit
                    .clone()
                    .ok_or_else(|| TeamError::InvalidRequest("Parent leader commit unavailable".into()))?,
            );
        }
        let base_commits_json = serde_json::to_string(&base_commits)
            .map_err(|_| TeamError::InvalidRequest("Unable to record parent repository snapshots".into()))?;
        // Project identity is based on the selected URI, while Git records use
        // real paths (e.g. /var versus /private/var on macOS). Preserve the
        // parent's URI after verifying it still resolves to the recorded repo.
        let parent_workspace = std::fs::canonicalize(&parent_row.workspace).ok();
        let repository_identity_matches =
            parent_workspace.as_deref() == Some(std::path::Path::new(&base.repository_root));
        let collection_identity_matches = parent_workspace.as_ref().is_some_and(|root| {
            leader_records
                .iter()
                .all(|record| std::path::Path::new(&record.repository_root).starts_with(root))
        });
        if !repository_identity_matches && !collection_identity_matches {
            return Err(TeamError::InvalidRequest(
                "Parent repository identity requires review".into(),
            ));
        }
        let multi_root = leader_records.len() > 1;
        let mut inputs = Vec::new();
        let mut seeds = Vec::new();
        for agent in &parent_team.agents {
            let seed = self
                .conversation_port
                .subteam_runtime_seed(user, &agent.conversation_id)
                .await?;
            let model = seed
                .get("current_model_id")
                .and_then(|v| v.as_str())
                .unwrap_or(&agent.model)
                .to_owned();
            inputs.push(TeamAgentInput {
                provider_id: None,
                name: agent.name.clone(),
                role: agent.role.to_string(),
                backend: Some(agent.backend.clone()),
                model,
                assistant_id: agent.assistant_id.clone(),
                conversation_id: None,
                thought_level: None,
                fast_mode: None,
            });
            seeds.push((agent.role, agent.assistant_id.clone(), seed));
        }
        let intent = if let Some(mut existing) = retry_intent {
            if existing.project_id != project_id {
                return Err(TeamError::InvalidRequest(
                    "Subteam project identity requires review".into(),
                ));
            }
            self.repo.retry_subteam(user, &existing.child_team_id).await?;
            info!(parent_team_id=parent, child_team_id=%existing.child_team_id, "subteam creation retry reserved");
            existing.state = "provisioning".into();
            existing
        } else {
            let now = now_ms();
            let intent = SubteamRecord {
                child_team_id: generate_id(),
                parent_team_id: parent.into(),
                user_id: user.into(),
                project_id,
                request_id: req.request_id,
                name: req.name.trim().into(),
                brief: req.brief.trim().into(),
                base_ref: base.base_ref.clone(),
                base_commit,
                base_commits_json: Some(base_commits_json),
                state: "provisioning".into(),
                created_at: now,
                updated_at: now,
            };
            self.repo.claim_subteam(&intent).await?;
            info!(parent_team_id=parent, child_team_id=%intent.child_team_id, "subteam creation reserved");
            intent
        };
        let result = async {
            let child = self.create_team_with_identity(user, CreateTeamRequest { name: intent.name.clone(), agents: inputs,
                workspace: Some(parent_row.workspace.clone()) }, Some("isolated"), intent.child_team_id.clone()).await?;
            // Provisioner emits the leader first. Match the same ordered roster
            // by role; duplicate assistants remain independent slots.
            let mut seed_order = seeds.iter().filter(|(role,_,_)| *role == TeammateRole::Lead)
                .chain(seeds.iter().filter(|(role,_,_)| *role != TeammateRole::Lead));
            for member in &child.assistants {
                let (_, _, seed) = seed_order.next().ok_or_else(|| TeamError::InvalidRequest("Subteam roster snapshot mismatch".into()))?;
                let mut inherited = seed.clone();
                let starting_snapshot = if multi_root {
                    "Starting commits are recorded independently for every repository in this workspace.".to_owned()
                } else {
                    format!("Starting commit: {}.", intent.base_commit)
                };
                inherited["preset_context"] = serde_json::json!(format!("{}\n\nUser-defined subteam assignment (independent of the parent's active work):\n{}\n{} Work only in your assigned worktrees. Return results to this subteam's leader; parent integration requires a separate review.", seed.get("preset_context").and_then(|v| v.as_str()).unwrap_or(""), intent.brief, starting_snapshot));
                self.conversation_port.apply_subteam_runtime_seed(&member.conversation_id, inherited).await?;
            }
            self.load_owned_team(user, parent).await?;
            self.repo.finish_subteam(user, &intent.child_team_id, "ready").await?;
            self.get_team(user, &intent.child_team_id).await
        }.await;
        if result.is_err() {
            // Never remove partially allocated worktrees or retry them under a
            // new identity. Parent inventory exposes the failed intent.
            let _ = self.repo.finish_subteam(user, &intent.child_team_id, "failed").await;
            warn!(parent_team_id=parent, child_team_id=%intent.child_team_id, "subteam provisioning failed; artifacts preserved");
        } else {
            info!(parent_team_id=parent, child_team_id=%intent.child_team_id, "subteam ready; parent runtime unchanged");
            self.broadcast_team_created(user, &intent.child_team_id, &intent.name);
        }
        result
    }
}
