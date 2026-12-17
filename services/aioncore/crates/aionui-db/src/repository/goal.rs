use crate::error::DbError;
use crate::models::GoalRow;

/// Data access for the single current goal of a conversation.
///
/// Every mutation is a compare-and-set: it names the goal id and revision the
/// caller read, and reports `false` when the stored goal no longer matches, so
/// two writers can never both win.
#[async_trait::async_trait]
pub trait IGoalRepository: Send + Sync {
    /// The conversation's current goal, scoped to its owner.
    async fn get(&self, user_id: &str, conversation_id: &str) -> Result<Option<GoalRow>, DbError>;

    /// Insert a new goal. An existing `complete` goal is replaced; any other
    /// existing goal is left untouched. Returns whether the row was written.
    async fn create(&self, row: &GoalRow) -> Result<bool, DbError>;

    /// Overwrite the goal with `next` if the stored goal still has
    /// `(goal_id, expected_revision)`. Returns whether the row was written.
    async fn update_if_revision(
        &self,
        user_id: &str,
        goal_id: &str,
        expected_revision: i64,
        next: &GoalRow,
    ) -> Result<bool, DbError>;

    /// Record one admitted round (`rounds_started` goes from `expected_rounds`
    /// to the next number) without changing the revision. Returns whether the
    /// stored goal still matched.
    async fn admit_round(
        &self,
        user_id: &str,
        goal_id: &str,
        expected_revision: i64,
        expected_rounds: i64,
        now: i64,
    ) -> Result<bool, DbError>;

    /// Delete the goal if it still has `(goal_id, expected_revision)`.
    async fn delete_if_revision(&self, user_id: &str, goal_id: &str, expected_revision: i64) -> Result<bool, DbError>;

    /// Pause every `active` goal (revision + 1) and return how many were
    /// paused. Run once at host start: arming is in memory only.
    async fn pause_all_active(&self, now: i64) -> Result<u64, DbError>;
}
