//! In-process Git mechanics. Services must authorize/lock both participants and
//! persist a prepared receipt before applying a prepared commit. No HTTP route
//! may call these mechanics directly.
use std::path::PathBuf;

use git2::{DiffOptions, Oid, Repository, RepositoryState, Signature, StatusOptions, build::CheckoutBuilder};

use super::changes::describe_diff;
use super::{WorktreeError, WorktreeManager};

#[derive(Debug, Clone)]
pub struct IntegrationTarget {
    pub repository_root: PathBuf,
    pub path: PathBuf,
    pub branch_ref: String,
}

#[derive(Debug, Clone)]
pub struct IntegrationReview {
    pub source_head: String,
    pub target_head: String,
    pub already_integrated: bool,
    pub conflicts: Vec<String>,
    pub files: Vec<String>,
    pub patch: String,
    pub patch_truncated: bool,
}

#[derive(Debug, Clone)]
pub struct PreparedIntegration {
    pub source_head: String,
    pub target_head: String,
    pub result_head: String,
}

impl WorktreeManager {
    pub async fn review_integration(
        &self,
        source: IntegrationTarget,
        target: IntegrationTarget,
    ) -> Result<IntegrationReview, WorktreeError> {
        tokio::task::spawn_blocking(move || review(&source, &target))
            .await
            .map_err(|e| WorktreeError::TaskJoin { message: e.to_string() })?
    }

    /// Writes an unreferenced merge commit only. Neither branch nor checkout is
    /// changed until the service has durably recorded this commit's identity.
    pub async fn prepare_integration(
        &self,
        source: IntegrationTarget,
        target: IntegrationTarget,
        expected_source: String,
        expected_target: String,
    ) -> Result<PreparedIntegration, WorktreeError> {
        tokio::task::spawn_blocking(move || {
            let summary = review(&source, &target)?;
            if summary.source_head != expected_source || summary.target_head != expected_target {
                return Err(WorktreeError::StaleReview);
            }
            if !summary.conflicts.is_empty() {
                return Err(WorktreeError::IntegrationConflict);
            }
            let result_head = if summary.already_integrated {
                summary.target_head.clone()
            } else {
                let repo = open_target(&target)?;
                let ours = repo.find_commit(oid(&summary.target_head)?).map_err(git_error)?;
                let theirs = repo.find_commit(oid(&summary.source_head)?).map_err(git_error)?;
                let mut index = repo.merge_commits(&ours, &theirs, None).map_err(git_error)?;
                let tree_id = index.write_tree_to(&repo).map_err(git_error)?;
                let tree = repo.find_tree(tree_id).map_err(git_error)?;
                let signature = signature(&repo)?;
                repo.commit(
                    None,
                    &signature,
                    &signature,
                    "Integrate reviewed Command Center work",
                    &tree,
                    &[&ours, &theirs],
                )
                .map_err(git_error)?
                .to_string()
            };
            Ok(PreparedIntegration {
                source_head: summary.source_head,
                target_head: summary.target_head,
                result_head,
            })
        })
        .await
        .map_err(|e| WorktreeError::TaskJoin { message: e.to_string() })?
    }

    /// Apply a durably recorded result. Exact replay is a no-op. A crash after
    /// checkout but before ref update is resumable only when index+workdir match
    /// the recorded result exactly; all other dirty states are preserved.
    pub async fn apply_prepared_integration(
        &self,
        target: IntegrationTarget,
        prepared: PreparedIntegration,
    ) -> Result<(), WorktreeError> {
        tokio::task::spawn_blocking(move || apply(&target, &prepared))
            .await
            .map_err(|e| WorktreeError::TaskJoin { message: e.to_string() })?
    }
}

fn review(source: &IntegrationTarget, target: &IntegrationTarget) -> Result<IntegrationReview, WorktreeError> {
    let source_repo = open_target(source)?;
    let target_repo = open_target(target)?;
    let source_common =
        std::fs::canonicalize(source_repo.commondir()).map_err(|e| WorktreeError::io("canonicalize source", e))?;
    let target_common =
        std::fs::canonicalize(target_repo.commondir()).map_err(|e| WorktreeError::io("canonicalize target", e))?;
    if source_common != target_common || source.path == target.path {
        return Err(WorktreeError::OwnershipMismatch);
    }
    ensure_clean(&source_repo)?;
    ensure_clean(&target_repo)?;
    let source_commit = source_repo.head().and_then(|h| h.peel_to_commit()).map_err(git_error)?;
    let target_commit = target_repo.head().and_then(|h| h.peel_to_commit()).map_err(git_error)?;
    let already_integrated = source_commit.id() == target_commit.id()
        || target_repo
            .graph_descendant_of(target_commit.id(), source_commit.id())
            .map_err(git_error)?;
    let base = target_repo
        .merge_base(source_commit.id(), target_commit.id())
        .map_err(git_error)?;
    let base_tree = target_repo
        .find_commit(base)
        .and_then(|c| c.tree())
        .map_err(git_error)?;
    let source_tree = source_commit.tree().map_err(git_error)?;
    let mut diff_options = DiffOptions::new();
    diff_options.max_size(1024 * 1024);
    let diff = target_repo
        .diff_tree_to_tree(Some(&base_tree), Some(&source_tree), Some(&mut diff_options))
        .map_err(git_error)?;
    let (files, patch, patch_truncated) = describe_diff(&diff)?;
    let merged = target_repo
        .merge_commits(&target_commit, &source_commit, None)
        .map_err(git_error)?;
    let mut conflicts = Vec::new();
    if merged.has_conflicts() {
        for entry in merged.conflicts().map_err(git_error)? {
            let entry = entry.map_err(git_error)?;
            if let Some(e) = entry.our.or(entry.their).or(entry.ancestor) {
                conflicts.push(String::from_utf8_lossy(&e.path).into_owned());
            }
        }
    }
    Ok(IntegrationReview {
        source_head: source_commit.id().to_string(),
        target_head: target_commit.id().to_string(),
        already_integrated,
        conflicts,
        files,
        patch,
        patch_truncated,
    })
}

fn apply(target: &IntegrationTarget, prepared: &PreparedIntegration) -> Result<(), WorktreeError> {
    let repo = open_target(target)?;
    let expected = oid(&prepared.target_head)?;
    let result = oid(&prepared.result_head)?;
    let mut transaction = repo.transaction().map_err(git_error)?;
    transaction.lock_ref(&target.branch_ref).map_err(git_error)?;
    let head = repo.head().and_then(|h| h.peel_to_commit()).map_err(git_error)?;
    if head.id() == result {
        return Ok(());
    }
    if head.id() != expected {
        return Err(WorktreeError::StaleReview);
    }
    let result_commit = repo.find_commit(result).map_err(git_error)?;
    // A persisted result cannot smuggle a reset or unrelated history change.
    if result_commit.parent_id(0).ok() != Some(expected)
        || result_commit.parent_id(1).ok() != Some(oid(&prepared.source_head)?)
    {
        return Err(WorktreeError::OwnershipMismatch);
    }
    let mut index = repo.index().map_err(git_error)?;
    let index_matches_result =
        !index.has_conflicts() && index.write_tree().map_err(git_error)? == result_commit.tree_id();
    if index_matches_result {
        let mut options = git2::DiffOptions::new();
        options.include_untracked(true).recurse_untracked_dirs(true);
        let diff = repo
            .diff_index_to_workdir(Some(&index), Some(&mut options))
            .map_err(git_error)?;
        if diff.deltas().len() != 0 {
            return Err(WorktreeError::UncommittedChanges);
        }
    } else {
        ensure_clean(&repo)?;
        let mut options = CheckoutBuilder::new();
        // libgit2 otherwise overwrites ignored files even in safe mode.
        options.safe().overwrite_ignored(false);
        repo.checkout_tree(result_commit.as_object(), Some(&mut options))
            .map_err(git_error)?;
    }
    transaction
        .set_target(
            &target.branch_ref,
            result,
            Some(&signature(&repo)?),
            "Command Center reviewed integration",
        )
        .map_err(git_error)?;
    transaction.commit().map_err(git_error)?;
    Ok(())
}

fn open_target(target: &IntegrationTarget) -> Result<Repository, WorktreeError> {
    let repo = Repository::open(&target.path).map_err(git_error)?;
    let root = Repository::open(&target.repository_root).map_err(git_error)?;
    let actual =
        std::fs::canonicalize(repo.commondir()).map_err(|e| WorktreeError::io("canonicalize Git directory", e))?;
    let expected =
        std::fs::canonicalize(root.commondir()).map_err(|e| WorktreeError::io("canonicalize Git directory", e))?;
    let path = std::fs::canonicalize(&target.path).map_err(|e| WorktreeError::io("canonicalize target", e))?;
    let workdir = repo.workdir().and_then(|p| std::fs::canonicalize(p).ok());
    if actual != expected
        || workdir.as_ref() != Some(&path)
        || repo
            .head()
            .ok()
            .and_then(|h| h.name().ok().map(str::to_owned))
            .as_deref()
            != Some(&target.branch_ref)
    {
        return Err(WorktreeError::OwnershipMismatch);
    }
    if repo.state() != RepositoryState::Clean {
        return Err(WorktreeError::IntegrationBusy);
    }
    Ok(repo)
}

fn ensure_clean(repo: &Repository) -> Result<(), WorktreeError> {
    let mut options = StatusOptions::new();
    options.include_untracked(true).recurse_untracked_dirs(true);
    if !repo.statuses(Some(&mut options)).map_err(git_error)?.is_empty() {
        return Err(WorktreeError::UncommittedChanges);
    }
    Ok(())
}
fn oid(value: &str) -> Result<Oid, WorktreeError> {
    Oid::from_str(value).map_err(git_error)
}
fn git_error(error: git2::Error) -> WorktreeError {
    WorktreeError::git("reviewed integration", error)
}
fn signature(repo: &Repository) -> Result<Signature<'_>, WorktreeError> {
    repo.signature()
        .or_else(|_| Signature::now("Uriel", "local@command-center"))
        .map_err(git_error)
}
