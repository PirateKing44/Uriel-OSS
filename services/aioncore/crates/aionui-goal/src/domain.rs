//! Pure goal state machine: validation and phase transitions, no I/O.
//!
//! Ported from DeepSeek Harness `packages/goal/goal/src/{types,fold,domain,index}.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! DSH derives goal state by folding a session event log. Uriel keeps one
//! database row per conversation, so what is ported here is the part of the
//! fold that matters: which transitions are legal, what each one keeps and what
//! it resets, and the stable error codes. Every transition returns a new
//! revision (`revision + 1`) or an error; the caller persists it with a
//! compare-and-set on the revision it read.

use aionui_api_types::{GoalBlockReason, GoalPhase, GoalRef};
use aionui_common::TimestampMs;

/// Stable error codes for rejected goal reads and mutations (DSH `GoalErrorCode`).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum GoalError {
    #[error("no current goal")]
    NotFound,
    #[error("goal \"{id}\" already exists with phase \"{phase}\"")]
    AlreadyExists { id: String, phase: &'static str },
    #[error("stale goal ref \"{ref_id}\" revision {ref_revision}; current is \"{id}\" revision {revision}")]
    StaleRevision {
        ref_id: String,
        ref_revision: u64,
        id: String,
        revision: u64,
    },
    #[error("goal objective must be a non-empty string")]
    InvalidObjective,
    #[error("{0}")]
    InvalidMaxRounds(String),
    #[error("goal block reason requires a lower-kebab-case code and a non-empty message")]
    InvalidBlockReason,
    #[error("goal edit requires objective and/or maxGoalRounds")]
    InvalidEdit,
    #[error("{0}")]
    InvalidTransition(String),
    #[error("conversation not found")]
    ConversationNotFound,
    #[error("goal storage failed: {0}")]
    Storage(String),
}

impl GoalError {
    /// The stable machine-readable code (`GOAL_*`).
    pub fn code(&self) -> &'static str {
        match self {
            Self::NotFound => "GOAL_NOT_FOUND",
            Self::AlreadyExists { .. } => "GOAL_ALREADY_EXISTS",
            Self::StaleRevision { .. } => "GOAL_STALE_REVISION",
            Self::InvalidObjective => "GOAL_INVALID_OBJECTIVE",
            Self::InvalidMaxRounds(_) => "GOAL_INVALID_MAX_ROUNDS",
            Self::InvalidBlockReason => "GOAL_INVALID_BLOCK_REASON",
            Self::InvalidEdit => "GOAL_INVALID_EDIT",
            Self::InvalidTransition(_) => "GOAL_INVALID_TRANSITION",
            Self::ConversationNotFound => "GOAL_CONVERSATION_NOT_FOUND",
            Self::Storage(_) => "GOAL_STORAGE_FAILED",
        }
    }
}

/// The durable state of one goal. `revision` increments on every mutation;
/// `rounds_started` is the highest admitted round and survives edits.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Goal {
    pub id: String,
    pub revision: u64,
    pub objective: String,
    pub phase: GoalPhase,
    pub blocked_reason: Option<GoalBlockReason>,
    pub max_goal_rounds: u32,
    pub rounds_started: u32,
    pub created_at: TimestampMs,
    pub updated_at: TimestampMs,
}

/// Validate and normalize an objective (DSH `resolveObjective`).
pub fn resolve_objective(value: &str) -> Result<String, GoalError> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Err(GoalError::InvalidObjective);
    }
    Ok(trimmed.to_owned())
}

/// Hard ceiling on a goal's round cap, for every caller (the default is 25).
pub const MAX_GOAL_ROUNDS_LIMIT: u32 = 100;

/// Validate a caller-visible round cap (DSH `resolveMaxGoalRounds`).
pub fn resolve_max_rounds(value: u32) -> Result<u32, GoalError> {
    if value < 1 {
        return Err(GoalError::InvalidMaxRounds(
            "maxGoalRounds must be a positive integer".to_owned(),
        ));
    }
    if value > MAX_GOAL_ROUNDS_LIMIT {
        return Err(GoalError::InvalidMaxRounds(format!(
            "maxGoalRounds cannot exceed {MAX_GOAL_ROUNDS_LIMIT}"
        )));
    }
    Ok(value)
}

/// Lower-kebab-case, as `^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$` (DSH block-reason code).
fn is_lower_kebab(code: &str) -> bool {
    let mut segments = code.split('-');
    let Some(first) = segments.next() else {
        return false;
    };
    let mut first_chars = first.chars();
    let head_ok = first_chars.next().is_some_and(|c| c.is_ascii_lowercase());
    let word = |s: &str| s.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit());
    head_ok && word(first) && segments.all(|s| !s.is_empty() && word(s))
}

/// Validate and detach a blocker explanation (DSH `resolveBlockReason`).
pub fn resolve_block_reason(code: &str, message: &str) -> Result<GoalBlockReason, GoalError> {
    if !is_lower_kebab(code) || message.trim().is_empty() {
        return Err(GoalError::InvalidBlockReason);
    }
    Ok(GoalBlockReason {
        code: code.to_owned(),
        message: message.trim().to_owned(),
    })
}

impl Goal {
    /// A fresh active revision-one goal with zero rounds.
    pub fn create(id: String, objective: &str, max_goal_rounds: u32, now: TimestampMs) -> Result<Self, GoalError> {
        Ok(Self {
            id,
            revision: 1,
            objective: resolve_objective(objective)?,
            phase: GoalPhase::Active,
            blocked_reason: None,
            max_goal_rounds: resolve_max_rounds(max_goal_rounds)?,
            rounds_started: 0,
            created_at: now,
            updated_at: now,
        })
    }

    pub fn goal_ref(&self) -> GoalRef {
        GoalRef {
            id: self.id.clone(),
            revision: self.revision,
        }
    }

    /// Reject a stale ref: compare-and-set identity (DSH `expectCurrent`).
    pub fn expect_ref(&self, goal_ref: &GoalRef) -> Result<(), GoalError> {
        if goal_ref.id != self.id || goal_ref.revision != self.revision {
            return Err(GoalError::StaleRevision {
                ref_id: goal_ref.id.clone(),
                ref_revision: goal_ref.revision,
                id: self.id.clone(),
                revision: self.revision,
            });
        }
        Ok(())
    }

    /// Next revision with a clamped clock (DSH `nextMutationTime`: wall-clock
    /// movement backwards never makes `updated_at` go backwards).
    fn next(&self, now: TimestampMs) -> Self {
        Self {
            revision: self.revision + 1,
            updated_at: now.max(self.updated_at),
            ..self.clone()
        }
    }

    fn with_phase(&self, phase: GoalPhase, now: TimestampMs) -> Self {
        Self {
            phase,
            blocked_reason: None,
            ..self.next(now)
        }
    }

    fn transition_error(&self, operation: &str, allowed: &[GoalPhase]) -> GoalError {
        let expected = allowed.iter().map(|p| p.as_str()).collect::<Vec<_>>().join(" or ");
        GoalError::InvalidTransition(format!(
            "cannot {operation} goal \"{}\" from phase \"{}\"; expected {expected}",
            self.id,
            self.phase.as_str()
        ))
    }

    /// Edit objective and/or round cap without changing the phase.
    pub fn edit(
        &self,
        objective: Option<&str>,
        max_goal_rounds: Option<u32>,
        now: TimestampMs,
    ) -> Result<Self, GoalError> {
        if objective.is_none() && max_goal_rounds.is_none() {
            return Err(GoalError::InvalidEdit);
        }
        let mut next = self.next(now);
        if let Some(objective) = objective {
            next.objective = resolve_objective(objective)?;
        }
        if let Some(max) = max_goal_rounds {
            let max = resolve_max_rounds(max)?;
            if max < self.rounds_started {
                return Err(GoalError::InvalidMaxRounds(format!(
                    "maxGoalRounds cannot be below the {} rounds already started",
                    self.rounds_started
                )));
            }
            next.max_goal_rounds = max;
        }
        Ok(next)
    }

    /// Pause an active goal.
    pub fn pause(&self, now: TimestampMs) -> Result<Self, GoalError> {
        if self.phase != GoalPhase::Active {
            return Err(self.transition_error("pause", &[GoalPhase::Active]));
        }
        Ok(self.with_phase(GoalPhase::Paused, now))
    }

    /// Resume a stopped goal while its round budget still has capacity. An
    /// `active` goal can be resumed only when it is not already armed (a goal
    /// that is `active` but disarmed).
    pub fn resume(&self, armed: bool, now: TimestampMs) -> Result<Self, GoalError> {
        let resumable = [GoalPhase::Active, GoalPhase::Paused, GoalPhase::Blocked];
        if !resumable.contains(&self.phase) {
            return Err(self.transition_error("resume", &resumable));
        }
        if self.phase == GoalPhase::Active && armed {
            return Err(GoalError::InvalidTransition(format!(
                "goal \"{}\" is already active and armed",
                self.id
            )));
        }
        if self.rounds_started >= self.max_goal_rounds {
            return Err(GoalError::InvalidTransition(format!(
                "goal \"{}\" exhausted {} goal rounds; increase maxGoalRounds before resuming",
                self.id, self.max_goal_rounds
            )));
        }
        Ok(self.with_phase(GoalPhase::Active, now))
    }

    /// Mark a non-complete goal complete.
    pub fn complete(&self, now: TimestampMs) -> Result<Self, GoalError> {
        let allowed = [GoalPhase::Active, GoalPhase::Paused, GoalPhase::Blocked];
        if !allowed.contains(&self.phase) {
            return Err(self.transition_error("complete", &allowed));
        }
        Ok(self.with_phase(GoalPhase::Complete, now))
    }

    /// Mark an active goal blocked, recording why.
    pub fn block(&self, reason: GoalBlockReason, now: TimestampMs) -> Result<Self, GoalError> {
        if self.phase != GoalPhase::Active {
            return Err(self.transition_error("block", &[GoalPhase::Active]));
        }
        let reason = resolve_block_reason(&reason.code, &reason.message)?;
        Ok(Self {
            blocked_reason: Some(reason),
            ..self.with_phase(GoalPhase::Blocked, now)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn goal() -> Goal {
        Goal::create("goal-1".to_owned(), "  ship the thing  ", 25, 100).unwrap()
    }

    fn reason() -> GoalBlockReason {
        GoalBlockReason {
            code: "round-limit".to_owned(),
            message: "ran out".to_owned(),
        }
    }

    #[test]
    fn create_normalizes_and_starts_active_at_revision_one() {
        let g = goal();
        assert_eq!(g.objective, "ship the thing");
        assert_eq!((g.revision, g.phase, g.rounds_started), (1, GoalPhase::Active, 0));
        assert_eq!(
            Goal::create("g".into(), "   ", 25, 1).unwrap_err().code(),
            "GOAL_INVALID_OBJECTIVE"
        );
        assert_eq!(
            Goal::create("g".into(), "x", 0, 1).unwrap_err().code(),
            "GOAL_INVALID_MAX_ROUNDS"
        );
    }

    #[test]
    fn edit_requires_a_field_and_keeps_phase_and_counters() {
        let mut g = goal();
        g.rounds_started = 3;
        assert_eq!(g.edit(None, None, 200).unwrap_err().code(), "GOAL_INVALID_EDIT");
        let edited = g.edit(Some(" new "), Some(10), 200).unwrap();
        assert_eq!(
            (edited.objective.as_str(), edited.max_goal_rounds, edited.revision),
            ("new", 10, 2)
        );
        assert_eq!(
            (edited.phase, edited.rounds_started, edited.created_at),
            (GoalPhase::Active, 3, 100)
        );
        assert_eq!(
            g.edit(Some("  "), None, 200).unwrap_err().code(),
            "GOAL_INVALID_OBJECTIVE"
        );
        assert_eq!(
            g.edit(None, Some(2), 200).unwrap_err().code(),
            "GOAL_INVALID_MAX_ROUNDS",
            "a cap below the started rounds is refused"
        );
    }

    #[test]
    fn round_cap_has_a_hard_ceiling() {
        assert!(resolve_max_rounds(MAX_GOAL_ROUNDS_LIMIT).is_ok());
        assert!(resolve_max_rounds(MAX_GOAL_ROUNDS_LIMIT + 1).is_err());
        assert!(resolve_max_rounds(u32::MAX).is_err());
        assert!(Goal::create("g".into(), "x", u32::MAX, 1).is_err());
        assert!(goal().edit(None, Some(u32::MAX), 2).is_err());
    }

    #[test]
    fn pause_resume_block_complete_follow_the_phase_graph() {
        let g = goal();
        let paused = g.pause(110).unwrap();
        assert_eq!((paused.phase, paused.revision), (GoalPhase::Paused, 2));
        assert_eq!(paused.pause(120).unwrap_err().code(), "GOAL_INVALID_TRANSITION");
        let resumed = paused.resume(false, 130).unwrap();
        assert_eq!(resumed.phase, GoalPhase::Active);
        let blocked = resumed.block(reason(), 140).unwrap();
        assert_eq!(blocked.phase, GoalPhase::Blocked);
        assert_eq!(blocked.blocked_reason, Some(reason()));
        assert_eq!(
            blocked.block(reason(), 150).unwrap_err().code(),
            "GOAL_INVALID_TRANSITION"
        );
        let resumed = blocked.resume(false, 160).unwrap();
        assert_eq!(resumed.blocked_reason, None, "resuming clears the blocker");
        let done = resumed.complete(170).unwrap();
        assert_eq!(done.phase, GoalPhase::Complete);
        assert_eq!(done.complete(180).unwrap_err().code(), "GOAL_INVALID_TRANSITION");
        assert_eq!(done.resume(false, 190).unwrap_err().code(), "GOAL_INVALID_TRANSITION");
        assert_eq!(done.pause(190).unwrap_err().code(), "GOAL_INVALID_TRANSITION");
    }

    #[test]
    fn complete_is_allowed_from_every_stopped_phase() {
        let g = goal();
        assert!(g.complete(1).is_ok());
        assert!(g.pause(1).unwrap().complete(2).is_ok());
        assert!(g.block(reason(), 1).unwrap().complete(2).is_ok());
    }

    #[test]
    fn resuming_an_active_armed_goal_is_refused_but_a_disarmed_one_is_allowed() {
        let g = goal();
        assert_eq!(g.resume(true, 1).unwrap_err().code(), "GOAL_INVALID_TRANSITION");
        assert_eq!(g.resume(false, 1).unwrap().revision, 2);
    }

    #[test]
    fn resume_enforces_the_round_cap() {
        let mut g = goal();
        g.rounds_started = 25;
        let blocked = g.block(reason(), 5).unwrap();
        let error = blocked.resume(false, 6).unwrap_err();
        assert_eq!(error.code(), "GOAL_INVALID_TRANSITION");
        assert!(error.to_string().contains("exhausted 25 goal rounds"), "{error}");
        let raised = blocked.edit(None, Some(30), 7).unwrap();
        assert!(raised.resume(false, 8).is_ok(), "raising the cap makes it resumable");
    }

    #[test]
    fn block_reason_must_be_lower_kebab_with_a_message() {
        let g = goal();
        for (code, message) in [("Bad Code", "m"), ("", "m"), ("a--b", "m"), ("-a", "m"), ("ok", "  ")] {
            let bad = GoalBlockReason {
                code: code.to_owned(),
                message: message.to_owned(),
            };
            assert_eq!(
                g.block(bad, 1).unwrap_err().code(),
                "GOAL_INVALID_BLOCK_REASON",
                "{code:?}/{message:?}"
            );
        }
        let ok = GoalBlockReason {
            code: "model-reported2".to_owned(),
            message: "  stuck  ".to_owned(),
        };
        assert_eq!(g.block(ok, 1).unwrap().blocked_reason.unwrap().message, "stuck");
    }

    #[test]
    fn expect_ref_is_compare_and_set() {
        let g = goal();
        assert!(g.expect_ref(&g.goal_ref()).is_ok());
        let stale = GoalRef {
            id: "goal-1".into(),
            revision: 9,
        };
        assert_eq!(g.expect_ref(&stale).unwrap_err().code(), "GOAL_STALE_REVISION");
        let other = GoalRef {
            id: "other".into(),
            revision: 1,
        };
        assert_eq!(g.expect_ref(&other).unwrap_err().code(), "GOAL_STALE_REVISION");
    }

    #[test]
    fn updated_at_never_goes_backwards() {
        let g = goal();
        let paused = g.pause(50).unwrap();
        assert_eq!(paused.updated_at, 100, "a clock behind created_at is clamped");
        assert_eq!(paused.created_at, 100);
    }
}
