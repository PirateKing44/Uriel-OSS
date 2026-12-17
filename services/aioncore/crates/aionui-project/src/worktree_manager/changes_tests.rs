use std::path::Path;

use aionui_db::init_database_memory;
use git2::Repository;
use tempfile::TempDir;

use super::lifecycle_tests::{bind_conversation, service};
use super::tests::{commit_all, init_repository};
use super::{WorktreeAllocation, WorktreeError, WorktreeManager};

async fn fixture() -> (TempDir, WorktreeManager, WorktreeAllocation) {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let manager = WorktreeManager::new(root.path().join("worktrees"));
    let allocation = manager
        .allocate_conversation(root.path().join("repo"), "project".into(), "chat".into())
        .await
        .unwrap();
    (root, manager, allocation)
}

#[tokio::test]
async fn changes_show_committed_staged_unstaged_and_untracked_work_without_mutation() {
    let (_root, manager, allocation) = fixture().await;
    let repo = Repository::open(&allocation.worktree_path).unwrap();
    std::fs::write(allocation.worktree_path.join("committed.txt"), "committed output\n").unwrap();
    commit_all(&repo, "committed feature");
    std::fs::write(allocation.worktree_path.join("staged.txt"), "staged output\n").unwrap();
    let mut index = repo.index().unwrap();
    index.add_path(Path::new("staged.txt")).unwrap();
    index.write().unwrap();
    std::fs::write(allocation.worktree_path.join("README.md"), "unstaged output\n").unwrap();
    std::fs::write(allocation.worktree_path.join("untracked.txt"), "untracked output\n").unwrap();
    let index_before = std::fs::read(repo.path().join("index")).unwrap();
    let head_before = repo.head().unwrap().target().unwrap().to_string();
    let mut changes = manager.changes(allocation.clone()).await.unwrap();
    // libgit2's file ordering follows repository ignore-case settings; the
    // contract is complete membership, independent of the host's filesystem.
    changes.files.sort();
    assert!(changes.dirty);
    assert_eq!(
        changes.files,
        ["README.md", "committed.txt", "staged.txt", "untracked.txt"]
    );
    for text in [
        "+committed output",
        "+staged output",
        "+unstaged output",
        "+untracked output",
    ] {
        assert!(changes.patch.contains(text), "missing {text}");
    }
    assert_eq!(changes.head_commit, head_before);
    assert_eq!(std::fs::read(repo.path().join("index")).unwrap(), index_before);
    assert_eq!(
        std::fs::read_to_string(allocation.repository_root.join("README.md")).unwrap(),
        "baseline\n"
    );
}

#[tokio::test]
async fn clean_checkout_still_shows_committed_changes_from_original_base() {
    let (_root, manager, allocation) = fixture().await;
    std::fs::write(allocation.worktree_path.join("feature.txt"), "feature\n").unwrap();
    commit_all(&Repository::open(&allocation.worktree_path).unwrap(), "feature");
    let changes = manager.changes(allocation.clone()).await.unwrap();
    assert!(!changes.dirty);
    assert_eq!(changes.base_commit, allocation.base_commit);
    assert!(changes.patch.contains("+feature"));
}

#[tokio::test]
async fn binary_and_oversized_files_remain_listed_without_exposing_binary_content() {
    let (_root, manager, allocation) = fixture().await;
    std::fs::write(allocation.worktree_path.join("binary.dat"), b"\0binary payload\0").unwrap();
    std::fs::write(
        allocation.worktree_path.join("large.txt"),
        "large payload\n".repeat(100_000),
    )
    .unwrap();
    let changes = manager.changes(allocation).await.unwrap();
    assert_eq!(changes.files, ["binary.dat", "large.txt"]);
    assert!(changes.patch.contains("Binary files"));
    assert!(!changes.patch.contains("payload"));
}

#[tokio::test]
async fn long_text_diff_is_bounded_and_explicitly_marked_truncated() {
    let (_root, manager, allocation) = fixture().await;
    std::fs::write(
        allocation.worktree_path.join("long.txt"),
        "reviewed line\n".repeat(60_000),
    )
    .unwrap();
    let changes = manager.changes(allocation).await.unwrap();
    assert!(changes.patch_truncated);
    assert!(changes.patch.len() <= 512 * 1024);
    assert_eq!(changes.files, ["long.txt"]);
}

#[tokio::test]
async fn changes_do_not_read_another_users_or_projects_worktree() {
    let root = TempDir::new().unwrap();
    init_repository(&root.path().join("repo"));
    let db = init_database_memory().await.unwrap();
    let (_, service, project) = service(&db, &root).await;
    let allocation = service
        .allocate_conversation_worktree(
            "system_default_user",
            root.path().join("repo"),
            project.clone(),
            "chat".into(),
        )
        .await
        .unwrap();
    bind_conversation(&db, &allocation).await;
    for (user, project) in [
        ("foreign", project.as_str()),
        ("system_default_user", "foreign-project"),
    ] {
        assert!(matches!(
            service.worktree_changes(user, project, "chat", None).await,
            Err(WorktreeError::OwnershipMismatch)
        ));
    }
}
