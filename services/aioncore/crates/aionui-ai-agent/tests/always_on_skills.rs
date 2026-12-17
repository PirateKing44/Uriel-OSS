//! Skills imported from other tools are enabled for every chat by default. The
//! conversation's own snapshot never listed them, so delivery adds them: native
//! delivery (Claude `--add-dir`, Codex skills root) sees them here; the
//! first-message injector is covered in `first_message_injector.rs`. A
//! switched-off or missing one must vanish.

#![allow(clippy::await_holding_lock)]

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use aionui_ai_agent::AcpSkillManager;
use aionui_ai_agent::skill_delivery_plan::{SkillDeliveryPlanInput, plan_skill_delivery};
use aionui_api_types::{LocalSkillRef, SkillDelivery, SkillDeliveryMode};
use aionui_db::{SqliteSkillRepository, init_database_memory};
use aionui_extension::skill_local_import::import_local_skills_for_user;
use aionui_extension::{BUILTIN_SKILLS_ENV_VAR, resolve_skill_paths, set_skill_enabled_for_all_for_user};
use tempfile::TempDir;

const USER: &str = "system_default_user";
static ENV_MUTEX: Mutex<()> = Mutex::new(());

struct World {
    _tmp: TempDir,
    home: PathBuf,
    repo: Arc<SqliteSkillRepository>,
    manager: Arc<AcpSkillManager>,
}

fn write_skill(dir: &Path, name: &str) {
    fs::create_dir_all(dir).unwrap();
    fs::write(
        dir.join("SKILL.md"),
        format!("---\nname: {name}\ndescription: about {name}\n---\nbody of {name}\n"),
    )
    .unwrap();
}

async fn world() -> World {
    let tmp = TempDir::new().unwrap();
    let base = fs::canonicalize(tmp.path()).unwrap();
    let home = base.join("home");
    let data = home.join("uriel-data");
    fs::create_dir_all(&data).unwrap();
    // An empty builtin corpus: only the imported skills are in play.
    let builtin = base.join("builtin-empty");
    fs::create_dir_all(&builtin).unwrap();
    unsafe { std::env::set_var(BUILTIN_SKILLS_ENV_VAR, &builtin) };
    let paths = Arc::new(resolve_skill_paths(&base, &data));
    let db = init_database_memory().await.unwrap();
    let repo = Arc::new(SqliteSkillRepository::new(db.pool().clone()));
    std::mem::forget(db);
    let manager = AcpSkillManager::new_with_repo(paths.clone(), repo.clone());
    write_skill(&home.join(".claude/skills/alpha"), "alpha");
    write_skill(&home.join(".codex/skills/beta"), "beta");
    let reqs = [
        LocalSkillRef {
            source_tool: "claude".into(),
            path: home.join(".claude/skills/alpha").to_string_lossy().into_owned(),
        },
        LocalSkillRef {
            source_tool: "codex".into(),
            path: home.join(".codex/skills/beta").to_string_lossy().into_owned(),
        },
    ];
    let out = import_local_skills_for_user(&paths, repo.as_ref(), USER, &home, &reqs)
        .await
        .unwrap();
    assert!(out.failed.is_empty(), "{:?}", out.failed);
    World {
        _tmp: tmp,
        home,
        repo,
        manager,
    }
}

fn claude_like() -> SkillDelivery {
    SkillDelivery {
        mode: SkillDeliveryMode::Argv,
        args: vec!["--plugin-dir".into(), "{skill_view_dir}".into()],
        allow_dir_args: vec!["--add-dir".into(), "{skill_dir}".into()],
        method: None,
    }
}

#[tokio::test]
async fn native_delivery_gets_the_always_on_skills_without_per_chat_selection() {
    let _guard = ENV_MUTEX.lock().unwrap();
    let w = world().await;

    // The chat's own snapshot is empty.
    let effective = w.manager.with_always_on_for_user(USER, &[]).await;
    assert_eq!(effective, ["alpha", "beta"]);
    let dirs = w.manager.resolve_skill_dirs_for_user(USER, &effective).await;
    assert_eq!(dirs.len(), 2);

    // What the factory hands the CLI: the LIVE source directories.
    let plan = plan_skill_delivery(SkillDeliveryPlanInput {
        delivery: Some(claude_like()),
        view_dir: Some("/data/session-skills/u/c".into()),
        view_skills_dir: Some("/data/session-skills/u/c/skills".into()),
        skill_dirs: dirs,
    });
    let live_alpha = w.home.join(".claude/skills/alpha").to_string_lossy().into_owned();
    let live_beta = w.home.join(".codex/skills/beta").to_string_lossy().into_owned();
    assert!(plan.extra_args.contains(&live_alpha), "{:?}", plan.extra_args);
    assert!(plan.extra_args.contains(&live_beta), "{:?}", plan.extra_args);

    // A skill the chat already selected is not doubled.
    let with_snapshot = w
        .manager
        .with_always_on_for_user(USER, &["alpha".into(), "mine".into()])
        .await;
    assert_eq!(with_snapshot, ["alpha", "mine", "beta"]);
}

#[tokio::test]
async fn switching_a_skill_off_or_losing_its_source_removes_it_from_delivery() {
    let _guard = ENV_MUTEX.lock().unwrap();
    let w = world().await;
    set_skill_enabled_for_all_for_user(w.repo.as_ref(), USER, "alpha", false)
        .await
        .unwrap();
    assert_eq!(w.manager.with_always_on_for_user(USER, &[]).await, ["beta"]);

    fs::remove_dir_all(w.home.join(".codex/skills/beta")).unwrap();
    assert!(w.manager.with_always_on_for_user(USER, &[]).await.is_empty());
}
