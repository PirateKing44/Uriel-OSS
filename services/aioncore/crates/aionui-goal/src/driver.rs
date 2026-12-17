//! Round driver: when a turn ends and the goal is active and armed, send the
//! next continuation prompt.
//!
//! Ported from DeepSeek Harness `packages/goal/goal-round-driver/src/index.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! DSH hooks the agent's inbox and pre-step events to fence a reserved round
//! against races. Uriel drives real Claude Code and Codex processes through the
//! conversation service, so the fences collapse to what that boundary offers:
//!
//! * a round is only sent when no turn is open (the turn-finished hook fires
//!   after the claim is released);
//! * the round counts once the send is accepted, with a compare-and-set on the
//!   goal revision and round count, so a concurrent pause, edit or clear wins;
//! * a user stop pauses the goal (DSH: cancelled round -> pause);
//! * a failed turn pauses the goal (DSH: `agent/error` -> disarm);
//! * running out of rounds blocks the goal with an explanation.

use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use aionui_api_types::{GoalBlockReason, GoalPhase};
use aionui_common::{OnConversationTurnCancelled, OnConversationTurnFinished, TurnCancelCause, TurnFinishOutcome};
use async_trait::async_trait;
use tracing::{debug, info, warn};

use crate::domain::Goal;
use crate::prompt::render_goal_round_prompt;
use crate::service::{GoalService, RoundInFlight, RoundKicker};

/// Why a round could not be sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RoundSendError {
    /// Transient: the conversation cannot take the message right now.
    Busy(String),
    /// The send was refused for good.
    Failed(String),
}

/// The conversation boundary the driver depends on.
#[async_trait]
pub trait RoundSender: Send + Sync {
    /// Whether a turn is open in the conversation.
    fn turn_active(&self, conversation_id: &str) -> bool;
    /// Send a (hidden) continuation prompt as a new turn.
    async fn send_round(&self, user_id: &str, conversation_id: &str, prompt: String) -> Result<(), RoundSendError>;
}

pub struct GoalDriver {
    service: Arc<GoalService>,
    sender: Arc<dyn RoundSender>,
    driving: Mutex<HashSet<String>>,
    /// Pause before driving after a turn ends. A user stop reaches the cancel
    /// hook just after the turn ends; this window lets the pause land first.
    settle: Duration,
}

/// Releases a conversation's "being driven" slot on every exit path.
struct DrivingSlot<'a> {
    driver: &'a GoalDriver,
    conversation_id: &'a str,
}

impl Drop for DrivingSlot<'_> {
    fn drop(&mut self) {
        if let Ok(mut set) = self.driver.driving.lock() {
            set.remove(self.conversation_id);
        }
    }
}

impl GoalDriver {
    pub fn new(service: Arc<GoalService>, sender: Arc<dyn RoundSender>, settle: Duration) -> Self {
        Self {
            service,
            sender,
            driving: Mutex::new(HashSet::new()),
            settle,
        }
    }

    fn claim<'a>(&'a self, conversation_id: &'a str) -> Option<DrivingSlot<'a>> {
        let mut set = self.driving.lock().ok()?;
        set.insert(conversation_id.to_owned()).then_some(DrivingSlot {
            driver: self,
            conversation_id,
        })
    }

    async fn block(&self, user_id: &str, conversation_id: &str, goal: &Goal, code: &str, message: String) {
        let reason = GoalBlockReason {
            code: code.to_owned(),
            message,
        };
        if let Err(error) = self
            .service
            .block(user_id, conversation_id, &goal.goal_ref(), reason)
            .await
        {
            warn!(conversation_id, %error, "could not block goal");
            self.service.disarm(conversation_id);
        }
    }

    /// Send the next round if the goal is active, armed, under its cap and the
    /// conversation is idle. Safe to call at any time and from several places.
    pub async fn drive(&self, user_id: &str, conversation_id: &str) {
        let Some(_slot) = self.claim(conversation_id) else {
            return;
        };
        if self.sender.turn_active(conversation_id) {
            return;
        }
        let goal = match self.service.get_goal(user_id, conversation_id).await {
            Ok(Some(goal)) => goal,
            Ok(None) => return,
            Err(error) => {
                warn!(conversation_id, %error, "goal read failed; not driving");
                self.service.disarm(conversation_id);
                return;
            }
        };
        if goal.phase != GoalPhase::Active || !self.service.is_armed(conversation_id, &goal) {
            return;
        }
        if goal.rounds_started >= goal.max_goal_rounds {
            info!(conversation_id, goal_id = %goal.id, "goal reached its round cap");
            self.block(
                user_id,
                conversation_id,
                &goal,
                "round-limit",
                format!("Goal reached its configured limit of {} rounds.", goal.max_goal_rounds),
            )
            .await;
            return;
        }

        let round = goal.rounds_started + 1;
        let prompt = render_goal_round_prompt(&goal.objective, round, goal.max_goal_rounds);
        // Recorded before the send: the model may call the goal tool the moment
        // the turn starts.
        self.service.set_round(
            conversation_id,
            RoundInFlight {
                goal_id: goal.id.clone(),
                revision: goal.revision,
                round,
            },
        );
        match self.sender.send_round(user_id, conversation_id, prompt).await {
            Ok(()) => match self.service.admit_round(user_id, conversation_id, &goal).await {
                Ok(Some(_)) => info!(conversation_id, goal_id = %goal.id, round, "goal round sent"),
                Ok(None) => debug!(
                    conversation_id,
                    goal_id = %goal.id,
                    round,
                    "goal changed while its round was being sent; round not counted"
                ),
                Err(error) => warn!(conversation_id, %error, "could not record goal round"),
            },
            Err(RoundSendError::Busy(reason)) => {
                self.service.take_round(conversation_id);
                debug!(
                    conversation_id,
                    reason, "conversation busy; goal round retried at next turn end"
                );
            }
            Err(RoundSendError::Failed(reason)) => {
                self.service.take_round(conversation_id);
                warn!(conversation_id, reason, "goal round could not be sent");
                self.block(
                    user_id,
                    conversation_id,
                    &goal,
                    "queue-failed",
                    format!("Could not queue goal round {round}: {reason}"),
                )
                .await;
            }
        }
    }

    async fn pause_if_active(&self, user_id: &str, conversation_id: &str, why: &str) {
        let goal = match self.service.get_goal(user_id, conversation_id).await {
            Ok(Some(goal)) if goal.phase == GoalPhase::Active => goal,
            _ => return,
        };
        match self.service.pause(user_id, conversation_id, &goal.goal_ref()).await {
            Ok(_) => info!(conversation_id, goal_id = %goal.id, why, "goal paused"),
            Err(error) => {
                warn!(conversation_id, %error, "could not pause goal; disarming");
                self.service.disarm(conversation_id);
            }
        }
    }
}

#[async_trait]
impl RoundKicker for GoalDriver {
    async fn kick(&self, user_id: &str, conversation_id: &str) {
        self.drive(user_id, conversation_id).await;
    }
}

#[async_trait]
impl OnConversationTurnFinished for GoalDriver {
    async fn on_turn_finished(&self, user_id: &str, conversation_id: &str, _turn_id: &str, outcome: TurnFinishOutcome) {
        self.service.take_round(conversation_id);
        match self.service.get_goal(user_id, conversation_id).await {
            Ok(Some(goal)) if goal.phase == GoalPhase::Active && self.service.is_armed(conversation_id, &goal) => {}
            _ => return,
        }
        if outcome == TurnFinishOutcome::Failed {
            self.pause_if_active(user_id, conversation_id, "turn failed").await;
            return;
        }
        if !self.settle.is_zero() {
            tokio::time::sleep(self.settle).await;
        }
        self.drive(user_id, conversation_id).await;
    }
}

#[async_trait]
impl OnConversationTurnCancelled for GoalDriver {
    async fn on_turn_cancelled(&self, user_id: &str, conversation_id: &str, _turn_id: &str, cause: TurnCancelCause) {
        // A runtime restart recycles the agent process and leaves the chat
        // idle; the goal carries on. Only a user stop pauses it.
        if cause == TurnCancelCause::UserRequested {
            self.pause_if_active(user_id, conversation_id, "turn stopped by the user")
                .await;
        }
    }
}
