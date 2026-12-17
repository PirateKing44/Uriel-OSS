//! Human `/goal` command: parse the text after `/goal` and run it against the
//! goal service.
//!
//! Ported from DeepSeek Harness `packages/goal/command-goal/src/index.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
//!
//! Differences from DSH: `status` is an explicit synonym for the empty form
//! (user's command list), and a rejected state change also says why.

use aionui_api_types::{GoalCommandResponse, GoalCommandResultKind, GoalPhase, GoalRef, GoalView};

use crate::domain::GoalError;
use crate::service::GoalService;

const USAGE: &str = "Usage: /goal [<objective>|status|pause|resume|clear|edit <objective>]";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GoalCommand {
    Show,
    Create(String),
    Edit(String),
    InvalidEdit,
    Pause,
    Resume,
    Clear,
}

/// Parse only the grammar `/goal` owns; any other input is an objective.
/// Control words match exactly (case-insensitive), so "pause the deploy" is an objective.
pub fn parse_goal_command(raw_input: &str) -> GoalCommand {
    let input = raw_input.trim();
    if input.is_empty() {
        return GoalCommand::Show;
    }
    match input.to_lowercase().as_str() {
        "status" => return GoalCommand::Show,
        "clear" => return GoalCommand::Clear,
        "pause" => return GoalCommand::Pause,
        "resume" => return GoalCommand::Resume,
        "edit" => return GoalCommand::InvalidEdit,
        _ => {}
    }
    // `edit` followed by whitespace; the objective is whatever follows.
    if let Some(rest) = input.get(..4).filter(|head| head.eq_ignore_ascii_case("edit"))
        && input[rest.len()..].starts_with(char::is_whitespace)
    {
        return GoalCommand::Edit(input[4..].trim().to_owned());
    }
    GoalCommand::Create(input.to_owned())
}

fn command_hint(goal: &GoalView) -> &'static str {
    use aionui_api_types::GoalActivation;
    match (goal.phase, goal.activation) {
        (GoalPhase::Active, GoalActivation::Armed) => "/goal edit <objective>, /goal pause, /goal clear",
        (GoalPhase::Active, _) | (GoalPhase::Paused | GoalPhase::Blocked, _) => {
            "/goal edit <objective>, /goal resume, /goal clear"
        }
        (GoalPhase::Complete, _) => "/goal <objective>, /goal clear",
    }
}

fn activation_label(goal: &GoalView) -> &'static str {
    match goal.activation {
        aionui_api_types::GoalActivation::Armed => "armed",
        aionui_api_types::GoalActivation::Disarmed => "disarmed",
    }
}

/// Render direct UI output without exposing compare-and-set internals.
fn render_goal(title: &str, goal: &GoalView) -> String {
    let mut lines = vec![title.to_owned(), format!("Status: {}", goal.phase.as_str())];
    if let Some(reason) = &goal.blocked_reason {
        lines.push(format!("Blocker: {}: {}", reason.code, reason.message));
    }
    lines.push(format!("Objective: {}", goal.objective));
    lines.push(format!("Rounds: {}/{}", goal.rounds_started, goal.max_goal_rounds));
    lines.push(format!("Activation: {}", activation_label(goal)));
    lines.push(String::new());
    lines.push(format!("Commands: {}", command_hint(goal)));
    lines.join("\n")
}

fn ok(text: String, goal: Option<GoalView>) -> GoalCommandResponse {
    GoalCommandResponse {
        kind: GoalCommandResultKind::Success,
        text,
        goal,
    }
}

fn err(text: String) -> GoalCommandResponse {
    GoalCommandResponse {
        kind: GoalCommandResultKind::Error,
        text,
        goal: None,
    }
}

fn missing_goal(action: &str) -> GoalCommandResponse {
    err(format!(
        "No goal is currently set; /goal {action} requires one. {USAGE}"
    ))
}

fn goal_ref(goal: &GoalView) -> GoalRef {
    GoalRef {
        id: goal.id.clone(),
        revision: goal.revision,
    }
}

/// Execute one `/goal` command. Expected domain rejections become an error
/// result; unexpected storage failures are returned as `Err`.
pub async fn execute_goal_command(
    service: &GoalService,
    user_id: &str,
    conversation_id: &str,
    raw_input: &str,
) -> Result<GoalCommandResponse, GoalError> {
    let command = parse_goal_command(raw_input);
    let current = service.get(user_id, conversation_id).await?;
    let outcome = run(service, user_id, conversation_id, command, current).await;
    match outcome {
        Err(GoalError::Storage(message)) => Err(GoalError::Storage(message)),
        Err(GoalError::ConversationNotFound) => Err(GoalError::ConversationNotFound),
        Err(error) => Ok(err(format!(
            "The goal command is not valid for the current state ({error}). Run /goal status to view available commands."
        ))),
        Ok(response) => Ok(response),
    }
}

async fn run(
    service: &GoalService,
    user_id: &str,
    conversation_id: &str,
    command: GoalCommand,
    current: Option<GoalView>,
) -> Result<GoalCommandResponse, GoalError> {
    Ok(match command {
        GoalCommand::Show => match current {
            None => ok(format!("No goal is currently set.\n{USAGE}"), None),
            Some(goal) => ok(render_goal("Goal", &goal), Some(goal)),
        },
        GoalCommand::InvalidEdit => err(format!("Goal editing requires a replacement objective.\n{USAGE}")),
        GoalCommand::Create(objective) => {
            if let Some(existing) = current.as_ref().filter(|g| g.phase != GoalPhase::Complete) {
                return Ok(err(format!(
                    "A goal is already {}. Use /goal edit <objective> to change it or /goal clear before replacing it.",
                    existing.phase.as_str()
                )));
            }
            let created = service.create(user_id, conversation_id, &objective, None).await?;
            ok(render_goal("Goal created", &created), Some(created))
        }
        GoalCommand::Edit(objective) => match current {
            None => missing_goal("edit"),
            Some(goal) if goal.phase == GoalPhase::Complete => {
                let created = service.create(user_id, conversation_id, &objective, None).await?;
                ok(render_goal("Goal created", &created), Some(created))
            }
            Some(goal) => {
                let edited = service
                    .edit(user_id, conversation_id, &goal_ref(&goal), Some(&objective), None)
                    .await?;
                ok(render_goal("Goal updated", &edited), Some(edited))
            }
        },
        GoalCommand::Pause => match current {
            None => missing_goal("pause"),
            Some(goal) => {
                let paused = service.pause(user_id, conversation_id, &goal_ref(&goal)).await?;
                ok(render_goal("Goal paused", &paused), Some(paused))
            }
        },
        GoalCommand::Resume => match current {
            None => missing_goal("resume"),
            Some(goal) => {
                let resumed = service.resume(user_id, conversation_id, &goal_ref(&goal)).await?;
                ok(render_goal("Goal resumed", &resumed), Some(resumed))
            }
        },
        GoalCommand::Clear => match current {
            None => ok("No goal to clear.".to_owned(), None),
            Some(goal) => {
                service.clear(user_id, conversation_id, &goal_ref(&goal)).await?;
                ok("Goal cleared.".to_owned(), None)
            }
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_exact_control_words_are_controls() {
        assert_eq!(parse_goal_command(""), GoalCommand::Show);
        assert_eq!(parse_goal_command("  status "), GoalCommand::Show);
        assert_eq!(parse_goal_command("PAUSE"), GoalCommand::Pause);
        assert_eq!(parse_goal_command("Resume"), GoalCommand::Resume);
        assert_eq!(parse_goal_command("clear"), GoalCommand::Clear);
        assert_eq!(
            parse_goal_command("pause the deploy"),
            GoalCommand::Create("pause the deploy".to_owned())
        );
        assert_eq!(
            parse_goal_command("clear the cache and rebuild"),
            GoalCommand::Create("clear the cache and rebuild".to_owned())
        );
        assert_eq!(
            parse_goal_command("status page redesign"),
            GoalCommand::Create("status page redesign".to_owned())
        );
    }

    #[test]
    fn edit_needs_whitespace_and_an_objective() {
        assert_eq!(parse_goal_command("edit"), GoalCommand::InvalidEdit);
        assert_eq!(
            parse_goal_command("edit  new text "),
            GoalCommand::Edit("new text".to_owned())
        );
        assert_eq!(parse_goal_command("EDIT x"), GoalCommand::Edit("x".to_owned()));
        assert_eq!(
            parse_goal_command("editor setup"),
            GoalCommand::Create("editor setup".to_owned())
        );
        assert_eq!(parse_goal_command("edit\tx"), GoalCommand::Edit("x".to_owned()));
    }
}
