//! Content guard for the `goal` auto-inject skill: the commands it documents
//! must be the ones the helper CLI wires, or the agent can never complete a goal.

use std::path::PathBuf;

fn body() -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("assets/builtin-skills/auto-inject/goal/SKILL.md");
    std::fs::read_to_string(&path).unwrap_or_else(|error| panic!("read {}: {error}", path.display()))
}

#[test]
fn the_skill_declares_the_name_the_resolver_will_discover() {
    let body = body();
    assert!(body.starts_with("---\n"));
    assert!(body.contains("name: goal"));
    assert!(body.contains("description:"));
}

#[test]
fn the_skill_documents_every_goal_subcommand() {
    let body = body();
    for sub in ["get", "create", "update", "complete", "block"] {
        assert!(
            body.contains(&format!("\"$AIONUI_HELPER_BIN\" goal {sub}")),
            "skill must document `goal {sub}`"
        );
    }
}

#[test]
fn the_skill_states_the_authority_rules() {
    let prose = body().split_whitespace().collect::<Vec<_>>().join(" ");
    for needle in [
        "only when one exists",
        "Never create or edit a goal unless the user asked",
        "verifiably",
        "at least 3 consecutive rounds",
        "cannot resume a goal",
        "wrapup",
        "<<'JSON'",
    ] {
        assert!(prose.contains(needle), "skill must say: {needle}");
    }
}
