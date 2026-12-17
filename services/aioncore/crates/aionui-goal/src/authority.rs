//! Who may change a goal when the caller is the model.
//!
//! Ported from DeepSeek Harness `packages/goal/tool-goal/src/authority.ts` and
//! the policy in `packages/goal/tool-goal/src/index.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! The rules: create and edit need a direct human turn (the user asked); complete
//! and blocked also work during an automatic round of this exact goal; blocked
//! needs the same condition across at least `blocked_after_rounds` rounds. DSH
//! reads "who started this turn" from its session event log; Uriel has no such
//! log, so the driver records the round it sent and the caller passes in
//! whether a turn is open ([`TurnOrigin`]).

use crate::domain::{Goal, GoalError};

/// Rounds that must have run before the model may mark a goal blocked.
pub const BLOCKED_AFTER_CONSECUTIVE_ROUNDS: u32 = 3;

/// What started the conversation's open turn.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TurnOrigin {
    /// No turn is open: a tool call cannot be legitimate.
    None,
    /// A message from the user (or any non-goal producer).
    Human,
    /// An automatic continuation sent by the round driver.
    GoalRound { goal_id: String, revision: u64, round: u32 },
}

/// The authority a state-changing call was granted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Authority {
    DirectHuman,
    GoalRound,
}

/// A rejected model call: stable code plus message (DSH `GOAL_TOOL_*`).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{message}")]
pub struct ToolRejection {
    pub code: &'static str,
    pub message: String,
}

impl ToolRejection {
    /// A rejection with a code that is not a [`GoalError`] code.
    pub fn from_parts(code: &'static str, message: impl Into<String>) -> Self {
        Self::new(code, message)
    }

    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl From<GoalError> for ToolRejection {
    fn from(error: GoalError) -> Self {
        Self {
            code: error.code(),
            message: error.to_string(),
        }
    }
}

/// Require a turn the user started (create, edit, pause).
pub fn require_direct_human(origin: &TurnOrigin) -> Result<(), ToolRejection> {
    match origin {
        TurnOrigin::Human => Ok(()),
        TurnOrigin::None => Err(ToolRejection::new(
            "GOAL_TOOL_DRIVER_REQUIRED",
            "goal tools require an open model turn",
        )),
        TurnOrigin::GoalRound { .. } => Err(ToolRejection::new(
            "GOAL_TOOL_AUTHORITY_REQUIRED",
            "this goal operation requires a direct human turn on a top-level agent",
        )),
    }
}

/// Resolve completion authority: a human turn, or the exact round of `goal`.
pub fn completion_authority(origin: &TurnOrigin, goal: Option<&Goal>) -> Result<Authority, ToolRejection> {
    match origin {
        TurnOrigin::Human => Ok(Authority::DirectHuman),
        TurnOrigin::GoalRound {
            goal_id,
            revision,
            round,
        } if goal.is_some_and(|g| g.id == *goal_id && g.revision == *revision && g.rounds_started == *round) => {
            Ok(Authority::GoalRound)
        }
        TurnOrigin::None => Err(ToolRejection::new(
            "GOAL_TOOL_DRIVER_REQUIRED",
            "goal tools require an open model turn",
        )),
        TurnOrigin::GoalRound { .. } => Err(ToolRejection::new(
            "GOAL_TOOL_AUTHORITY_REQUIRED",
            "complete and blocked require a direct human turn or the current goal round",
        )),
    }
}

/// Enforce the self-block lower bound for an autonomous `blocked` report.
pub fn check_block_threshold(authority: &Authority, goal: &Goal, blocked_after: u32) -> Result<(), ToolRejection> {
    if *authority == Authority::GoalRound && goal.rounds_started < blocked_after {
        return Err(ToolRejection::new(
            "GOAL_TOOL_BLOCK_THRESHOLD",
            format!(
                "blocked requires at least {blocked_after} consecutive goal rounds; current round is {}",
                goal.rounds_started
            ),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn goal(rounds: u32) -> Goal {
        let mut g = Goal::create("g1".into(), "obj", 25, 1).unwrap();
        g.rounds_started = rounds;
        g
    }

    fn round(goal: &Goal) -> TurnOrigin {
        TurnOrigin::GoalRound {
            goal_id: goal.id.clone(),
            revision: goal.revision,
            round: goal.rounds_started,
        }
    }

    #[test]
    fn create_edit_and_pause_need_a_human_turn() {
        assert!(require_direct_human(&TurnOrigin::Human).is_ok());
        let in_round = TurnOrigin::GoalRound {
            goal_id: "g1".into(),
            revision: 1,
            round: 1,
        };
        assert_eq!(
            require_direct_human(&in_round).unwrap_err().code,
            "GOAL_TOOL_AUTHORITY_REQUIRED"
        );
        assert_eq!(
            require_direct_human(&TurnOrigin::None).unwrap_err().code,
            "GOAL_TOOL_DRIVER_REQUIRED"
        );
    }

    #[test]
    fn complete_is_allowed_for_a_human_turn_or_the_exact_current_round() {
        let g = goal(2);
        assert_eq!(
            completion_authority(&TurnOrigin::Human, Some(&g)),
            Ok(Authority::DirectHuman)
        );
        assert_eq!(completion_authority(&round(&g), Some(&g)), Ok(Authority::GoalRound));
    }

    #[test]
    fn a_stale_or_foreign_round_cannot_complete() {
        let g = goal(2);
        let mut stale_round = round(&g);
        if let TurnOrigin::GoalRound { round, .. } = &mut stale_round {
            *round = 1;
        }
        assert_eq!(
            completion_authority(&stale_round, Some(&g)).unwrap_err().code,
            "GOAL_TOOL_AUTHORITY_REQUIRED"
        );
        let mut edited = g.clone();
        edited.revision = 2;
        assert_eq!(
            completion_authority(&round(&g), Some(&edited)).unwrap_err().code,
            "GOAL_TOOL_AUTHORITY_REQUIRED",
            "an edit since the round was sent invalidates its authority"
        );
        assert_eq!(
            completion_authority(&round(&g), None).unwrap_err().code,
            "GOAL_TOOL_AUTHORITY_REQUIRED"
        );
        assert_eq!(
            completion_authority(&TurnOrigin::None, Some(&g)).unwrap_err().code,
            "GOAL_TOOL_DRIVER_REQUIRED"
        );
    }

    #[test]
    fn blocked_needs_three_rounds_from_the_model_but_not_from_a_human() {
        let early = goal(2);
        assert_eq!(
            check_block_threshold(&Authority::GoalRound, &early, 3)
                .unwrap_err()
                .code,
            "GOAL_TOOL_BLOCK_THRESHOLD"
        );
        assert!(check_block_threshold(&Authority::GoalRound, &goal(3), 3).is_ok());
        assert!(check_block_threshold(&Authority::DirectHuman, &early, 3).is_ok());
    }
}
