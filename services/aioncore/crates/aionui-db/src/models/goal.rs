use aionui_common::TimestampMs;
use serde::{Deserialize, Serialize};

/// Row mapping for the `conversation_goals` table: the current goal of one
/// conversation. Phase is stored as its lowercase wire name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, sqlx::FromRow)]
pub struct GoalRow {
    pub conversation_id: String,
    pub user_id: String,
    pub goal_id: String,
    pub revision: i64,
    pub objective: String,
    pub phase: String,
    pub blocked_code: Option<String>,
    pub blocked_message: Option<String>,
    pub max_goal_rounds: i64,
    pub rounds_started: i64,
    pub created_at: TimestampMs,
    pub updated_at: TimestampMs,
}
