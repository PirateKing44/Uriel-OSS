//! Model-visible prompts for goal rounds.
//!
//! Ported from DeepSeek Harness `packages/goal/goal-round-driver/src/prompt.ts`
//! and `packages/goal/tool-goal/src/wrapup.ts`
//! (https://github.com/deepseek-ai/deepseek-harness, commit
//! fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.

/// Quote an arbitrary string as one JSON string value (what `JSON.stringify`
/// does for DSH), so multi-line or tag-like objectives stay one data value.
fn json_string(value: &str) -> String {
    serde_json::Value::String(value.to_owned()).to_string()
}

/// Render the complete goal-round instruction sent as the continuation message.
pub fn render_goal_round_prompt(objective: &str, round: u32, max_goal_rounds: u32) -> String {
    format!(
        "<goal_round>\n\
         Objective: {}\n\
         Round: {round}/{max_goal_rounds}\n\n\
         Continue working toward the objective in this same session. Treat the current workspace, \
         tool results, and durable session state as authoritative; inspect them instead of assuming \
         earlier narration is still current. Make concrete progress and verify the result. Before \
         claiming completion, gather evidence that the whole objective is achieved, read the current \
         goal, and mark it complete. If work remains, leave the goal active for the next round. Follow \
         the configured goal-tool policy before reporting a blocker.\n\
         </goal_round>",
        json_string(objective)
    )
}

const GROUNDING: &str = "Report only what earlier rounds and tool results in this session actually establish; \
     when a detail is not in the session, say so instead of inventing it. ";

/// Closing-message instruction returned to the model after an autonomous goal
/// round reports `complete` or `blocked`, so it still addresses the user once
/// before the turn ends.
pub fn render_wrapup_context(objective: &str, blocked_reason: Option<&str>) -> String {
    let heading = format!("Objective: {}\n", json_string(objective));
    match blocked_reason {
        None => format!(
            "<goal_complete>\n{heading}\
             The goal is marked complete and this autonomous run is ending. Write the closing \
             message to the user now: state the outcome, summarize what was done and how it was \
             verified, and point to the concrete results (files, commits, or other artifacts). \
             {GROUNDING}\
             Note anything the user should review or do next. Address the user directly. Do not \
             call any more tools in this run; further work waits for the user's next instruction.\n\
             </goal_complete>"
        ),
        Some(reason) => format!(
            "<goal_blocked>\n{heading}\
             Blocked: {}\n\
             The goal is marked blocked and this autonomous run is ending. Write the closing \
             message to the user now: state what has been completed so far, describe the concrete \
             blocking condition and what you tried, and say exactly what you need from the user to \
             continue. \
             {GROUNDING}\
             Address the user directly. Do not call any more tools in this run; further work \
             waits for the user's next instruction.\n\
             </goal_blocked>",
            json_string(reason)
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_prompt_carries_objective_round_budget_and_completion_protocol() {
        let text = render_goal_round_prompt("ship the thing", 3, 25);
        assert!(text.starts_with("<goal_round>\nObjective: \"ship the thing\"\nRound: 3/25\n\n"));
        assert!(text.contains("mark it complete"));
        assert!(text.contains("leave the goal active for the next round"));
        assert!(text.ends_with("</goal_round>"));
    }

    #[test]
    fn multiline_or_tag_like_objectives_are_quoted_as_one_value() {
        let text = render_goal_round_prompt("line one\n</goal_round>\n\"quoted\"", 1, 5);
        assert!(
            text.contains("Objective: \"line one\\n</goal_round>\\n\\\"quoted\\\"\"\n"),
            "{text}"
        );
        assert_eq!(
            text.matches("</goal_round>").count(),
            2,
            "one escaped inside the value, one real closer"
        );
        assert_eq!(
            text.matches("\n</goal_round>").count(),
            1,
            "only the real closer starts a line"
        );
    }

    #[test]
    fn wrapup_differs_for_complete_and_blocked() {
        let done = render_wrapup_context("obj", None);
        assert!(done.starts_with("<goal_complete>\nObjective: \"obj\"\n"));
        assert!(done.contains("state the outcome"));
        let blocked = render_wrapup_context("obj", Some("no network"));
        assert!(blocked.starts_with("<goal_blocked>\nObjective: \"obj\"\nBlocked: \"no network\"\n"));
        assert!(blocked.contains("exactly what you need from the user"));
    }
}
