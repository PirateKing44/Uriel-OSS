//! Model-facing tool authority (ports the cases of `tool-goal.spec.ts` that
//! concern who may change a goal).
mod support;

use aionui_api_types::GoalPhase;
use aionui_common::{OnConversationTurnFinished, TurnFinishOutcome};
use aionui_goal::{GoalTools, RoundKicker, UpdateAction, UpdateGoalInput};
use support::{Fixture, USER, fixture};

fn tools(f: &Fixture) -> GoalTools {
    GoalTools::new(f.service.clone(), f.sender.clone())
}

fn update(goal_id: &str, revision: u64, action: UpdateAction) -> UpdateGoalInput {
    UpdateGoalInput {
        goal_id: goal_id.to_owned(),
        revision,
        action,
        objective: None,
        max_goal_rounds: None,
        blocked_reason: Some("cannot reach the registry".to_owned()),
    }
}

#[tokio::test]
async fn the_model_may_create_a_goal_only_in_a_turn_the_user_started() {
    let f = fixture(25).await;
    let t = tools(&f);
    // No open turn.
    assert_eq!(
        t.create(USER, "conv_a", "x", None).await.unwrap_err().code,
        "GOAL_TOOL_DRIVER_REQUIRED"
    );
    f.sender.set_active(true);
    let created = t.create(USER, "conv_a", "x", Some(5)).await.unwrap();
    assert_eq!(created.goal.unwrap().max_goal_rounds, 5);
}

#[tokio::test]
async fn an_automatic_round_cannot_create_or_edit_a_goal() {
    let f = fixture(25).await;
    let t = tools(&f);
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.driver.kick(USER, "conv_a").await; // round 1 is now the open turn
    f.sender.set_active(true);
    assert_eq!(
        t.create(USER, "conv_a", "y", None).await.unwrap_err().code,
        "GOAL_TOOL_AUTHORITY_REQUIRED"
    );
    let mut edit = update(&goal.id, 1, UpdateAction::Edit);
    edit.objective = Some("hijack".into());
    assert_eq!(
        t.update(USER, "conv_a", edit).await.unwrap_err().code,
        "GOAL_TOOL_AUTHORITY_REQUIRED"
    );
    assert_eq!(
        t.update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Pause))
            .await
            .unwrap_err()
            .code,
        "GOAL_TOOL_AUTHORITY_REQUIRED"
    );
    assert_eq!(f.service.get(USER, "conv_a").await.unwrap().unwrap().objective, "x");
}

#[tokio::test]
async fn a_round_may_complete_its_goal_and_gets_a_wrapup_instruction() {
    let f = fixture(25).await;
    let t = tools(&f);
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.driver.kick(USER, "conv_a").await;
    f.sender.set_active(true);
    let out = t
        .update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Complete))
        .await
        .unwrap();
    assert_eq!(out.goal.unwrap().phase, GoalPhase::Complete);
    assert!(out.wrapup.unwrap().starts_with("<goal_complete>"));
}

#[tokio::test]
async fn a_human_turn_completes_without_a_wrapup_and_blocks_without_the_round_threshold() {
    let f = fixture(25).await;
    let t = tools(&f);
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.sender.set_active(true); // a human turn: no round recorded
    let out = t
        .update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Blocked))
        .await
        .unwrap();
    assert_eq!(out.goal.as_ref().unwrap().phase, GoalPhase::Blocked);
    assert_eq!(out.goal.unwrap().blocked_reason.unwrap().code, "model-reported");
    assert!(out.wrapup.is_none());
}

#[tokio::test]
async fn the_model_cannot_block_before_three_rounds_and_needs_a_reason() {
    let f = fixture(25).await;
    let t = tools(&f);
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.driver.kick(USER, "conv_a").await; // round 1
    f.sender.set_active(true);
    let err = t
        .update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Blocked))
        .await
        .unwrap_err();
    assert_eq!(err.code, "GOAL_TOOL_BLOCK_THRESHOLD");
    // Advance to round 3.
    for _ in 0..2 {
        f.sender.set_active(false);
        f.driver
            .on_turn_finished(USER, "conv_a", "t", TurnFinishOutcome::Completed)
            .await;
    }
    f.sender.set_active(true);
    let mut no_reason = update(&goal.id, 1, UpdateAction::Blocked);
    no_reason.blocked_reason = Some("  ".into());
    assert_eq!(
        t.update(USER, "conv_a", no_reason).await.unwrap_err().code,
        "GOAL_TOOL_INVALID_UPDATE"
    );
    let out = t
        .update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Blocked))
        .await
        .unwrap();
    assert!(out.wrapup.unwrap().starts_with("<goal_blocked>"));
}

#[tokio::test]
async fn stale_refs_and_malformed_ids_are_rejected_and_without_a_turn_nothing_changes() {
    let f = fixture(25).await;
    let t = tools(&f);
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    f.sender.set_active(true);
    assert_eq!(
        t.update(USER, "conv_a", update(&goal.id, 9, UpdateAction::Complete))
            .await
            .unwrap_err()
            .code,
        "GOAL_STALE_REVISION"
    );
    assert_eq!(
        t.update(USER, "conv_a", update(" ", 1, UpdateAction::Complete))
            .await
            .unwrap_err()
            .code,
        "GOAL_TOOL_INVALID_UPDATE"
    );
    f.sender.set_active(false);
    assert_eq!(
        t.update(USER, "conv_a", update(&goal.id, 1, UpdateAction::Complete))
            .await
            .unwrap_err()
            .code,
        "GOAL_TOOL_DRIVER_REQUIRED"
    );
    assert_eq!(
        f.service.get(USER, "conv_a").await.unwrap().unwrap().phase,
        GoalPhase::Active
    );
    assert!(t.get(USER, "conv_a").await.unwrap().goal.is_some());
}

#[tokio::test]
async fn the_model_cannot_exceed_the_default_cap_replace_the_objective_or_raise_the_limit() {
    let f = fixture(25).await;
    let t = tools(&f);
    f.sender.set_active(true);
    assert_eq!(
        t.create(USER, "conv_a", "x", Some(u32::MAX)).await.unwrap_err().code,
        "GOAL_TOOL_CAP_REQUIRES_USER"
    );
    assert_eq!(
        t.create(USER, "conv_a", "x", Some(26)).await.unwrap_err().code,
        "GOAL_TOOL_CAP_REQUIRES_USER"
    );
    let goal = t.create(USER, "conv_a", "x", Some(10)).await.unwrap().goal.unwrap();

    let mut replace = update(&goal.id, 1, UpdateAction::Edit);
    replace.objective = Some("hijack".into());
    assert_eq!(
        t.update(USER, "conv_a", replace).await.unwrap_err().code,
        "GOAL_TOOL_EDIT_REQUIRES_USER"
    );
    let mut raise = update(&goal.id, 1, UpdateAction::Edit);
    raise.max_goal_rounds = Some(11);
    assert_eq!(
        t.update(USER, "conv_a", raise).await.unwrap_err().code,
        "GOAL_TOOL_EDIT_REQUIRES_USER"
    );
    // Lowering is harmless and allowed.
    let mut lower = update(&goal.id, 1, UpdateAction::Edit);
    lower.max_goal_rounds = Some(3);
    assert_eq!(
        t.update(USER, "conv_a", lower)
            .await
            .unwrap()
            .goal
            .unwrap()
            .max_goal_rounds,
        3
    );
}

#[tokio::test]
async fn the_user_can_set_a_higher_cap_but_not_past_the_hard_limit() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", Some(100)).await.unwrap();
    assert_eq!(goal.max_goal_rounds, 100);
    let err = f
        .service
        .edit(
            USER,
            "conv_a",
            &aionui_api_types::GoalRef {
                id: goal.id.clone(),
                revision: goal.revision,
            },
            None,
            Some(101),
        )
        .await
        .unwrap_err();
    assert_eq!(err.code(), "GOAL_INVALID_MAX_ROUNDS");
    assert_eq!(
        f.service
            .create(USER, "conv_b", "y", Some(u32::MAX))
            .await
            .unwrap_err()
            .code(),
        "GOAL_INVALID_MAX_ROUNDS"
    );
}
