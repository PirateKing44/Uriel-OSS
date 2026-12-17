use std::path::{Path, PathBuf};

use tempfile::TempDir;

use super::WorktreeManager;
use super::seed::seed_worktree;
use super::tests::{commit_all, init_repository};

/// A repository shaped like a Node project: a committed lockfile, ignored
/// dependencies, an ignored env file and ignored build output.
fn node_project(root: &Path) {
    let repository = init_repository(root);
    std::fs::write(
        root.join(".gitignore"),
        "node_modules/\n.env*\ndist/\nconfig/secrets.json\n",
    )
    .unwrap();
    std::fs::write(root.join("package.json"), "{\"name\":\"app\"}\n").unwrap();
    std::fs::write(root.join("package-lock.json"), "{\"lockfileVersion\":3}\n").unwrap();
    std::fs::create_dir_all(root.join("config")).unwrap();
    std::fs::write(root.join("config/app.json"), "{}\n").unwrap();
    commit_all(&repository, "node project");
    std::fs::create_dir_all(root.join("node_modules/left-pad/lib")).unwrap();
    std::fs::write(root.join("node_modules/left-pad/lib/index.js"), "module.exports = 1;\n").unwrap();
    std::fs::write(root.join(".env.local"), "API_KEY=local\n").unwrap();
    std::fs::write(root.join("config/secrets.json"), "{\"token\":\"x\"}\n").unwrap();
    std::fs::create_dir_all(root.join("dist")).unwrap();
    std::fs::write(root.join("dist/bundle.js"), "built\n").unwrap();
}

async fn allocate(source: &Path, storage: &Path) -> PathBuf {
    WorktreeManager::new(storage.join("worktrees"))
        .allocate_conversation(source.to_path_buf(), "project-1".into(), "chat-1".into())
        .await
        .unwrap()
        .worktree_path
}

#[tokio::test]
async fn new_worktree_gets_env_files_but_not_build_output() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());

    let worktree = allocate(source.path(), storage.path()).await;

    assert_eq!(
        std::fs::read_to_string(worktree.join(".env.local")).unwrap(),
        "API_KEY=local\n"
    );
    // Without a .worktreeinclude only .env* files are copied.
    assert!(!worktree.join("config/secrets.json").exists());
    assert!(!worktree.join("dist").exists());
}

#[cfg(target_os = "macos")]
#[tokio::test]
async fn new_worktree_gets_an_independent_clone_of_matching_dependencies() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());

    let worktree = allocate(source.path(), storage.path()).await;

    let cloned = worktree.join("node_modules/left-pad/lib/index.js");
    assert_eq!(std::fs::read_to_string(&cloned).unwrap(), "module.exports = 1;\n");
    assert!(
        !std::fs::symlink_metadata(worktree.join("node_modules"))
            .unwrap()
            .file_type()
            .is_symlink(),
        "dependencies must be a real folder, not a link to the main checkout"
    );
    // Changing the clone leaves the main checkout untouched.
    std::fs::write(&cloned, "changed\n").unwrap();
    assert_eq!(
        std::fs::read_to_string(source.path().join("node_modules/left-pad/lib/index.js")).unwrap(),
        "module.exports = 1;\n"
    );
}

#[tokio::test]
async fn dependencies_are_left_to_the_agent_when_the_lockfile_differs() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());
    let worktree = allocate(source.path(), storage.path()).await;
    let _ = std::fs::remove_dir_all(worktree.join("node_modules"));
    std::fs::write(
        worktree.join("package-lock.json"),
        "{\"lockfileVersion\":3,\"changed\":true}\n",
    )
    .unwrap();

    let report = seed_worktree(source.path(), &worktree);

    assert!(report.cloned.is_empty());
    assert_eq!(
        report.skipped,
        vec![(PathBuf::from("node_modules"), "lockfile differs")]
    );
    assert!(!worktree.join("node_modules").exists());
}

#[tokio::test]
async fn dependencies_without_a_lockfile_are_not_cloned() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());
    let repository = git2::Repository::open(source.path()).unwrap();
    std::fs::remove_file(source.path().join("package-lock.json")).unwrap();
    commit_all(&repository, "drop lockfile");
    let worktree = allocate(source.path(), storage.path()).await;

    let report = seed_worktree(source.path(), &worktree);

    assert!(!worktree.join("node_modules").exists());
    assert_eq!(report.skipped, vec![(PathBuf::from("node_modules"), "no lockfile")]);
}

#[tokio::test]
async fn worktreeinclude_replaces_the_env_default() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());
    std::fs::write(source.path().join(".worktreeinclude"), "config/secrets.json\n").unwrap();

    let worktree = allocate(source.path(), storage.path()).await;

    assert!(worktree.join("config/secrets.json").is_file());
    assert!(!worktree.join(".env.local").exists());
}

#[tokio::test]
async fn seeding_never_overwrites_files_already_in_the_worktree() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());
    let worktree = allocate(source.path(), storage.path()).await;
    std::fs::write(worktree.join(".env.local"), "API_KEY=chat\n").unwrap();

    let report = seed_worktree(source.path(), &worktree);

    assert!(report.copied.is_empty());
    assert_eq!(
        std::fs::read_to_string(worktree.join(".env.local")).unwrap(),
        "API_KEY=chat\n"
    );
}

#[tokio::test]
async fn seeded_files_do_not_make_the_worktree_dirty() {
    let source = TempDir::new().unwrap();
    let storage = TempDir::new().unwrap();
    node_project(source.path());
    let manager = WorktreeManager::new(storage.path().join("worktrees"));
    let worktree = manager
        .allocate_conversation(source.path().to_path_buf(), "project-1".into(), "chat-1".into())
        .await
        .unwrap()
        .worktree_path;

    let state = manager.inspect(worktree).await.unwrap();

    assert!(!state.dirty, "ignored seeded files must not block parking");
}
