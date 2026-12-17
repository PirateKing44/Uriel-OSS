use aionui_common::now_ms;

use crate::{
    DbError, IWorktreeStore, SqliteProjectStore, WorktreeConversation, WorktreeIntegration, WorktreeRecord,
    WorktreeRecoveryIssue,
};

#[async_trait::async_trait]
impl IWorktreeStore for SqliteProjectStore {
    async fn get_subteam(&self, user: &str, child: &str) -> Result<Option<crate::SubteamRecord>, DbError> {
        super::subteam::get(&self.pool, user, child).await
    }
    async fn owned_worktrees(&self, user_id: &str) -> Result<Vec<WorktreeRecord>, DbError> {
        Ok(
            sqlx::query_as("SELECT * FROM worktree_records WHERE user_id=? ORDER BY created_at,conversation_id")
                .bind(user_id)
                .fetch_all(&self.pool)
                .await?,
        )
    }

    async fn record_worktree_issue(&self, issue: &WorktreeRecoveryIssue) -> Result<(), DbError> {
        // Keep the first diagnostic snapshot if the conversation later changes
        // or disappears. Re-observation updates only the error and timestamps.
        sqlx::query(
            "INSERT INTO worktree_recovery_issues \
             (user_id,conversation_id,project_id,agent_name,reported_path,error_code,created_at,checked_at) \
             VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(user_id,conversation_id) DO UPDATE SET \
             error_code=excluded.error_code,checked_at=excluded.checked_at,resolved_at=NULL",
        )
        .bind(&issue.user_id)
        .bind(&issue.conversation_id)
        .bind(&issue.project_id)
        .bind(&issue.agent_name)
        .bind(&issue.reported_path)
        .bind(&issue.error_code)
        .bind(issue.created_at)
        .bind(issue.checked_at)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    async fn resolve_worktree_issue(&self, user_id: &str, conversation_id: &str) -> Result<(), DbError> {
        sqlx::query("UPDATE worktree_recovery_issues SET resolved_at=? WHERE user_id=? AND conversation_id=? AND resolved_at IS NULL")
            .bind(now_ms()).bind(user_id).bind(conversation_id).execute(&self.pool).await?;
        Ok(())
    }

    async fn worktree_issues(&self, user_id: &str) -> Result<Vec<WorktreeRecoveryIssue>, DbError> {
        Ok(
            sqlx::query_as(
                "SELECT * FROM worktree_recovery_issues WHERE user_id=? ORDER BY created_at,conversation_id",
            )
            .bind(user_id)
            .fetch_all(&self.pool)
            .await?,
        )
    }

    async fn owned_pending_integrations(&self, user_id: &str) -> Result<Vec<WorktreeIntegration>, DbError> {
        Ok(sqlx::query_as("SELECT * FROM worktree_integrations WHERE user_id=? AND state IN ('prepared','needs_recovery') ORDER BY created_at,integration_id")
            .bind(user_id).fetch_all(&self.pool).await?)
    }

    async fn repository_conversations(&self, repository_root: &str) -> Result<Vec<String>, DbError> {
        Ok(sqlx::query_scalar(
            "SELECT id FROM conversations WHERE project_id IN \
             (SELECT project_id FROM worktree_records WHERE repository_root=?) \
             OR json_extract(extra,'$.workspace')=? \
             OR substr(json_extract(extra,'$.workspace'),1,length(?)+1)=? || '/' \
             OR json_extract(extra,'$.worktree.repository_root')=?",
        )
        .bind(repository_root)
        .bind(repository_root)
        .bind(repository_root)
        .bind(repository_root)
        .bind(repository_root)
        .fetch_all(&self.pool)
        .await?)
    }

    async fn create_integration_review(&self, r: &WorktreeIntegration) -> Result<(), DbError> {
        if r.state != "reviewed" || r.result_head.is_some() || r.approved_at.is_some() {
            return Err(DbError::Conflict("invalid integration review".into()));
        }
        let result = sqlx::query(
            "INSERT INTO worktree_integrations (integration_id,user_id,project_id,source_conversation_id,\
             target_conversation_id,repository_root,target_path,target_branch_ref,source_head,target_head,\
             state,created_at,updated_at) SELECT ?,?,?,?,?,?,?,?,?,?,'reviewed',?,? \
             WHERE EXISTS (SELECT 1 FROM projects WHERE user_id=? AND project_id=?)",
        )
        .bind(&r.integration_id)
        .bind(&r.user_id)
        .bind(&r.project_id)
        .bind(&r.source_conversation_id)
        .bind(&r.target_conversation_id)
        .bind(&r.repository_root)
        .bind(&r.target_path)
        .bind(&r.target_branch_ref)
        .bind(&r.source_head)
        .bind(&r.target_head)
        .bind(r.created_at)
        .bind(r.updated_at)
        .bind(&r.user_id)
        .bind(&r.project_id)
        .execute(&self.pool)
        .await?;
        if result.rows_affected() != 1 {
            return Err(DbError::NotFound("integration project".into()));
        }
        Ok(())
    }

    async fn get_integration(
        &self,
        user_id: &str,
        integration_id: &str,
    ) -> Result<Option<WorktreeIntegration>, DbError> {
        Ok(
            sqlx::query_as("SELECT * FROM worktree_integrations WHERE user_id=? AND integration_id=?")
                .bind(user_id)
                .bind(integration_id)
                .fetch_optional(&self.pool)
                .await?,
        )
    }

    async fn list_integrations(&self, user_id: &str, project_id: &str) -> Result<Vec<WorktreeIntegration>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM worktree_integrations WHERE user_id=? AND project_id=? ORDER BY created_at DESC",
        )
        .bind(user_id)
        .bind(project_id)
        .fetch_all(&self.pool)
        .await?)
    }

    async fn pending_integrations_for_recovery(&self) -> Result<Vec<WorktreeIntegration>, DbError> {
        Ok(
            sqlx::query_as("SELECT * FROM worktree_integrations WHERE state IN ('prepared','needs_recovery')")
                .fetch_all(&self.pool)
                .await?,
        )
    }

    async fn transition_integration(&self, r: &WorktreeIntegration, expected: &str) -> Result<(), DbError> {
        let valid = matches!(
            (expected, r.state.as_str()),
            ("reviewed", "prepared" | "rejected")
                | ("prepared", "applied" | "needs_recovery")
                | ("needs_recovery", "applied" | "needs_recovery")
        );
        if !valid || (r.state != "rejected" && (r.result_head.is_none() || r.approved_at.is_none())) {
            return Err(DbError::Conflict("invalid integration transition".into()));
        }
        let changed = sqlx::query(
            "UPDATE worktree_integrations SET state=?,result_head=COALESCE(result_head,?),\
             approved_at=COALESCE(approved_at,?),error_code=?,updated_at=? \
             WHERE integration_id=? AND user_id=? AND state=? AND (result_head IS NULL OR result_head=?)",
        )
        .bind(&r.state)
        .bind(&r.result_head)
        .bind(r.approved_at)
        .bind(&r.error_code)
        .bind(now_ms())
        .bind(&r.integration_id)
        .bind(&r.user_id)
        .bind(expected)
        .bind(&r.result_head)
        .execute(&self.pool)
        .await?;
        if changed.rows_affected() != 1 {
            return Err(DbError::Conflict("integration changed or unavailable".into()));
        }
        Ok(())
    }

    async fn claim_worktree(&self, record: &WorktreeRecord) -> Result<WorktreeRecord, DbError> {
        let now = now_ms();
        // INSERT first obtains SQLite's write reservation. A competing claimant
        // cannot interleave the collision check with another identity's insert.
        let mut tx = self.pool.begin().await?;
        sqlx::query(
            "INSERT INTO worktree_records \
             (conversation_id,user_id,project_id,repository_root,worktree_path,worktree_name,branch_name,\
              base_ref,base_commit,team_id,agent_id,agent_name,agent_role,state,created_at,updated_at) \
             SELECT ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,? \
             WHERE EXISTS (SELECT 1 FROM projects WHERE project_id=? AND user_id=?) \
             ON CONFLICT(conversation_id,repository_root) DO NOTHING",
        )
        .bind(&record.conversation_id)
        .bind(&record.user_id)
        .bind(&record.project_id)
        .bind(&record.repository_root)
        .bind(&record.worktree_path)
        .bind(&record.worktree_name)
        .bind(&record.branch_name)
        .bind(&record.base_ref)
        .bind(&record.base_commit)
        .bind(&record.team_id)
        .bind(&record.agent_id)
        .bind(&record.agent_name)
        .bind(&record.agent_role)
        .bind(&record.state)
        .bind(now)
        .bind(now)
        .bind(&record.project_id)
        .bind(&record.user_id)
        .execute(&mut *tx)
        .await?;
        let existing = sqlx::query_as::<_, WorktreeRecord>(
            "SELECT * FROM worktree_records WHERE conversation_id=? AND repository_root=? AND user_id=?",
        )
        .bind(&record.conversation_id)
        .bind(&record.repository_root)
        .bind(&record.user_id)
        .fetch_optional(&mut *tx)
        .await?
        .ok_or_else(|| DbError::NotFound("worktree project or owner".into()))?;
        if existing.project_id != record.project_id
            || existing.repository_root != record.repository_root
            || existing.worktree_path != record.worktree_path
            || existing.worktree_name != record.worktree_name
            || existing.branch_name != record.branch_name
        {
            return Err(DbError::Conflict("worktree identity is immutable".into()));
        }
        tx.commit().await?;
        Ok(existing)
    }

    async fn get_worktree(&self, user_id: &str, conversation_id: &str) -> Result<Option<WorktreeRecord>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM worktree_records WHERE user_id=? AND conversation_id=? ORDER BY repository_root LIMIT 1",
        )
        .bind(user_id)
        .bind(conversation_id)
        .fetch_optional(&self.pool)
        .await?)
    }

    async fn get_project_worktree(
        &self,
        user_id: &str,
        conversation_id: &str,
        project_id: &str,
        repository_root: &str,
    ) -> Result<Option<WorktreeRecord>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM worktree_records WHERE user_id=? AND conversation_id=? AND project_id=? AND repository_root=?",
        )
        .bind(user_id)
        .bind(conversation_id)
        .bind(project_id)
        .bind(repository_root)
        .fetch_optional(&self.pool)
        .await?)
    }

    async fn get_worktrees(&self, user_id: &str, conversation_id: &str) -> Result<Vec<WorktreeRecord>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM worktree_records WHERE user_id=? AND conversation_id=? ORDER BY repository_root",
        )
        .bind(user_id)
        .bind(conversation_id)
        .fetch_all(&self.pool)
        .await?)
    }

    async fn list_worktrees(&self, user_id: &str, project_id: &str) -> Result<Vec<WorktreeRecord>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM worktree_records WHERE user_id=? AND project_id=? ORDER BY created_at,conversation_id",
        )
        .bind(user_id)
        .bind(project_id)
        .fetch_all(&self.pool)
        .await?)
    }

    async fn all_worktrees_for_recovery(&self) -> Result<Vec<WorktreeRecord>, DbError> {
        Ok(
            sqlx::query_as("SELECT * FROM worktree_records ORDER BY created_at,conversation_id")
                .fetch_all(&self.pool)
                .await?,
        )
    }

    async fn worktree_conversations_for_recovery(&self) -> Result<Vec<WorktreeConversation>, DbError> {
        Ok(sqlx::query_as(
            "SELECT c.id AS conversation_id,c.user_id,c.project_id,c.extra,t.id AS team_id,\
             json_extract(c.extra,'$.agent_id') AS agent_id,\
             COALESCE(json_extract(slot.value,'$.name'),c.name) AS agent_name,\
             COALESCE(json_extract(slot.value,'$.role'),'chat') AS agent_role,\
             c.archived_at \
             FROM conversations c \
             LEFT JOIN (teams t JOIN json_each(t.agents) slot) \
             ON t.user_id=c.user_id AND json_extract(slot.value,'$.conversation_id')=c.id \
             WHERE json_extract(c.extra,'$.workspace_mode')='worktree'",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    async fn observe_worktree(&self, record: &WorktreeRecord) -> Result<(), DbError> {
        let result = sqlx::query(
            "UPDATE worktree_records SET team_id=?,agent_id=?,agent_name=?,agent_role=?,state=?,\
             head_commit=?,dirty=?,conflicted=?,error_code=?,checked_at=?,updated_at=? \
             WHERE conversation_id=? AND repository_root=? AND user_id=?",
        )
        .bind(&record.team_id)
        .bind(&record.agent_id)
        .bind(&record.agent_name)
        .bind(&record.agent_role)
        .bind(&record.state)
        .bind(&record.head_commit)
        .bind(record.dirty)
        .bind(record.conflicted)
        .bind(&record.error_code)
        .bind(record.checked_at)
        .bind(now_ms())
        .bind(&record.conversation_id)
        .bind(&record.repository_root)
        .bind(&record.user_id)
        .execute(&self.pool)
        .await?;
        if result.rows_affected() != 1 {
            return Err(DbError::NotFound("worktree".into()));
        }
        Ok(())
    }

    async fn transfer_worktrees(&self, user_id: &str, from: &str, to: &str) -> Result<u64, DbError> {
        let result = sqlx::query(
            "UPDATE worktree_records SET conversation_id=?,updated_at=? WHERE user_id=? AND conversation_id=?",
        )
        .bind(to)
        .bind(now_ms())
        .bind(user_id)
        .bind(from)
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected())
    }
}
