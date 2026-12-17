//! `/goal` command behaviour (ports `command-goal.spec.ts`).
mod support;

use aionui_api_types::{GoalCommandResultKind, GoalPhase};
use aionui_goal::execute_goal_command;
use support::{USER, fixture};

#[tokio::test]
async fn status_with_no_goal_shows_usage_without_creating_anything() {
    let f = fixture(25).await;
    for input in ["", "status", "  STATUS  "] {
        let out = execute_goal_command(&f.service, USER, "conv_a", input).await.unwrap();
        assert_eq!(out.kind, GoalCommandResultKind::Success);
        assert!(
            out.text.starts_with("No goal is currently set.\nUsage: /goal"),
            "{}",
            out.text
        );
    }
    assert!(f.service.get(USER, "conv_a").await.unwrap().is_none());
}

#[tokio::test]
async fn an_objective_creates_a_trimmed_goal_and_a_second_one_is_refused() {
    let f = fixture(25).await;
    let out = execute_goal_command(&f.service, USER, "conv_a", "  ship the thing  ")
        .await
        .unwrap();
    assert_eq!(out.kind, GoalCommandResultKind::Success);
    assert!(
        out.text
            .starts_with("Goal created\nStatus: active\nObjective: ship the thing\nRounds: 0/25\nActivation: armed")
    );
    assert!(
        out.text
            .contains("Commands: /goal edit <objective>, /goal pause, /goal clear")
    );
    let again = execute_goal_command(&f.service, USER, "conv_a", "something else")
        .await
        .unwrap();
    assert_eq!(again.kind, GoalCommandResultKind::Error);
    assert!(again.text.starts_with("A goal is already active."), "{}", again.text);
    assert_eq!(
        f.service.get(USER, "conv_a").await.unwrap().unwrap().objective,
        "ship the thing"
    );
}

#[tokio::test]
async fn control_words_pause_resume_and_clear() {
    let f = fixture(25).await;
    execute_goal_command(&f.service, USER, "conv_a", "work").await.unwrap();
    let paused = execute_goal_command(&f.service, USER, "conv_a", "pause").await.unwrap();
    assert!(
        paused.text.starts_with("Goal paused\nStatus: paused"),
        "{}",
        paused.text
    );
    assert!(paused.text.contains("Activation: disarmed"));
    let resumed = execute_goal_command(&f.service, USER, "conv_a", "resume")
        .await
        .unwrap();
    assert!(
        resumed.text.starts_with("Goal resumed\nStatus: active"),
        "{}",
        resumed.text
    );
    let cleared = execute_goal_command(&f.service, USER, "conv_a", "clear").await.unwrap();
    assert_eq!(
        (cleared.kind, cleared.text.as_str()),
        (GoalCommandResultKind::Success, "Goal cleared.")
    );
    assert!(f.service.get(USER, "conv_a").await.unwrap().is_none());
    let nothing = execute_goal_command(&f.service, USER, "conv_a", "clear").await.unwrap();
    assert_eq!(nothing.text, "No goal to clear.");
}

#[tokio::test]
async fn a_sentence_that_starts_with_a_control_word_is_an_objective() {
    let f = fixture(25).await;
    let out = execute_goal_command(&f.service, USER, "conv_a", "pause the deploy pipeline")
        .await
        .unwrap();
    assert!(
        out.text.contains("Objective: pause the deploy pipeline"),
        "{}",
        out.text
    );
    assert_eq!(
        f.service.get(USER, "conv_a").await.unwrap().unwrap().phase,
        GoalPhase::Active
    );
}

#[tokio::test]
async fn edit_changes_the_objective_requires_one_and_replaces_a_complete_goal() {
    let f = fixture(25).await;
    let missing = execute_goal_command(&f.service, USER, "conv_a", "edit new")
        .await
        .unwrap();
    assert!(
        missing
            .text
            .starts_with("No goal is currently set; /goal edit requires one."),
        "{}",
        missing.text
    );
    execute_goal_command(&f.service, USER, "conv_a", "old").await.unwrap();
    let bare = execute_goal_command(&f.service, USER, "conv_a", "edit").await.unwrap();
    assert!(
        bare.text.starts_with("Goal editing requires a replacement objective."),
        "{}",
        bare.text
    );
    let edited = execute_goal_command(&f.service, USER, "conv_a", "edit new")
        .await
        .unwrap();
    assert!(
        edited.text.starts_with("Goal updated\nStatus: active\nObjective: new"),
        "{}",
        edited.text
    );
    let goal = f.service.get(USER, "conv_a").await.unwrap().unwrap();
    f.service
        .complete(
            USER,
            "conv_a",
            &aionui_api_types::GoalRef {
                id: goal.id,
                revision: goal.revision,
            },
        )
        .await
        .unwrap();
    let replaced = execute_goal_command(&f.service, USER, "conv_a", "edit fresh start")
        .await
        .unwrap();
    assert!(
        replaced
            .text
            .starts_with("Goal created\nStatus: active\nObjective: fresh start"),
        "{}",
        replaced.text
    );
}

#[tokio::test]
async fn invalid_states_become_command_errors_with_the_reason() {
    let f = fixture(25).await;
    for word in ["pause", "resume"] {
        let out = execute_goal_command(&f.service, USER, "conv_a", word).await.unwrap();
        assert_eq!(out.kind, GoalCommandResultKind::Error);
        assert!(
            out.text
                .starts_with(&format!("No goal is currently set; /goal {word} requires one."))
        );
    }
    execute_goal_command(&f.service, USER, "conv_a", "work").await.unwrap();
    let resume_active = execute_goal_command(&f.service, USER, "conv_a", "resume")
        .await
        .unwrap();
    assert_eq!(resume_active.kind, GoalCommandResultKind::Error);
    assert!(
        resume_active.text.contains("already active and armed") && resume_active.text.contains("/goal status"),
        "{}",
        resume_active.text
    );
}

#[tokio::test]
async fn storage_and_conversation_failures_are_not_dressed_up_as_command_results() {
    let f = fixture(25).await;
    let error = execute_goal_command(&f.service, USER, "no_such_conversation", "work")
        .await
        .unwrap_err();
    assert_eq!(error.code(), "GOAL_CONVERSATION_NOT_FOUND");
}
