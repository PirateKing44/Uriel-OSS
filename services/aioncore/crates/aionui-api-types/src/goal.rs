//! Goal (D20) wire contract: one goal per conversation, kept working across
//! automatic continuation rounds.
//!
//! Adapted from DeepSeek Harness `packages/goal/goal/src/types.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.

use aionui_common::TimestampMs;
use serde::{Deserialize, Serialize};

/// Event broadcast after any goal mutation, round admission or arming change.
pub const GOAL_CHANGED_EVENT: &str = "goal.changed";

/// Default cap on automatic rounds per goal (DSH uses 256; Uriel uses 25).
pub const DEFAULT_MAX_GOAL_ROUNDS: u32 = 25;

/// Durable continuation phase.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GoalPhase {
    Active,
    Paused,
    Blocked,
    Complete,
}

impl GoalPhase {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Active => "active",
            Self::Paused => "paused",
            Self::Blocked => "blocked",
            Self::Complete => "complete",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        Some(match value {
            "active" => Self::Active,
            "paused" => Self::Paused,
            "blocked" => Self::Blocked,
            "complete" => Self::Complete,
            _ => return None,
        })
    }
}

/// Whether this host process may continue an active goal automatically.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GoalActivation {
    Armed,
    Disarmed,
}

/// Machine-routable and human-readable explanation for a blocked goal.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GoalBlockReason {
    /// Stable lower-kebab-case classification.
    pub code: String,
    /// Non-empty explanation shown to humans and models.
    pub message: String,
}

/// The current goal of a conversation, with its derived counters.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GoalView {
    pub id: String,
    /// Positive; every durable mutation increments it. The compare-and-set key.
    pub revision: u64,
    pub objective: String,
    pub phase: GoalPhase,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blocked_reason: Option<GoalBlockReason>,
    pub max_goal_rounds: u32,
    pub rounds_started: u32,
    pub created_at: TimestampMs,
    pub updated_at: TimestampMs,
    pub activation: GoalActivation,
}

/// Compare-and-set identity for one exact goal revision.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GoalRef {
    pub id: String,
    pub revision: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateGoalRequest {
    pub objective: String,
    #[serde(default)]
    pub max_goal_rounds: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditGoalRequest {
    #[serde(rename = "ref")]
    pub goal_ref: GoalRef,
    #[serde(default)]
    pub objective: Option<String>,
    #[serde(default)]
    pub max_goal_rounds: Option<u32>,
}

/// Body for the pause, resume and clear routes.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GoalRefRequest {
    #[serde(rename = "ref")]
    pub goal_ref: GoalRef,
}

/// Body for `POST /api/conversations/:id/goal/command`: the raw text after `/goal`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GoalCommandRequest {
    pub input: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GoalCommandResultKind {
    Success,
    Error,
}

/// Outcome of a `/goal ...` command, ready to show to the user.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct GoalCommandResponse {
    pub kind: GoalCommandResultKind,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub goal: Option<GoalView>,
}

/// Response of the goal read/mutation routes: the goal, or `null` when none.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GoalResponse {
    pub goal: Option<GoalView>,
}

/// Payload of the `goal.changed` WebSocket event.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GoalChangedPayload {
    pub user_id: String,
    pub conversation_id: String,
    /// `None` after a clear.
    pub goal: Option<GoalView>,
}
