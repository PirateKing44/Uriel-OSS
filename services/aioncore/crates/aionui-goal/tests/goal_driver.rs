//! Round driver behaviour (ports the cases of `goal-round-driver.spec.ts` that
//! apply to a driver that sits behind the conversation service).
mod support;

use aionui_api_types::{GoalActivation, GoalPhase, GoalRef};
use aionui_common::{OnConversationTurnCancelled, OnConversationTurnFinished, TurnCancelCause, TurnFinishOutcome};
use aionui_goal::{RoundKicker, RoundSendError};
use support::{Fixture, USER, fixture};

async fn finish(f: &Fixture, conv: &str, outcome: TurnFinishOutcome) {
    f.driver.on_turn_finished(USER, conv, "turn", outcome).await;
}

fn gref(id: &str, revision: u64) -> GoalRef {
    GoalRef {
        id: id.to_owned(),
        revision,
    }
}

async fn view(f: &Fixture, conv: &str) -> aionui_api_types::GoalView {
    f.service.get(USER, conv).await.unwrap().unwrap()
}

#[tokio::test]
async fn admits_numbered_rounds_until_the_cap_then_blocks_with_an_explanation() {
    let f = fixture(3).await;
    f.service.create(USER, "conv_a", "ship it", None).await.unwrap();
    f.driver.kick(USER, "conv_a").await;
    for _ in 0..3 {
        finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    }
    let sent = f.sender.sent();
    assert_eq!(sent.len(), 3, "exactly the cap many rounds: {sent:?}");
    for (index, prompt) in sent.iter().enumerate() {
        assert!(prompt.contains(&format!("Round: {}/3", index + 1)), "{prompt}");
        assert!(prompt.contains("Objective: \"ship it\""));
    }
    let goal = view(&f, "conv_a").await;
    assert_eq!((goal.phase, goal.rounds_started), (GoalPhase::Blocked, 3));
    let reason = goal.blocked_reason.unwrap();
    assert_eq!(reason.code, "round-limit");
    assert_eq!(reason.message, "Goal reached its configured limit of 3 rounds.");
    assert_eq!(goal.activation, GoalActivation::Disarmed);
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert_eq!(f.sender.sent().len(), 3, "a blocked goal gets no more rounds");
}

#[tokio::test]
async fn creating_a_goal_in_an_idle_chat_sends_round_one_without_waiting() {
    let f = fixture(25).await;
    f.service.set_kicker(f.driver.clone());
    f.service.create(USER, "conv_a", "ship it", None).await.unwrap();
    for _ in 0..50 {
        if !f.sender.sent().is_empty() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert_eq!(f.sender.sent().len(), 1);
    assert!(f.sender.sent()[0].contains("Round: 1/25"));
}

#[tokio::test]
async fn nothing_is_sent_while_a_turn_is_open() {
    let f = fixture(25).await;
    f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.sender.set_active(true);
    f.driver.kick(USER, "conv_a").await;
    assert!(f.sender.sent().is_empty());
    f.sender.set_active(false);
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert_eq!(
        f.sender.sent().len(),
        1,
        "the turn end drives the round that was waiting"
    );
}

#[tokio::test]
async fn a_goal_that_is_not_armed_never_continues_until_resumed() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    // Simulated host restart: a new service over the same rows, nothing armed.
    let restarted = std::sync::Arc::new(aionui_goal::GoalService::new(
        std::sync::Arc::new(aionui_db::SqliteGoalRepository::new(f.db.pool().clone())),
        std::sync::Arc::new(aionui_db::SqliteConversationRepository::new(f.db.pool().clone())),
        f.recorder.clone(),
        25,
    ));
    let driver = std::sync::Arc::new(aionui_goal::GoalDriver::new(
        restarted.clone(),
        f.sender.clone(),
        std::time::Duration::ZERO,
    ));
    restarted.set_kicker(driver.clone());
    restarted.recover_after_restart().await.unwrap();
    driver
        .on_turn_finished(USER, "conv_a", "t", TurnFinishOutcome::Completed)
        .await;
    assert!(
        f.sender.sent().is_empty(),
        "a restarted host must not continue a goal by itself"
    );
    restarted.resume(USER, "conv_a", &gref(&goal.id, 2)).await.unwrap();
    for _ in 0..50 {
        if !f.sender.sent().is_empty() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert_eq!(f.sender.sent().len(), 1, "an explicit resume restarts the rounds");
}

#[tokio::test]
async fn paused_blocked_and_complete_goals_are_not_driven() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.service.pause(USER, "conv_a", &gref(&goal.id, 1)).await.unwrap();
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    f.driver.kick(USER, "conv_a").await;
    assert!(f.sender.sent().is_empty());
    f.service.complete(USER, "conv_a", &gref(&goal.id, 2)).await.unwrap();
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert!(f.sender.sent().is_empty());
    assert!(f.sender.sent().is_empty());
}

#[tokio::test]
async fn a_user_stop_pauses_the_goal_but_a_runtime_restart_does_not() {
    let f = fixture(25).await;
    f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.driver
        .on_turn_cancelled(USER, "conv_a", "t", TurnCancelCause::RuntimeRestart)
        .await;
    assert_eq!(view(&f, "conv_a").await.phase, GoalPhase::Active);
    f.driver
        .on_turn_cancelled(USER, "conv_a", "t", TurnCancelCause::UserRequested)
        .await;
    let goal = view(&f, "conv_a").await;
    assert_eq!(
        (goal.phase, goal.activation),
        (GoalPhase::Paused, GoalActivation::Disarmed)
    );
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert!(
        f.sender.sent().is_empty(),
        "the turn that ended after the stop starts no new round"
    );
}

#[tokio::test]
async fn a_failed_turn_pauses_the_goal_instead_of_looping() {
    let f = fixture(25).await;
    f.service.create(USER, "conv_a", "x", None).await.unwrap();
    finish(&f, "conv_a", TurnFinishOutcome::Failed).await;
    assert_eq!(view(&f, "conv_a").await.phase, GoalPhase::Paused);
    assert!(f.sender.sent().is_empty());
}

#[tokio::test]
async fn a_busy_conversation_does_not_burn_a_round_and_a_refusal_blocks_the_goal() {
    let f = fixture(25).await;
    f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.sender.fail_next(RoundSendError::Busy("pending confirmation".into()));
    f.driver.kick(USER, "conv_a").await;
    let goal = view(&f, "conv_a").await;
    assert_eq!((goal.rounds_started, goal.phase), (0, GoalPhase::Active));
    f.driver.kick(USER, "conv_a").await;
    assert_eq!(
        view(&f, "conv_a").await.rounds_started,
        1,
        "the retry counts exactly once"
    );

    f.sender.fail_next(RoundSendError::Failed("archived".into()));
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    let goal = view(&f, "conv_a").await;
    assert_eq!(goal.phase, GoalPhase::Blocked);
    let reason = goal.blocked_reason.unwrap();
    assert_eq!(reason.code, "queue-failed");
    assert!(
        reason.message.contains("archived") && reason.message.contains("round 2"),
        "{reason:?}"
    );
    assert_eq!(goal.rounds_started, 1);
}

#[tokio::test]
async fn an_edit_between_reading_and_admitting_does_not_count_the_round() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    let stale = aionui_goal::Goal {
        id: goal.id.clone(),
        revision: 1,
        objective: "x".into(),
        phase: GoalPhase::Active,
        blocked_reason: None,
        max_goal_rounds: 25,
        rounds_started: 0,
        created_at: goal.created_at,
        updated_at: goal.updated_at,
    };
    f.service
        .edit(USER, "conv_a", &gref(&goal.id, 1), Some("y"), None)
        .await
        .unwrap();
    let admitted = f.service.admit_round_for_test(USER, "conv_a", &stale).await;
    assert!(
        admitted.is_none(),
        "a round read at revision 1 must not be counted against revision 2"
    );
    assert_eq!(view(&f, "conv_a").await.rounds_started, 0);
}

#[tokio::test]
async fn a_goal_the_model_completed_in_its_round_gets_no_further_round() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.driver.kick(USER, "conv_a").await;
    assert_eq!(f.sender.sent().len(), 1);
    f.service.complete(USER, "conv_a", &gref(&goal.id, 1)).await.unwrap();
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert_eq!(f.sender.sent().len(), 1);
    assert_eq!(f.recorder.last_goal_phase().as_deref(), Some("complete"));
}

#[tokio::test]
async fn the_driver_records_the_round_so_the_tool_can_tell_it_from_a_human_turn() {
    use aionui_goal::authority::TurnOrigin;
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    assert_eq!(f.service.turn_origin("conv_a", true), TurnOrigin::Human);
    assert_eq!(f.service.turn_origin("conv_a", false), TurnOrigin::None);
    f.driver.kick(USER, "conv_a").await;
    assert_eq!(
        f.service.turn_origin("conv_a", true),
        TurnOrigin::GoalRound {
            goal_id: goal.id.clone(),
            revision: 1,
            round: 1
        }
    );
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert_eq!(
        f.service.turn_origin("conv_a", true),
        TurnOrigin::GoalRound {
            goal_id: goal.id.clone(),
            revision: 1,
            round: 2
        },
        "the next round replaces the finished one"
    );
    f.service.complete(USER, "conv_a", &gref(&goal.id, 1)).await.unwrap();
    finish(&f, "conv_a", TurnFinishOutcome::Completed).await;
    assert_eq!(
        f.service.turn_origin("conv_a", true),
        TurnOrigin::Human,
        "a finished turn's round is forgotten"
    );
}
