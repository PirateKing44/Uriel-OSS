//! Linked import of skills from other tools: scan, link, dedup, delivery,
//! missing sources, refusals, and the always-on flag. Every "home" here is a
//! temp dir laid out like the real tool folders (see `skill_link.rs` for the
//! observed layouts).

use std::fs;
use std::path::{Path, PathBuf};

use aionui_api_types::{LocalSkillImportStatus, LocalSkillRef};
use aionui_db::{ISkillRepository, SqliteSkillRepository, UpsertSkillParams};
use aionui_extension::skill_local_import::{import_local_skills_for_user, onboarding_scan_for_user};
use aionui_extension::skill_service::delete_skill_with_repo_for_user;
use aionui_extension::{
    SkillPaths, always_on_skill_names_for_user, list_available_skills_with_repo_for_user,
    list_skills_for_management_with_repo_for_user, materialize_skills_for_agent_with_repo_for_user,
    set_skill_enabled_for_all_for_user,
};
use tempfile::TempDir;

const USER: &str = "system_default_user";

struct World {
    _tmp: TempDir,
    home: PathBuf,
    paths: SkillPaths,
    repo: SqliteSkillRepository,
}

async fn world() -> World {
    let tmp = TempDir::new().unwrap();
    let base = fs::canonicalize(tmp.path()).unwrap();
    let home = base.join("home");
    let data = home.join("uriel-data");
    fs::create_dir_all(&data).unwrap();
    let paths = SkillPaths {
        data_dir: data.clone(),
        user_skills_dir: data.join("skills"),
        cron_skills_dir: data.join("cron/skills"),
        builtin_skills_dir: data.join("builtin-skills"),
        builtin_rules_dir: data.join("builtin-rules"),
        assistant_rules_dir: data.join("assistant-rules"),
        assistant_skills_dir: data.join("assistant-skills"),
    };
    let db = aionui_db::init_database_memory().await.unwrap();
    let repo = SqliteSkillRepository::new(db.pool().clone());
    std::mem::forget(db);
    World {
        _tmp: tmp,
        home,
        paths,
        repo,
    }
}

fn write_skill(dir: &Path, name: &str, body: &str) {
    fs::create_dir_all(dir).unwrap();
    fs::write(
        dir.join("SKILL.md"),
        format!("---\nname: {name}\ndescription: about {name}\n---\n{body}\n"),
    )
    .unwrap();
}

fn r(tool: &str, path: &Path) -> LocalSkillRef {
    LocalSkillRef {
        source_tool: tool.to_owned(),
        path: path.to_string_lossy().into_owned(),
    }
}

async fn names(w: &World) -> Vec<String> {
    let mut n: Vec<String> = list_skills_for_management_with_repo_for_user(&w.paths, &w.repo, USER)
        .await
        .unwrap()
        .into_iter()
        .map(|s| s.name)
        .collect();
    n.sort();
    n
}

/// A home with one skill per tool plus nested Hermes categories and a plugin.
fn populate(home: &Path) {
    write_skill(&home.join(".claude/skills/alpha"), "alpha", "claude");
    write_skill(&home.join(".codex/skills/beta"), "beta", "codex");
    write_skill(&home.join(".codex/skills/.system/imagegen"), "imagegen", "internal");
    write_skill(&home.join(".hermes/skills/productivity/pdf"), "pdf", "hermes nested");
    write_skill(&home.join(".hermes/skills/flat-one"), "flat-one", "hermes flat");
    write_skill(
        &home.join(".hermes/profiles/scribe/skills/notes/scribe-notes"),
        "scribe-notes",
        "profile",
    );
    write_skill(&home.join(".agents/skills/gamma"), "gamma", "agents");
    let install = home.join(".claude/plugins/cache/m/stripe/1.0.0");
    write_skill(&install.join("skills/stripe-pay"), "stripe-pay", "plugin");
    fs::write(
        home.join(".claude/plugins/installed_plugins.json"),
        format!(
            r#"{{"version":2,"plugins":{{"stripe@m":[{{"installPath":"{}"}}]}}}}"#,
            install.display()
        ),
    )
    .unwrap();
}

#[tokio::test]
async fn scan_reports_every_source_and_imports_nothing() {
    let w = world().await;
    populate(&w.home);
    let scan = onboarding_scan_for_user(&w.paths, &w.repo, USER, &w.home)
        .await
        .unwrap();

    let by_label = |label: &str| {
        scan.sources
            .iter()
            .find(|s| s.label == label)
            .unwrap_or_else(|| panic!("{label}"))
    };
    let skill_names = |label: &str| -> Vec<String> { by_label(label).skills.iter().map(|s| s.name.clone()).collect() };
    assert_eq!(skill_names("Claude"), ["alpha"]);
    assert_eq!(skill_names("Codex"), ["beta"]);
    assert_eq!(skill_names("Agents folder"), ["gamma"]);
    assert_eq!(skill_names("Hermes"), ["flat-one", "pdf"]);
    assert_eq!(skill_names("Hermes profile scribe"), ["scribe-notes"]);
    assert_eq!(skill_names("Claude plugin stripe"), ["stripe-pay"]);
    assert!(!by_label("Gemini").exists, "no Gemini folder in this home");
    assert!(by_label("Gemini").skills.is_empty());

    assert!(by_label("Hermes").skills.iter().all(|s| s.may_need_hermes_tools));
    assert!(by_label("Claude").skills.iter().all(|s| !s.may_need_hermes_tools));
    let alpha = &by_label("Claude").skills[0];
    assert!(alpha.linkable);
    assert_eq!(alpha.import_status, LocalSkillImportStatus::New);
    assert_eq!(alpha.source_tool, "claude");

    assert!(scan.missing.is_empty());
    assert!(names(&w).await.is_empty(), "scanning must not import");
}

#[tokio::test]
async fn link_import_records_source_and_delivery_resolves_to_the_live_dir() {
    let w = world().await;
    populate(&w.home);
    let src = w.home.join(".codex/skills/beta");
    let out = import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &[r("codex", &src)])
        .await
        .unwrap();
    assert!(out.failed.is_empty(), "{:?}", out.failed);
    assert_eq!(out.imported.len(), 1);
    assert_eq!(out.imported[0].name, "beta");

    let row = w.repo.find_by_name_for_user(USER, "beta").await.unwrap().unwrap();
    assert_eq!(row.link_source_tool.as_deref(), Some("codex"));
    assert_eq!(Path::new(&row.path), src);
    assert!(row.enabled_for_all, "imported skills are on for every chat by default");
    // Nothing was copied into Uriel's own skills dir.
    assert!(!w.paths.user_skills_dir.join("beta").exists());

    let resolved = materialize_skills_for_agent_with_repo_for_user(&w.paths, &w.repo, USER, "conv-1", &["beta".into()])
        .await
        .unwrap();
    assert_eq!(resolved.len(), 1);
    assert_eq!(
        resolved[0].source_path, src,
        "delivery resolves to the LIVE source directory"
    );

    // An edit in the original tool shows up through the resolved path.
    write_skill(&src, "beta", "edited in codex");
    let again = materialize_skills_for_agent_with_repo_for_user(&w.paths, &w.repo, USER, "conv-1", &["beta".into()])
        .await
        .unwrap();
    let body = fs::read_to_string(again[0].source_path.join("SKILL.md")).unwrap();
    assert!(body.contains("edited in codex"));
}

#[tokio::test]
async fn a_missing_source_is_flagged_skipped_and_never_deleted() {
    let w = world().await;
    populate(&w.home);
    let src = w.home.join(".claude/skills/alpha");
    import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &[r("claude", &src)])
        .await
        .unwrap();
    assert_eq!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap(), ["alpha"]);

    fs::remove_dir_all(&src).unwrap();

    // Skipped at delivery.
    let resolved = materialize_skills_for_agent_with_repo_for_user(&w.paths, &w.repo, USER, "c", &["alpha".into()])
        .await
        .unwrap();
    assert!(resolved.is_empty());
    assert!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap().is_empty());
    assert!(
        list_available_skills_with_repo_for_user(&w.paths, &w.repo, USER)
            .await
            .unwrap()
            .is_empty(),
        "the agent-facing catalog leaves it out"
    );

    // Visible and flagged in the dashboard; still in the library.
    let managed = list_skills_for_management_with_repo_for_user(&w.paths, &w.repo, USER)
        .await
        .unwrap();
    assert_eq!(managed.len(), 1);
    assert!(managed[0].link.as_ref().unwrap().missing);
    assert!(w.repo.find_by_name_for_user(USER, "alpha").await.unwrap().is_some());

    // The scan lists it as missing.
    let scan = onboarding_scan_for_user(&w.paths, &w.repo, USER, &w.home)
        .await
        .unwrap();
    assert_eq!(scan.missing.len(), 1);
    assert_eq!(scan.missing[0].name, "alpha");
    assert_eq!(scan.missing[0].source_tool, "claude");

    // Coming back un-misses it with no re-import.
    write_skill(&src, "alpha", "back");
    assert_eq!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap(), ["alpha"]);
}

#[tokio::test]
async fn byte_identical_skills_from_several_sources_become_one_entry() {
    let w = world().await;
    // The same skill in Claude, the agents folder and two Hermes places.
    for dir in [
        ".claude/skills/stripe-best",
        ".agents/skills/stripe-best",
        ".hermes/skills/dev/stripe-best",
        ".hermes/profiles/atlas/skills/stripe-best",
    ] {
        write_skill(&w.home.join(dir), "stripe-best", "identical");
    }
    let reqs: Vec<_> = [
        ("claude", ".claude/skills/stripe-best"),
        ("agents", ".agents/skills/stripe-best"),
        ("hermes", ".hermes/skills/dev/stripe-best"),
        ("hermes", ".hermes/profiles/atlas/skills/stripe-best"),
    ]
    .into_iter()
    .map(|(t, p)| r(t, &w.home.join(p)))
    .collect();
    let out = import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &reqs)
        .await
        .unwrap();
    assert_eq!(out.imported.len(), 1);
    assert_eq!(out.imported[0].name, "stripe-best");
    assert_eq!(out.imported[0].sources.len(), 4);
    assert_eq!(names(&w).await, ["stripe-best"]);

    let items = list_skills_for_management_with_repo_for_user(&w.paths, &w.repo, USER)
        .await
        .unwrap();
    let link = items[0].link.as_ref().unwrap();
    assert_eq!(link.source_tool, "claude", "the first source is primary");
    assert_eq!(link.sources.len(), 4);

    // Importing again changes nothing.
    let again = import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &reqs)
        .await
        .unwrap();
    assert_eq!(again.imported.len(), 1);
    assert_eq!(names(&w).await, ["stripe-best"]);
    let row = w
        .repo
        .find_by_name_for_user(USER, "stripe-best")
        .await
        .unwrap()
        .unwrap();
    assert_eq!(aionui_extension::skill_local_import::row_link_sources(&row).len(), 4);
}

#[tokio::test]
async fn different_skills_with_the_same_name_are_both_kept() {
    let w = world().await;
    write_skill(&w.home.join(".claude/skills/pdf"), "pdf", "claude flavour");
    write_skill(&w.home.join(".hermes/skills/productivity/pdf"), "pdf", "hermes flavour");
    write_skill(&w.home.join(".codex/skills/pdf"), "pdf", "codex flavour");
    let reqs = [
        r("claude", &w.home.join(".claude/skills/pdf")),
        r("hermes", &w.home.join(".hermes/skills/productivity/pdf")),
        r("codex", &w.home.join(".codex/skills/pdf")),
    ];

    // The scan previews the same names the import will use.
    let scan = onboarding_scan_for_user(&w.paths, &w.repo, USER, &w.home)
        .await
        .unwrap();
    let status = |label: &str| {
        let s = &scan.sources.iter().find(|s| s.label == label).unwrap().skills[0];
        (s.import_status, s.import_as.clone())
    };
    assert_eq!(status("Claude"), (LocalSkillImportStatus::New, "pdf".into()));
    assert_eq!(status("Codex"), (LocalSkillImportStatus::Conflict, "pdf-codex".into()));
    assert_eq!(
        status("Hermes"),
        (LocalSkillImportStatus::Conflict, "pdf-hermes".into())
    );

    let out = import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &reqs)
        .await
        .unwrap();
    assert!(out.failed.is_empty());
    assert_eq!(names(&w).await, ["pdf", "pdf-codex", "pdf-hermes"]);
    assert_eq!(out.imported.iter().filter(|i| i.renamed).count(), 2);

    // Each delivers its own directory.
    let resolved = materialize_skills_for_agent_with_repo_for_user(
        &w.paths,
        &w.repo,
        USER,
        "c",
        &["pdf".into(), "pdf-hermes".into()],
    )
    .await
    .unwrap();
    assert_eq!(resolved[0].source_path, w.home.join(".claude/skills/pdf"));
    assert_eq!(resolved[1].source_path, w.home.join(".hermes/skills/productivity/pdf"));
}

#[tokio::test]
async fn a_name_used_by_a_copied_or_builtin_skill_is_not_shadowed() {
    let w = world().await;
    write_skill(&w.paths.builtin_skills_dir.join("auto-inject/cron"), "cron", "builtin");
    aionui_extension::sync_builtin_skill_catalog_into_repo(&w.paths, &w.repo)
        .await
        .unwrap();
    w.repo
        .upsert_for_user(
            USER,
            UpsertSkillParams {
                name: "notes",
                description: None,
                path: "/data/skills/notes",
                source: "user",
                enabled: true,
            },
        )
        .await
        .unwrap();
    write_skill(&w.home.join(".hermes/skills/cron"), "cron", "hermes cron");
    write_skill(&w.home.join(".claude/skills/notes"), "notes", "claude notes");
    let out = import_local_skills_for_user(
        &w.paths,
        &w.repo,
        USER,
        &w.home,
        &[
            r("hermes", &w.home.join(".hermes/skills/cron")),
            r("claude", &w.home.join(".claude/skills/notes")),
        ],
    )
    .await
    .unwrap();
    let got: Vec<_> = out.imported.iter().map(|i| i.name.clone()).collect();
    assert_eq!(got, ["cron-hermes", "notes-claude"]);
    // The builtin still resolves to the builtin.
    let resolved = materialize_skills_for_agent_with_repo_for_user(&w.paths, &w.repo, USER, "c", &["cron".into()])
        .await
        .unwrap();
    assert!(resolved[0].source_path.starts_with(&w.paths.builtin_skills_dir));
}

#[cfg(unix)]
#[tokio::test]
async fn symlinks_that_escape_home_and_paths_in_uriels_data_are_refused() {
    let w = world().await;
    let outside = w.home.parent().unwrap().join("outside/evil");
    write_skill(&outside, "evil", "outside home");
    fs::create_dir_all(w.home.join(".claude/skills")).unwrap();
    std::os::unix::fs::symlink(&outside, w.home.join(".claude/skills/evil")).unwrap();
    // A skill inside Uriel's own data dir, reached through a link in a tool folder.
    write_skill(&w.paths.data_dir.join("skills/mine"), "mine", "uriel's own");
    std::os::unix::fs::symlink(w.paths.data_dir.join("skills/mine"), w.home.join(".claude/skills/mine")).unwrap();
    // Reserved name.
    write_skill(&w.home.join(".claude/skills/aion-x"), "aion-x", "reserved");
    // Not under any source root, and a traversal attempt.
    write_skill(&w.home.join("Documents/stray"), "stray", "stray");
    write_skill(&w.home.join(".claude/skills/ok"), "ok", "fine");

    let reqs = [
        r("claude", &w.home.join(".claude/skills/evil")),
        r("claude", &w.home.join(".claude/skills/mine")),
        r("claude", &w.home.join(".claude/skills/aion-x")),
        r("claude", &w.home.join("Documents/stray")),
        r("claude", &w.home.join(".claude/skills/../../Documents/stray")),
        r("nope", &w.home.join(".claude/skills/ok")),
        r("codex", &w.home.join(".claude/skills/ok")),
        r("claude", &w.home.join(".claude/skills/ok")),
    ];
    let out = import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &reqs)
        .await
        .unwrap();
    let code = |i: usize| out.failed[i].code.as_str();
    assert_eq!(out.failed.len(), 7, "{:?}", out.failed);
    assert_eq!(code(0), "not_linkable");
    assert!(out.failed[0].message.contains("outside_home"));
    assert_eq!(code(1), "not_linkable");
    assert!(out.failed[1].message.contains("in_uriel_data"));
    assert_eq!(code(2), "reserved_name");
    assert_eq!(code(3), "unknown_source");
    assert_eq!(code(4), "unknown_source");
    assert_eq!(code(5), "unknown_source");
    assert_eq!(code(6), "unknown_source");
    assert_eq!(names(&w).await, ["ok"], "only the good one landed");

    // The scan shows the refused ones as not linkable, with the reason.
    let scan = onboarding_scan_for_user(&w.paths, &w.repo, USER, &w.home)
        .await
        .unwrap();
    let claude = scan.sources.iter().find(|s| s.label == "Claude").unwrap();
    let evil = claude.skills.iter().find(|s| s.name == "evil").unwrap();
    assert!(!evil.linkable);
    assert_eq!(evil.unlinkable_reason.as_deref(), Some("outside_home"));
}

#[tokio::test]
async fn each_skill_keeps_an_on_off_switch_that_delivery_honours() {
    let w = world().await;
    populate(&w.home);
    import_local_skills_for_user(
        &w.paths,
        &w.repo,
        USER,
        &w.home,
        &[
            r("claude", &w.home.join(".claude/skills/alpha")),
            r("codex", &w.home.join(".codex/skills/beta")),
        ],
    )
    .await
    .unwrap();
    assert_eq!(
        always_on_skill_names_for_user(&w.repo, USER).await.unwrap(),
        ["alpha", "beta"]
    );

    set_skill_enabled_for_all_for_user(&w.repo, USER, "alpha", false)
        .await
        .unwrap();
    assert_eq!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap(), ["beta"]);
    let items = list_skills_for_management_with_repo_for_user(&w.paths, &w.repo, USER)
        .await
        .unwrap();
    assert!(!items.iter().find(|i| i.name == "alpha").unwrap().enabled_for_all);
    assert!(items.iter().find(|i| i.name == "beta").unwrap().enabled_for_all);

    // Re-importing keeps the user's choice.
    import_local_skills_for_user(
        &w.paths,
        &w.repo,
        USER,
        &w.home,
        &[r("claude", &w.home.join(".claude/skills/alpha"))],
    )
    .await
    .unwrap();
    assert_eq!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap(), ["beta"]);

    set_skill_enabled_for_all_for_user(&w.repo, USER, "alpha", true)
        .await
        .unwrap();
    assert_eq!(
        always_on_skill_names_for_user(&w.repo, USER).await.unwrap(),
        ["alpha", "beta"]
    );
    assert!(
        set_skill_enabled_for_all_for_user(&w.repo, USER, "ghost", true)
            .await
            .is_err()
    );
}

#[tokio::test]
async fn removing_a_linked_skill_never_touches_the_source() {
    let w = world().await;
    populate(&w.home);
    let src = w.home.join(".claude/skills/alpha");
    import_local_skills_for_user(&w.paths, &w.repo, USER, &w.home, &[r("claude", &src)])
        .await
        .unwrap();
    delete_skill_with_repo_for_user(&w.paths, &w.repo, USER, "alpha")
        .await
        .unwrap();
    assert!(src.join("SKILL.md").is_file(), "the original tool's skill is untouched");
    assert!(names(&w).await.is_empty());
    assert!(always_on_skill_names_for_user(&w.repo, USER).await.unwrap().is_empty());
}

#[tokio::test]
async fn another_users_library_is_not_affected() {
    let w = world().await;
    populate(&w.home);
    import_local_skills_for_user(
        &w.paths,
        &w.repo,
        USER,
        &w.home,
        &[r("claude", &w.home.join(".claude/skills/alpha"))],
    )
    .await
    .unwrap();
    assert!(
        always_on_skill_names_for_user(&w.repo, "someone_else")
            .await
            .unwrap()
            .is_empty()
    );
}
