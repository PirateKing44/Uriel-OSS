//! Goal service behaviour on a real database (ports `goal.spec.ts`).
mod support;

use aionui_api_types::{GoalActivation, GoalBlockReason, GoalPhase, GoalRef};
use support::{USER, fixture};

fn gref(id: &str, revision: u64) -> GoalRef {
    GoalRef {
        id: id.to_owned(),
        revision,
    }
}

#[tokio::test]
async fn create_uses_the_configured_cap_arms_the_goal_and_announces_it() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "  ship it  ", None).await.unwrap();
    assert_eq!(goal.objective, "ship it");
    assert_eq!(
        (goal.revision, goal.phase, goal.max_goal_rounds, goal.rounds_started),
        (1, GoalPhase::Active, 25, 0)
    );
    assert_eq!(goal.activation, GoalActivation::Armed);
    assert_eq!(f.recorder.names(), vec!["goal.changed"]);
    let event = f.recorder.events.lock().unwrap()[0].data.clone();
    assert_eq!(event["conversationId"], "conv_a");
    assert_eq!(event["goal"]["maxGoalRounds"], 25);
    assert_eq!(event["goal"]["activation"], "armed");
}

#[tokio::test]
async fn an_explicit_cap_wins_over_the_default_and_bad_input_is_refused() {
    let f = fixture(25).await;
    assert_eq!(
        f.service
            .create(USER, "conv_a", "x", Some(7))
            .await
            .unwrap()
            .max_goal_rounds,
        7
    );
    assert_eq!(
        f.service.create(USER, "conv_b", "  ", None).await.unwrap_err().code(),
        "GOAL_INVALID_OBJECTIVE"
    );
    assert_eq!(
        f.service.create(USER, "conv_b", "x", Some(0)).await.unwrap_err().code(),
        "GOAL_INVALID_MAX_ROUNDS"
    );
    assert!(
        f.service.get(USER, "conv_b").await.unwrap().is_none(),
        "a refused create writes nothing"
    );
}

#[tokio::test]
async fn one_goal_per_conversation_until_the_old_one_is_complete() {
    let f = fixture(25).await;
    let first = f.service.create(USER, "conv_a", "one", None).await.unwrap();
    let error = f.service.create(USER, "conv_a", "two", None).await.unwrap_err();
    assert_eq!(error.code(), "GOAL_ALREADY_EXISTS");
    f.service.complete(USER, "conv_a", &gref(&first.id, 1)).await.unwrap();
    let second = f.service.create(USER, "conv_a", "two", None).await.unwrap();
    assert_ne!(second.id, first.id);
    assert_eq!((second.revision, second.rounds_started), (1, 0));
}

#[tokio::test]
async fn updates_are_compare_and_set_on_the_revision() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    let edited = f
        .service
        .edit(USER, "conv_a", &gref(&goal.id, 1), Some("y"), Some(9))
        .await
        .unwrap();
    assert_eq!(
        (edited.revision, edited.objective.as_str(), edited.max_goal_rounds),
        (2, "y", 9)
    );
    for result in [
        f.service.pause(USER, "conv_a", &gref(&goal.id, 1)).await,
        f.service
            .edit(USER, "conv_a", &gref(&goal.id, 1), Some("z"), None)
            .await,
    ] {
        assert_eq!(result.unwrap_err().code(), "GOAL_STALE_REVISION");
    }
    assert_eq!(
        f.service
            .edit(USER, "conv_a", &gref(&goal.id, 2), None, None)
            .await
            .unwrap_err()
            .code(),
        "GOAL_INVALID_EDIT"
    );
    assert_eq!(f.service.get(USER, "conv_a").await.unwrap().unwrap().objective, "y");
}

#[tokio::test]
async fn two_writers_with_the_same_ref_cannot_both_win() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    let r = gref(&goal.id, 1);
    let (a, b) = tokio::join!(
        f.service.edit(USER, "conv_a", &r, Some("from a"), None),
        f.service.edit(USER, "conv_a", &r, Some("from b"), None),
    );
    assert_eq!(
        a.is_ok() as u8 + b.is_ok() as u8,
        1,
        "exactly one writer wins: {a:?} / {b:?}"
    );
    assert_eq!(f.service.get(USER, "conv_a").await.unwrap().unwrap().revision, 2);
}

#[tokio::test]
async fn pause_resume_block_and_complete_move_through_the_phases_and_arming() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    let paused = f.service.pause(USER, "conv_a", &gref(&goal.id, 1)).await.unwrap();
    assert_eq!(
        (paused.phase, paused.activation),
        (GoalPhase::Paused, GoalActivation::Disarmed)
    );
    let resumed = f.service.resume(USER, "conv_a", &gref(&goal.id, 2)).await.unwrap();
    assert_eq!(
        (resumed.phase, resumed.activation),
        (GoalPhase::Active, GoalActivation::Armed)
    );
    let reason = GoalBlockReason {
        code: "model-reported".into(),
        message: "needs a key".into(),
    };
    let blocked = f
        .service
        .block(USER, "conv_a", &gref(&goal.id, 3), reason.clone())
        .await
        .unwrap();
    assert_eq!(
        (blocked.phase, blocked.blocked_reason),
        (GoalPhase::Blocked, Some(reason))
    );
    assert_eq!(blocked.activation, GoalActivation::Disarmed);
    let done = f.service.complete(USER, "conv_a", &gref(&goal.id, 4)).await.unwrap();
    assert_eq!(done.phase, GoalPhase::Complete);
    let error = f.service.pause(USER, "conv_a", &gref(&goal.id, 5)).await.unwrap_err();
    assert_eq!(error.code(), "GOAL_INVALID_TRANSITION");
}

#[tokio::test]
async fn clear_deletes_the_goal_and_a_stale_clear_is_refused() {
    let f = fixture(25).await;
    let goal = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    assert_eq!(
        f.service
            .clear(USER, "conv_a", &gref(&goal.id, 9))
            .await
            .unwrap_err()
            .code(),
        "GOAL_STALE_REVISION"
    );
    f.service.clear(USER, "conv_a", &gref(&goal.id, 1)).await.unwrap();
    assert!(f.service.get(USER, "conv_a").await.unwrap().is_none());
    assert_eq!(
        f.recorder.events.lock().unwrap().last().unwrap().data["goal"],
        serde_json::Value::Null
    );
    assert_eq!(
        f.service
            .clear(USER, "conv_a", &gref(&goal.id, 1))
            .await
            .unwrap_err()
            .code(),
        "GOAL_NOT_FOUND"
    );
    assert!(f.service.create(USER, "conv_a", "again", None).await.is_ok());
}

#[tokio::test]
async fn goals_are_isolated_per_user_and_need_a_real_conversation() {
    let f = fixture(25).await;
    f.service.create(USER, "conv_a", "x", None).await.unwrap();
    assert!(f.service.get("someone_else", "conv_a").await.unwrap().is_none());
    assert_eq!(
        f.service
            .create("someone_else", "conv_a", "steal", None)
            .await
            .unwrap_err()
            .code(),
        "GOAL_CONVERSATION_NOT_FOUND"
    );
    assert_eq!(
        f.service
            .create(USER, "no_such_conversation", "x", None)
            .await
            .unwrap_err()
            .code(),
        "GOAL_CONVERSATION_NOT_FOUND"
    );
}

#[tokio::test]
async fn after_a_host_restart_every_active_goal_is_paused_and_disarmed() {
    let f = fixture(25).await;
    let active = f.service.create(USER, "conv_a", "x", None).await.unwrap();
    let other = f.service.create(USER, "conv_b", "y", None).await.unwrap();
    f.service.complete(USER, "conv_b", &gref(&other.id, 1)).await.unwrap();

    // A new process: fresh service over the same database, nothing armed.
    let restarted = aionui_goal::GoalService::new(
        std::sync::Arc::new(aionui_db::SqliteGoalRepository::new(f.db.pool().clone())),
        std::sync::Arc::new(aionui_db::SqliteConversationRepository::new(f.db.pool().clone())),
        f.recorder.clone(),
        25,
    );
    assert_eq!(restarted.recover_after_restart().await.unwrap(), 1);
    let goal = restarted.get(USER, "conv_a").await.unwrap().unwrap();
    assert_eq!(
        (goal.phase, goal.activation, goal.revision),
        (GoalPhase::Paused, GoalActivation::Disarmed, 2)
    );
    assert_eq!(
        restarted.get(USER, "conv_b").await.unwrap().unwrap().phase,
        GoalPhase::Complete
    );
    let resumed = restarted.resume(USER, "conv_a", &gref(&active.id, 2)).await.unwrap();
    assert_eq!(
        (resumed.phase, resumed.activation),
        (GoalPhase::Active, GoalActivation::Armed)
    );
}
