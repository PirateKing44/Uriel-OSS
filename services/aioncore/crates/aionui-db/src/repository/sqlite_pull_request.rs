use async_trait::async_trait;
use sqlx::SqlitePool;

use crate::DbError;
use crate::models::{PullRequestLinkRow, ToolMessageRow};
use crate::repository::pull_request::{ConversationContext, IPullRequestStore};

/// SQLite-backed [`IPullRequestStore`].
#[derive(Clone, Debug)]
pub struct SqlitePullRequestStore {
    pool: SqlitePool,
}

impl SqlitePullRequestStore {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

#[async_trait]
impl IPullRequestStore for SqlitePullRequestStore {
    async fn upsert_link(&self, row: &PullRequestLinkRow) -> Result<(PullRequestLinkRow, bool), DbError> {
        let inserted = sqlx::query(
            "INSERT INTO conversation_pull_requests \
             (id,user_id,conversation_id,url,host,owner,name,number,origin,dismissed,snapshot_json,failure_json, \
              fetched_at,failures,terminal,created_at,updated_at) \
             VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) \
             ON CONFLICT(conversation_id,host,owner,name,number) DO NOTHING",
        )
        .bind(&row.id)
        .bind(&row.user_id)
        .bind(&row.conversation_id)
        .bind(&row.url)
        .bind(&row.host)
        .bind(&row.owner)
        .bind(&row.name)
        .bind(row.number)
        .bind(&row.origin)
        .bind(row.dismissed)
        .bind(&row.snapshot_json)
        .bind(&row.failure_json)
        .bind(row.fetched_at)
        .bind(row.failures)
        .bind(row.terminal)
        .bind(row.created_at)
        .bind(row.updated_at)
        .execute(&self.pool)
        .await?
        .rows_affected()
            > 0;
        let stored: PullRequestLinkRow = sqlx::query_as(
            "SELECT * FROM conversation_pull_requests \
             WHERE conversation_id=? AND host=? AND owner=? AND name=? AND number=?",
        )
        .bind(&row.conversation_id)
        .bind(&row.host)
        .bind(&row.owner)
        .bind(&row.name)
        .bind(row.number)
        .fetch_one(&self.pool)
        .await?;
        Ok((stored, inserted))
    }

    async fn list_links(&self, user_id: &str, conversation_id: &str) -> Result<Vec<PullRequestLinkRow>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM conversation_pull_requests WHERE user_id=? AND conversation_id=? \
             ORDER BY created_at, id",
        )
        .bind(user_id)
        .bind(conversation_id)
        .fetch_all(&self.pool)
        .await?)
    }

    async fn get_link(&self, user_id: &str, id: &str) -> Result<Option<PullRequestLinkRow>, DbError> {
        Ok(
            sqlx::query_as("SELECT * FROM conversation_pull_requests WHERE user_id=? AND id=?")
                .bind(user_id)
                .bind(id)
                .fetch_optional(&self.pool)
                .await?,
        )
    }

    async fn active_links(&self) -> Result<Vec<PullRequestLinkRow>, DbError> {
        Ok(sqlx::query_as(
            "SELECT * FROM conversation_pull_requests WHERE terminal=0 AND dismissed=0 ORDER BY created_at",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    async fn set_dismissed(&self, user_id: &str, id: &str, dismissed: bool, now: i64) -> Result<(), DbError> {
        sqlx::query("UPDATE conversation_pull_requests SET dismissed=?, updated_at=? WHERE user_id=? AND id=?")
            .bind(dismissed)
            .bind(now)
            .bind(user_id)
            .bind(id)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    async fn record_poll(
        &self,
        id: &str,
        snapshot_json: Option<&str>,
        failure_json: Option<&str>,
        fetched_at: i64,
        failures: i64,
        terminal: bool,
    ) -> Result<(), DbError> {
        // A failure keeps the previous snapshot so the card still shows the last known state.
        sqlx::query(
            "UPDATE conversation_pull_requests SET \
               snapshot_json=COALESCE(?, snapshot_json), failure_json=?, fetched_at=?, failures=?, terminal=?, \
               updated_at=? WHERE id=?",
        )
        .bind(snapshot_json)
        .bind(failure_json)
        .bind(fetched_at)
        .bind(failures)
        .bind(terminal)
        .bind(fetched_at)
        .bind(id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    async fn tool_message(&self, conversation_id: &str, id: &str) -> Result<Option<ToolMessageRow>, DbError> {
        Ok(sqlx::query_as(
            "SELECT id, type, content, status FROM messages WHERE conversation_id=? AND id=? \
             AND type IN ('tool_call','acp_tool_call')",
        )
        .bind(conversation_id)
        .bind(id)
        .fetch_optional(&self.pool)
        .await?)
    }

    async fn get_link_by_id(&self, id: &str) -> Result<Option<PullRequestLinkRow>, DbError> {
        Ok(sqlx::query_as("SELECT * FROM conversation_pull_requests WHERE id=?")
            .bind(id)
            .fetch_optional(&self.pool)
            .await?)
    }

    async fn conversation_context(&self, conversation_id: &str) -> Result<Option<ConversationContext>, DbError> {
        let row: Option<(String, Option<String>)> =
            sqlx::query_as("SELECT user_id, json_extract(extra,'$.workspace') FROM conversations WHERE id=?")
                .bind(conversation_id)
                .fetch_optional(&self.pool)
                .await?;
        Ok(row.map(|(user_id, workspace)| ConversationContext { user_id, workspace }))
    }
}
