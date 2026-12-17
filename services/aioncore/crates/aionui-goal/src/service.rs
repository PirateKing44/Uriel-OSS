//! Goal service: persistence, compare-and-set mutations and in-memory arming.
//!
//! Ported from DeepSeek Harness `packages/goal/goal/src/index.ts` (`GoalService`)
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! DSH stores goal changes as session events; here one row per conversation
//! holds the current goal. Activation (may this process continue the goal
//! automatically) stays process-local, as in DSH, and never reaches the
//! database: after a host restart nothing is armed.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

use aionui_api_types::{
    DEFAULT_MAX_GOAL_ROUNDS, GOAL_CHANGED_EVENT, GoalActivation, GoalBlockReason, GoalChangedPayload, GoalPhase,
    GoalRef, GoalView, WebSocketMessage,
};
use aionui_common::now_ms;
use aionui_db::models::{ConversationRow, GoalRow};
use aionui_db::{DbError, IConversationRepository, IGoalRepository};
use aionui_realtime::EventBroadcaster;
use async_trait::async_trait;
use tracing::{debug, info, warn};
use uuid::Uuid;

use crate::authority::TurnOrigin;
use crate::domain::{Goal, GoalError, resolve_max_rounds};

/// Starts an automatic round when a goal becomes drivable (created, resumed).
/// Implemented by the round driver; the service only asks.
#[async_trait]
pub trait RoundKicker: Send + Sync {
    async fn kick(&self, user_id: &str, conversation_id: &str);
}

/// The automatic round the driver sent into a conversation's open turn.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RoundInFlight {
    pub goal_id: String,
    pub revision: u64,
    pub round: u32,
}

#[derive(Default)]
struct Runtime {
    /// Conversation id -> id of the goal this process may continue.
    armed: HashMap<String, String>,
    /// Conversation id -> the round whose turn is currently open.
    rounds: HashMap<String, RoundInFlight>,
}

pub struct GoalService {
    repo: Arc<dyn IGoalRepository>,
    conversations: Arc<dyn IConversationRepository>,
    broadcaster: Arc<dyn EventBroadcaster>,
    default_max_rounds: u32,
    runtime: Mutex<Runtime>,
    kicker: OnceLock<Arc<dyn RoundKicker>>,
}

fn storage(error: DbError) -> GoalError {
    GoalError::Storage(error.to_string())
}

fn to_goal(row: &GoalRow) -> Result<Goal, GoalError> {
    let phase = GoalPhase::parse(&row.phase)
        .ok_or_else(|| GoalError::Storage(format!("unknown goal phase \"{}\"", row.phase)))?;
    let blocked_reason = match (&row.blocked_code, &row.blocked_message) {
        (Some(code), Some(message)) => Some(GoalBlockReason {
            code: code.clone(),
            message: message.clone(),
        }),
        _ => None,
    };
    Ok(Goal {
        id: row.goal_id.clone(),
        revision: u64::try_from(row.revision).unwrap_or(1),
        objective: row.objective.clone(),
        phase,
        blocked_reason,
        max_goal_rounds: u32::try_from(row.max_goal_rounds).unwrap_or(1),
        rounds_started: u32::try_from(row.rounds_started).unwrap_or(0),
        created_at: row.created_at,
        updated_at: row.updated_at,
    })
}

fn to_row(user_id: &str, conversation_id: &str, goal: &Goal) -> GoalRow {
    GoalRow {
        conversation_id: conversation_id.to_owned(),
        user_id: user_id.to_owned(),
        goal_id: goal.id.clone(),
        revision: i64::try_from(goal.revision).unwrap_or(i64::MAX),
        objective: goal.objective.clone(),
        phase: goal.phase.as_str().to_owned(),
        blocked_code: goal.blocked_reason.as_ref().map(|r| r.code.clone()),
        blocked_message: goal.blocked_reason.as_ref().map(|r| r.message.clone()),
        max_goal_rounds: i64::from(goal.max_goal_rounds),
        rounds_started: i64::from(goal.rounds_started),
        created_at: goal.created_at,
        updated_at: goal.updated_at,
    }
}

impl GoalService {
    /// `default_max_rounds` applies when a create request omits its own cap.
    pub fn new(
        repo: Arc<dyn IGoalRepository>,
        conversations: Arc<dyn IConversationRepository>,
        broadcaster: Arc<dyn EventBroadcaster>,
        default_max_rounds: u32,
    ) -> Self {
        Self {
            repo,
            conversations,
            broadcaster,
            default_max_rounds: resolve_max_rounds(default_max_rounds).unwrap_or(DEFAULT_MAX_GOAL_ROUNDS),
            runtime: Mutex::new(Runtime::default()),
            kicker: OnceLock::new(),
        }
    }

    /// Wire the round driver (once, at startup).
    pub fn set_kicker(&self, kicker: Arc<dyn RoundKicker>) {
        let _ = self.kicker.set(kicker);
    }

    fn runtime(&self) -> std::sync::MutexGuard<'_, Runtime> {
        self.runtime.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Host start: arming is in memory only, so an `active` goal left in the
    /// database by the previous process cannot continue. Pause them all; the
    /// user resumes explicitly.
    pub async fn recover_after_restart(&self) -> Result<u64, GoalError> {
        let paused = self.repo.pause_all_active(now_ms()).await.map_err(storage)?;
        if paused > 0 {
            info!(paused, "paused goals left active by the previous host process");
        }
        Ok(paused)
    }

    fn activation(&self, conversation_id: &str, goal: &Goal) -> GoalActivation {
        let runtime = self.runtime();
        if goal.phase == GoalPhase::Active && runtime.armed.get(conversation_id).is_some_and(|id| *id == goal.id) {
            GoalActivation::Armed
        } else {
            GoalActivation::Disarmed
        }
    }

    pub(crate) fn is_armed(&self, conversation_id: &str, goal: &Goal) -> bool {
        self.activation(conversation_id, goal) == GoalActivation::Armed
    }

    fn view(&self, conversation_id: &str, goal: &Goal) -> GoalView {
        GoalView {
            id: goal.id.clone(),
            revision: goal.revision,
            objective: goal.objective.clone(),
            phase: goal.phase,
            blocked_reason: goal.blocked_reason.clone(),
            max_goal_rounds: goal.max_goal_rounds,
            rounds_started: goal.rounds_started,
            created_at: goal.created_at,
            updated_at: goal.updated_at,
            activation: self.activation(conversation_id, goal),
        }
    }

    fn set_armed(&self, conversation_id: &str, goal_id: &str, armed: bool) {
        let mut runtime = self.runtime();
        if armed {
            runtime.armed.insert(conversation_id.to_owned(), goal_id.to_owned());
        } else {
            runtime.armed.remove(conversation_id);
        }
    }

    fn broadcast(&self, user_id: &str, conversation_id: &str, goal: Option<GoalView>) {
        let payload = GoalChangedPayload {
            user_id: user_id.to_owned(),
            conversation_id: conversation_id.to_owned(),
            goal,
        };
        match serde_json::to_value(&payload) {
            Ok(value) => self
                .broadcaster
                .broadcast(WebSocketMessage::new(GOAL_CHANGED_EVENT, value)),
            Err(error) => warn!(%error, "failed to serialise goal.changed payload"),
        }
    }

    /// Publish the current state of a conversation's goal (after any change
    /// that did not go through a mutation, e.g. a round admission).
    pub(crate) async fn publish(&self, user_id: &str, conversation_id: &str) {
        match self.load(user_id, conversation_id).await {
            Ok(goal) => {
                let view = goal.as_ref().map(|g| self.view(conversation_id, g));
                self.broadcast(user_id, conversation_id, view);
            }
            Err(error) => warn!(conversation_id, %error, "could not publish goal state"),
        }
    }

    async fn load(&self, user_id: &str, conversation_id: &str) -> Result<Option<Goal>, GoalError> {
        match self.repo.get(user_id, conversation_id).await.map_err(storage)? {
            Some(row) => Ok(Some(to_goal(&row)?)),
            None => Ok(None),
        }
    }

    /// The conversation's current goal, or `None`.
    pub async fn get(&self, user_id: &str, conversation_id: &str) -> Result<Option<GoalView>, GoalError> {
        Ok(self
            .load(user_id, conversation_id)
            .await?
            .map(|goal| self.view(conversation_id, &goal)))
    }

    /// The domain goal (no activation), for the driver and the tool surface.
    pub(crate) async fn get_goal(&self, user_id: &str, conversation_id: &str) -> Result<Option<Goal>, GoalError> {
        self.load(user_id, conversation_id).await
    }

    async fn conversation(&self, user_id: &str, conversation_id: &str) -> Result<ConversationRow, GoalError> {
        self.conversations
            .get(user_id, conversation_id)
            .await
            .map_err(storage)?
            .ok_or(GoalError::ConversationNotFound)
    }

    /// Create and arm a goal. A complete goal may be replaced; any other
    /// current goal must be cleared or resumed instead.
    pub async fn create(
        &self,
        user_id: &str,
        conversation_id: &str,
        objective: &str,
        max_goal_rounds: Option<u32>,
    ) -> Result<GoalView, GoalError> {
        self.conversation(user_id, conversation_id).await?;
        let goal = Goal::create(
            format!("goal-{}", Uuid::new_v4()),
            objective,
            max_goal_rounds.unwrap_or(self.default_max_rounds),
            now_ms(),
        )?;
        let written = self
            .repo
            .create(&to_row(user_id, conversation_id, &goal))
            .await
            .map_err(storage)?;
        if !written {
            return Err(match self.load(user_id, conversation_id).await? {
                Some(existing) => GoalError::AlreadyExists {
                    id: existing.id,
                    phase: existing.phase.as_str(),
                },
                None => GoalError::NotFound,
            });
        }
        self.set_armed(conversation_id, &goal.id, true);
        let view = self.view(conversation_id, &goal);
        info!(conversation_id, goal_id = %goal.id, max_goal_rounds = goal.max_goal_rounds, "goal created");
        self.broadcast(user_id, conversation_id, Some(view.clone()));
        self.kick(user_id, conversation_id);
        Ok(view)
    }

    /// Read, validate the ref, apply `change`, write with compare-and-set.
    async fn mutate<F>(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal_ref: &GoalRef,
        change: F,
    ) -> Result<Goal, GoalError>
    where
        F: FnOnce(&Goal, bool) -> Result<Goal, GoalError>,
    {
        let current = self.load(user_id, conversation_id).await?.ok_or(GoalError::NotFound)?;
        current.expect_ref(goal_ref)?;
        let armed = self.is_armed(conversation_id, &current);
        let next = change(&current, armed)?;
        let written = self
            .repo
            .update_if_revision(
                user_id,
                &current.id,
                i64::try_from(current.revision).unwrap_or(i64::MAX),
                &to_row(user_id, conversation_id, &next),
            )
            .await
            .map_err(storage)?;
        if !written {
            // Another writer got in between our read and write.
            return Err(match self.load(user_id, conversation_id).await? {
                Some(latest) => GoalError::StaleRevision {
                    ref_id: goal_ref.id.clone(),
                    ref_revision: goal_ref.revision,
                    id: latest.id,
                    revision: latest.revision,
                },
                None => GoalError::NotFound,
            });
        }
        Ok(next)
    }

    fn finish(&self, user_id: &str, conversation_id: &str, goal: &Goal, armed: bool) -> GoalView {
        self.set_armed(conversation_id, &goal.id, armed);
        let view = self.view(conversation_id, goal);
        self.broadcast(user_id, conversation_id, Some(view.clone()));
        view
    }

    /// Edit objective and/or cap without changing phase or arming.
    pub async fn edit(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal_ref: &GoalRef,
        objective: Option<&str>,
        max_goal_rounds: Option<u32>,
    ) -> Result<GoalView, GoalError> {
        let next = self
            .mutate(user_id, conversation_id, goal_ref, |g, _| {
                g.edit(objective, max_goal_rounds, now_ms())
            })
            .await?;
        let armed = self.armed_goal_id(conversation_id).is_some_and(|id| id == next.id);
        Ok(self.finish(user_id, conversation_id, &next, armed))
    }

    fn armed_goal_id(&self, conversation_id: &str) -> Option<String> {
        self.runtime().armed.get(conversation_id).cloned()
    }

    /// Pause an active goal and disarm it.
    pub async fn pause(&self, user_id: &str, conversation_id: &str, goal_ref: &GoalRef) -> Result<GoalView, GoalError> {
        let next = self
            .mutate(user_id, conversation_id, goal_ref, |g, _| g.pause(now_ms()))
            .await?;
        Ok(self.finish(user_id, conversation_id, &next, false))
    }

    /// Resume and arm a stopped goal, then start the next round if the chat is idle.
    pub async fn resume(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal_ref: &GoalRef,
    ) -> Result<GoalView, GoalError> {
        let next = self
            .mutate(user_id, conversation_id, goal_ref, |g, armed| g.resume(armed, now_ms()))
            .await?;
        let view = self.finish(user_id, conversation_id, &next, true);
        self.kick(user_id, conversation_id);
        Ok(view)
    }

    /// Mark the goal complete and disarm it.
    pub async fn complete(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal_ref: &GoalRef,
    ) -> Result<GoalView, GoalError> {
        let next = self
            .mutate(user_id, conversation_id, goal_ref, |g, _| g.complete(now_ms()))
            .await?;
        Ok(self.finish(user_id, conversation_id, &next, false))
    }

    /// Mark an active goal blocked and disarm it.
    pub async fn block(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal_ref: &GoalRef,
        reason: GoalBlockReason,
    ) -> Result<GoalView, GoalError> {
        let next = self
            .mutate(user_id, conversation_id, goal_ref, |g, _| g.block(reason, now_ms()))
            .await?;
        Ok(self.finish(user_id, conversation_id, &next, false))
    }

    /// Delete the goal. The `ref` must be current.
    pub async fn clear(&self, user_id: &str, conversation_id: &str, goal_ref: &GoalRef) -> Result<(), GoalError> {
        let current = self.load(user_id, conversation_id).await?.ok_or(GoalError::NotFound)?;
        current.expect_ref(goal_ref)?;
        let deleted = self
            .repo
            .delete_if_revision(
                user_id,
                &current.id,
                i64::try_from(current.revision).unwrap_or(i64::MAX),
            )
            .await
            .map_err(storage)?;
        if !deleted {
            return Err(GoalError::StaleRevision {
                ref_id: goal_ref.id.clone(),
                ref_revision: goal_ref.revision,
                id: current.id,
                revision: current.revision,
            });
        }
        {
            let mut runtime = self.runtime();
            runtime.armed.remove(conversation_id);
            runtime.rounds.remove(conversation_id);
        }
        info!(conversation_id, goal_id = %current.id, "goal cleared");
        self.broadcast(user_id, conversation_id, None);
        Ok(())
    }

    /// Remove automatic authority without changing the durable phase.
    pub(crate) fn disarm(&self, conversation_id: &str) {
        self.set_armed(conversation_id, "", false);
    }

    /// Record one admitted round (compare-and-set on revision and count).
    /// Returns the updated goal, or `None` when the goal changed under us.
    pub(crate) async fn admit_round(
        &self,
        user_id: &str,
        conversation_id: &str,
        goal: &Goal,
    ) -> Result<Option<Goal>, GoalError> {
        let admitted = self
            .repo
            .admit_round(
                user_id,
                &goal.id,
                i64::try_from(goal.revision).unwrap_or(i64::MAX),
                i64::from(goal.rounds_started),
                now_ms(),
            )
            .await
            .map_err(storage)?;
        if !admitted {
            return Ok(None);
        }
        self.publish(user_id, conversation_id).await;
        self.load(user_id, conversation_id).await
    }

    /// Test hook: admit a round for a goal value read earlier.
    #[doc(hidden)]
    pub async fn admit_round_for_test(&self, user_id: &str, conversation_id: &str, goal: &Goal) -> Option<Goal> {
        self.admit_round(user_id, conversation_id, goal).await.ok().flatten()
    }

    pub(crate) fn set_round(&self, conversation_id: &str, round: RoundInFlight) {
        self.runtime().rounds.insert(conversation_id.to_owned(), round);
    }

    pub(crate) fn take_round(&self, conversation_id: &str) -> Option<RoundInFlight> {
        self.runtime().rounds.remove(conversation_id)
    }

    /// What started the conversation's open turn, for the model-facing tools.
    pub fn turn_origin(&self, conversation_id: &str, turn_active: bool) -> TurnOrigin {
        if !turn_active {
            return TurnOrigin::None;
        }
        match self.runtime().rounds.get(conversation_id) {
            Some(round) => TurnOrigin::GoalRound {
                goal_id: round.goal_id.clone(),
                revision: round.revision,
                round: round.round,
            },
            None => TurnOrigin::Human,
        }
    }

    fn kick(&self, user_id: &str, conversation_id: &str) {
        let Some(kicker) = self.kicker.get().cloned() else {
            debug!(conversation_id, "no round driver wired; goal will not start by itself");
            return;
        };
        let (user_id, conversation_id) = (user_id.to_owned(), conversation_id.to_owned());
        tokio::spawn(async move { kicker.kick(&user_id, &conversation_id).await });
    }
}
