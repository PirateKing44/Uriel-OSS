//! Host side of the model-facing goal tool: `get_goal`, `create_goal`,
//! `update_goal`, with DSH's authority rules applied.
//!
//! Ported from DeepSeek Harness `packages/goal/tool-goal/src/index.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! Differences from DSH: there is no model `resume` action (after a host
//! restart a goal stays paused until the *user* resumes it), and the calling
//! conversation comes from a runtime token rather than an in-process agent.

use std::sync::Arc;

use aionui_api_types::{DEFAULT_MAX_GOAL_ROUNDS, GoalBlockReason, GoalRef, GoalView};
use serde::Deserialize;

use crate::authority::Authority;
use crate::authority::{
    BLOCKED_AFTER_CONSECUTIVE_ROUNDS, ToolRejection, check_block_threshold, completion_authority, require_direct_human,
};
use crate::driver::RoundSender;
use crate::prompt::render_wrapup_context;
use crate::service::GoalService;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum UpdateAction {
    Edit,
    Pause,
    Complete,
    Blocked,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateGoalInput {
    pub goal_id: String,
    pub revision: u64,
    pub action: UpdateAction,
    #[serde(default)]
    pub objective: Option<String>,
    #[serde(default)]
    pub max_goal_rounds: Option<u32>,
    #[serde(default)]
    pub blocked_reason: Option<String>,
}

/// A tool result: the goal after the call, plus a closing-message instruction
/// when an automatic round just finished the goal.
#[derive(Debug, Clone, PartialEq)]
pub struct ToolOutcome {
    pub goal: Option<GoalView>,
    pub wrapup: Option<String>,
}

pub struct GoalTools {
    service: Arc<GoalService>,
    sender: Arc<dyn RoundSender>,
}

impl GoalTools {
    pub fn new(service: Arc<GoalService>, sender: Arc<dyn RoundSender>) -> Self {
        Self { service, sender }
    }

    fn origin(&self, conversation_id: &str) -> crate::authority::TurnOrigin {
        self.service
            .turn_origin(conversation_id, self.sender.turn_active(conversation_id))
    }

    pub async fn get(&self, user_id: &str, conversation_id: &str) -> Result<ToolOutcome, ToolRejection> {
        Ok(ToolOutcome {
            goal: self.service.get(user_id, conversation_id).await?,
            wrapup: None,
        })
    }

    /// Only when the user asked: a model-started round cannot create a goal.
    pub async fn create(
        &self,
        user_id: &str,
        conversation_id: &str,
        objective: &str,
        max_goal_rounds: Option<u32>,
    ) -> Result<ToolOutcome, ToolRejection> {
        require_direct_human(&self.origin(conversation_id))?;
        // A "human" turn also covers cron, cross-session and team messages, so
        // a model-created goal never gets more than the default round budget.
        // A larger cap is the user's call, through the UI or `/goal`.
        if max_goal_rounds.is_some_and(|m| m > DEFAULT_MAX_GOAL_ROUNDS) {
            return Err(ToolRejection::from_parts(
                "GOAL_TOOL_CAP_REQUIRES_USER",
                format!(
                    "the model may set at most {DEFAULT_MAX_GOAL_ROUNDS} goal rounds; ask the user to set a higher limit"
                ),
            ));
        }
        let goal = self
            .service
            .create(user_id, conversation_id, objective, max_goal_rounds)
            .await?;
        Ok(ToolOutcome {
            goal: Some(goal),
            wrapup: None,
        })
    }

    pub async fn update(
        &self,
        user_id: &str,
        conversation_id: &str,
        input: UpdateGoalInput,
    ) -> Result<ToolOutcome, ToolRejection> {
        if input.goal_id.trim().is_empty() || input.goal_id != input.goal_id.trim() || input.revision < 1 {
            return Err(ToolRejection::from_parts(
                "GOAL_TOOL_INVALID_UPDATE",
                "goal_id must be non-empty and revision must be a positive integer",
            ));
        }
        let goal_ref = GoalRef {
            id: input.goal_id.clone(),
            revision: input.revision,
        };
        let origin = self.origin(conversation_id);
        let text = |value: &Option<String>| value.as_deref().filter(|v| !v.is_empty()).map(str::to_owned);
        let goal = match input.action {
            UpdateAction::Edit => {
                require_direct_human(&origin)?;
                // The model may not replace the objective the driver replays
                // each round, nor raise the round cap; the user does both.
                if text(&input.objective).is_some() {
                    return Err(ToolRejection::from_parts(
                        "GOAL_TOOL_EDIT_REQUIRES_USER",
                        "the model cannot change a goal's objective; ask the user to edit it",
                    ));
                }
                let max = input.max_goal_rounds.filter(|m| *m != 0);
                if let Some(max) = max {
                    let current = self.service.get_goal(user_id, conversation_id).await?;
                    if current.is_none_or(|g| max > g.max_goal_rounds) {
                        return Err(ToolRejection::from_parts(
                            "GOAL_TOOL_EDIT_REQUIRES_USER",
                            "the model can lower a goal's round limit but not raise it; ask the user",
                        ));
                    }
                }
                self.service
                    .edit(
                        user_id,
                        conversation_id,
                        &goal_ref,
                        text(&input.objective).as_deref(),
                        max,
                    )
                    .await?
            }
            UpdateAction::Pause => {
                require_direct_human(&origin)?;
                self.service.pause(user_id, conversation_id, &goal_ref).await?
            }
            UpdateAction::Complete | UpdateAction::Blocked => {
                let current = self
                    .service
                    .get_goal(user_id, conversation_id)
                    .await
                    .map_err(ToolRejection::from)?;
                let authority = completion_authority(&origin, current.as_ref())?;
                let reason = text(&input.blocked_reason).filter(|r| !r.trim().is_empty());
                if input.action == UpdateAction::Blocked && reason.is_none() {
                    return Err(ToolRejection::from_parts(
                        "GOAL_TOOL_INVALID_UPDATE",
                        "blocked_reason is required with action blocked",
                    ));
                }
                if let (UpdateAction::Blocked, Some(current)) = (input.action, current.as_ref()) {
                    check_block_threshold(&authority, current, BLOCKED_AFTER_CONSECUTIVE_ROUNDS)?;
                }
                let goal = if input.action == UpdateAction::Complete {
                    self.service.complete(user_id, conversation_id, &goal_ref).await?
                } else {
                    let reason = GoalBlockReason {
                        code: "model-reported".to_owned(),
                        message: reason.unwrap_or_default(),
                    };
                    self.service.block(user_id, conversation_id, &goal_ref, reason).await?
                };
                let wrapup = (authority == Authority::GoalRound).then(|| {
                    render_wrapup_context(
                        &goal.objective,
                        goal.blocked_reason.as_ref().map(|r| r.message.as_str()),
                    )
                });
                return Ok(ToolOutcome {
                    goal: Some(goal),
                    wrapup,
                });
            }
        };
        Ok(ToolOutcome {
            goal: Some(goal),
            wrapup: None,
        })
    }
}
