use sqlx::SqlitePool;

use crate::error::DbError;
use crate::models::GoalRow;
use crate::repository::IGoalRepository;

/// SQLite-backed implementation of [`IGoalRepository`].
#[derive(Clone, Debug)]
pub struct SqliteGoalRepository {
    pool: SqlitePool,
}

impl SqliteGoalRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

#[async_trait::async_trait]
impl IGoalRepository for SqliteGoalRepository {
    async fn get(&self, user_id: &str, conversation_id: &str) -> Result<Option<GoalRow>, DbError> {
        let row =
            sqlx::query_as::<_, GoalRow>("SELECT * FROM conversation_goals WHERE conversation_id = ? AND user_id = ?")
                .bind(conversation_id)
                .bind(user_id)
                .fetch_optional(&self.pool)
                .await?;
        Ok(row)
    }

    async fn create(&self, row: &GoalRow) -> Result<bool, DbError> {
        let result = sqlx::query(
            "INSERT INTO conversation_goals \
             (conversation_id, user_id, goal_id, revision, objective, phase, blocked_code, blocked_message, \
              max_goal_rounds, rounds_started, created_at, updated_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) \
             ON CONFLICT(conversation_id) DO UPDATE SET \
                user_id = excluded.user_id, goal_id = excluded.goal_id, revision = excluded.revision, \
                objective = excluded.objective, phase = excluded.phase, blocked_code = excluded.blocked_code, \
                blocked_message = excluded.blocked_message, max_goal_rounds = excluded.max_goal_rounds, \
                rounds_started = excluded.rounds_started, created_at = excluded.created_at, \
                updated_at = excluded.updated_at \
             WHERE conversation_goals.phase = 'complete' AND conversation_goals.user_id = excluded.user_id",
        )
        .bind(&row.conversation_id)
        .bind(&row.user_id)
        .bind(&row.goal_id)
        .bind(row.revision)
        .bind(&row.objective)
        .bind(&row.phase)
        .bind(&row.blocked_code)
        .bind(&row.blocked_message)
        .bind(row.max_goal_rounds)
        .bind(row.rounds_started)
        .bind(row.created_at)
        .bind(row.updated_at)
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected() == 1)
    }

    async fn update_if_revision(
        &self,
        user_id: &str,
        goal_id: &str,
        expected_revision: i64,
        next: &GoalRow,
    ) -> Result<bool, DbError> {
        let result = sqlx::query(
            "UPDATE conversation_goals SET revision = ?, objective = ?, phase = ?, blocked_code = ?, \
             blocked_message = ?, max_goal_rounds = ?, rounds_started = ?, updated_at = ? \
             WHERE conversation_id = ? AND user_id = ? AND goal_id = ? AND revision = ?",
        )
        .bind(next.revision)
        .bind(&next.objective)
        .bind(&next.phase)
        .bind(&next.blocked_code)
        .bind(&next.blocked_message)
        .bind(next.max_goal_rounds)
        .bind(next.rounds_started)
        .bind(next.updated_at)
        .bind(&next.conversation_id)
        .bind(user_id)
        .bind(goal_id)
        .bind(expected_revision)
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected() == 1)
    }

    async fn admit_round(
        &self,
        user_id: &str,
        goal_id: &str,
        expected_revision: i64,
        expected_rounds: i64,
        now: i64,
    ) -> Result<bool, DbError> {
        let result = sqlx::query(
            "UPDATE conversation_goals SET rounds_started = rounds_started + 1, updated_at = MAX(updated_at, ?) \
             WHERE user_id = ? AND goal_id = ? AND revision = ? AND rounds_started = ? \
               AND phase = 'active' AND rounds_started < max_goal_rounds",
        )
        .bind(now)
        .bind(user_id)
        .bind(goal_id)
        .bind(expected_revision)
        .bind(expected_rounds)
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected() == 1)
    }

    async fn delete_if_revision(&self, user_id: &str, goal_id: &str, expected_revision: i64) -> Result<bool, DbError> {
        let result = sqlx::query("DELETE FROM conversation_goals WHERE user_id = ? AND goal_id = ? AND revision = ?")
            .bind(user_id)
            .bind(goal_id)
            .bind(expected_revision)
            .execute(&self.pool)
            .await?;
        Ok(result.rows_affected() == 1)
    }

    async fn pause_all_active(&self, now: i64) -> Result<u64, DbError> {
        let result = sqlx::query(
            "UPDATE conversation_goals SET phase = 'paused', revision = revision + 1, updated_at = MAX(updated_at, ?) \
             WHERE phase = 'active'",
        )
        .bind(now)
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::init_database_memory;

    const USER: &str = "system_default_user";

    async fn setup() -> (SqliteGoalRepository, crate::Database) {
        let db = init_database_memory().await.unwrap();
        for id in ["conv_a", "conv_b"] {
            sqlx::query("INSERT INTO conversations (id, user_id, name, type, created_at, updated_at) VALUES (?, ?, 'c', 'acp', 1, 1)")
                .bind(id)
                .bind(USER)
                .execute(db.pool())
                .await
                .unwrap();
        }
        (SqliteGoalRepository::new(db.pool().clone()), db)
    }

    fn row(conv: &str, goal: &str) -> GoalRow {
        GoalRow {
            conversation_id: conv.to_owned(),
            user_id: USER.to_owned(),
            goal_id: goal.to_owned(),
            revision: 1,
            objective: "ship it".to_owned(),
            phase: "active".to_owned(),
            blocked_code: None,
            blocked_message: None,
            max_goal_rounds: 25,
            rounds_started: 0,
            created_at: 10,
            updated_at: 10,
        }
    }

    #[tokio::test]
    async fn create_refuses_to_replace_an_unfinished_goal_but_replaces_a_complete_one() {
        let (repo, _db) = setup().await;
        assert!(repo.create(&row("conv_a", "g1")).await.unwrap());
        assert!(
            !repo.create(&row("conv_a", "g2")).await.unwrap(),
            "active goal must survive"
        );
        assert_eq!(repo.get(USER, "conv_a").await.unwrap().unwrap().goal_id, "g1");

        let mut done = row("conv_a", "g1");
        done.revision = 2;
        done.phase = "complete".to_owned();
        assert!(repo.update_if_revision(USER, "g1", 1, &done).await.unwrap());
        assert!(repo.create(&row("conv_a", "g2")).await.unwrap());
        let current = repo.get(USER, "conv_a").await.unwrap().unwrap();
        assert_eq!((current.goal_id.as_str(), current.revision), ("g2", 1));
    }

    #[tokio::test]
    async fn update_is_compare_and_set_on_goal_id_and_revision() {
        let (repo, _db) = setup().await;
        repo.create(&row("conv_a", "g1")).await.unwrap();
        let mut next = row("conv_a", "g1");
        next.revision = 2;
        next.phase = "paused".to_owned();
        assert!(
            !repo.update_if_revision(USER, "g1", 7, &next).await.unwrap(),
            "stale revision"
        );
        assert!(
            !repo.update_if_revision(USER, "other", 1, &next).await.unwrap(),
            "wrong goal id"
        );
        assert!(
            !repo.update_if_revision("someone_else", "g1", 1, &next).await.unwrap(),
            "wrong user"
        );
        assert!(repo.update_if_revision(USER, "g1", 1, &next).await.unwrap());
        assert!(
            !repo.update_if_revision(USER, "g1", 1, &next).await.unwrap(),
            "second writer loses"
        );
    }

    #[tokio::test]
    async fn admit_round_counts_once_and_stops_at_the_cap() {
        let (repo, _db) = setup().await;
        let mut capped = row("conv_a", "g1");
        capped.max_goal_rounds = 2;
        repo.create(&capped).await.unwrap();
        assert!(repo.admit_round(USER, "g1", 1, 0, 20).await.unwrap());
        assert!(
            !repo.admit_round(USER, "g1", 1, 0, 20).await.unwrap(),
            "same expected count twice"
        );
        assert!(repo.admit_round(USER, "g1", 1, 1, 21).await.unwrap());
        assert!(!repo.admit_round(USER, "g1", 1, 2, 22).await.unwrap(), "cap reached");
        assert_eq!(repo.get(USER, "conv_a").await.unwrap().unwrap().rounds_started, 2);
    }

    #[tokio::test]
    async fn delete_pause_all_and_isolation() {
        let (repo, _db) = setup().await;
        repo.create(&row("conv_a", "g1")).await.unwrap();
        repo.create(&row("conv_b", "g2")).await.unwrap();
        assert!(repo.get("someone_else", "conv_a").await.unwrap().is_none());
        assert_eq!(repo.pause_all_active(50).await.unwrap(), 2);
        let paused = repo.get(USER, "conv_a").await.unwrap().unwrap();
        assert_eq!((paused.phase.as_str(), paused.revision), ("paused", 2));
        assert_eq!(repo.pause_all_active(51).await.unwrap(), 0);
        assert!(!repo.delete_if_revision(USER, "g1", 1).await.unwrap(), "stale revision");
        assert!(repo.delete_if_revision(USER, "g1", 2).await.unwrap());
        assert!(repo.get(USER, "conv_a").await.unwrap().is_none());
    }

    #[tokio::test]
    async fn deleting_the_conversation_removes_its_goal() {
        let (repo, db) = setup().await;
        repo.create(&row("conv_a", "g1")).await.unwrap();
        sqlx::query("DELETE FROM conversations WHERE id = 'conv_a'")
            .execute(db.pool())
            .await
            .unwrap();
        assert!(repo.get(USER, "conv_a").await.unwrap().is_none());
    }
}
