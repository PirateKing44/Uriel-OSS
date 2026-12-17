//! Remove and rebuild a conversation's linked worktree folder.
//!
//! Parking frees the disk a worktree uses (checked-out files, cloned
//! dependencies, build output) while its branch keeps every commit, so the
//! worktree can be rebuilt later at the same path. Only a clean worktree is
//! parked: uncommitted or conflicted work, and ignored files the main checkout
//! cannot reproduce, always stay on disk.

use std::path::Path;

use git2::{BranchType, ErrorCode, Repository, WorktreeAddOptions, WorktreeLockStatus, WorktreePruneOptions};
use tracing::{info, warn};

use super::WorktreeManager;
use super::manager::{canonical_repository_root, inspect_blocking, open_repository_root, validate_existing_worktree};
use super::seed::{ignored_entries, seed_worktree};
use super::types::{WorktreeAllocation, WorktreeError};

/// Result of trying to park a worktree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ParkOutcome {
    /// The folder is gone; the branch still points at `head_commit`.
    Parked { head_commit: String },
    /// The folder holds uncommitted or conflicted work and was kept.
    KeptUncommitted,
    /// The worktree is on a branch other than its recorded one (the agent
    /// switched branches). Rebuilding would check out the recorded branch
    /// instead, so the folder was kept.
    KeptOffBranch,
}

/// Result of releasing a deleted conversation's worktree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReleaseOutcome {
    /// The folder is gone. `branch_kept` is true when the branch has commits
    /// its base does not, so the work stays reachable.
    Released { head_commit: String, branch_kept: bool },
    /// The folder holds uncommitted or conflicted work and was kept.
    KeptUncommitted,
}

impl WorktreeManager {
    /// Remove a clean worktree's folder and Git registration, keeping its branch.
    pub async fn park(&self, allocation: WorktreeAllocation) -> Result<ParkOutcome, WorktreeError> {
        let storage_root = self.storage_root().to_path_buf();
        tokio::task::spawn_blocking(move || park_blocking(&storage_root, &allocation))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    /// Park a deleted conversation's worktree, then delete its branch unless
    /// the branch holds commits that are not in its base.
    pub async fn release(&self, allocation: WorktreeAllocation) -> Result<ReleaseOutcome, WorktreeError> {
        let storage_root = self.storage_root().to_path_buf();
        tokio::task::spawn_blocking(move || release_blocking(&storage_root, &allocation))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    /// Rebuild a parked worktree at its recorded path from its branch. When the
    /// branch was removed outside Uriel it is recreated at `head_commit`.
    pub async fn restore(
        &self,
        allocation: WorktreeAllocation,
        head_commit: Option<String>,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        tokio::task::spawn_blocking(move || restore_blocking(&allocation, head_commit.as_deref()))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }
}

fn verified_repository(allocation: &WorktreeAllocation) -> Result<Repository, WorktreeError> {
    let repository_root = canonical_repository_root(&allocation.repository_root)?;
    open_repository_root(&repository_root)
}

fn validate(repository: &Repository, allocation: &WorktreeAllocation) -> Result<WorktreeAllocation, WorktreeError> {
    validate_existing_worktree(
        repository,
        &allocation.repository_root,
        &allocation.worktree_path,
        &allocation.worktree_name,
        &allocation.branch_name,
        &allocation.project_id,
        &allocation.conversation_id,
        &allocation.base_ref,
        &allocation.base_commit,
    )
}

fn park_blocking(storage_root: &Path, allocation: &WorktreeAllocation) -> Result<ParkOutcome, WorktreeError> {
    let repository = verified_repository(allocation)?;
    // Identity first: the folder about to be deleted must be this
    // conversation's registered worktree. Its branch is checked below.
    let verified = validate(&repository, allocation)?;
    let storage_root =
        std::fs::canonicalize(storage_root).map_err(|error| WorktreeError::io("canonicalize storage root", error))?;
    if !verified.worktree_path.starts_with(&storage_root) || verified.worktree_path == storage_root {
        return Err(WorktreeError::TargetOccupied {
            path: verified.worktree_path,
        });
    }

    let state = inspect_blocking(&verified.worktree_path)?;
    if state.dirty || state.conflicted {
        return Ok(ParkOutcome::KeptUncommitted);
    }
    if state.branch_name.as_deref() != Some(allocation.branch_name.as_str()) {
        return Ok(ParkOutcome::KeptOffBranch);
    }

    // Gitignored files are invisible to `inspect_blocking`. Parking deletes the
    // folder, and a restore only re-seeds `.env*` from the main checkout, so
    // any ignored file the main checkout cannot reproduce byte for byte is
    // unsaved work: keep the folder.
    if has_unrecoverable_ignored_files(&allocation.repository_root, &verified.worktree_path) {
        return Ok(ParkOutcome::KeptUncommitted);
    }

    let worktree = repository
        .find_worktree(&allocation.worktree_name)
        .map_err(|error| WorktreeError::git("find worktree to park", error))?;
    if matches!(worktree.is_locked(), Ok(WorktreeLockStatus::Locked(_))) {
        worktree
            .unlock()
            .map_err(|error| WorktreeError::git("unlock worktree", error))?;
    }
    std::fs::remove_dir_all(&verified.worktree_path).map_err(|error| WorktreeError::io("remove worktree", error))?;
    worktree
        .prune(Some(WorktreePruneOptions::new().valid(true)))
        .map_err(|error| WorktreeError::git("prune worktree registration", error))?;

    info!(
        conversation_id = %allocation.conversation_id,
        branch = %allocation.branch_name,
        "parked conversation worktree"
    );
    Ok(ParkOutcome::Parked {
        head_commit: state.head_commit,
    })
}

/// Editor and OS litter that is never worth keeping a worktree for.
const IGNORABLE_FILES: [&str; 3] = [".DS_Store", "Thumbs.db", "desktop.ini"];

/// Whether the worktree holds an ignored file whose content the main checkout
/// does not have at the same path. Ignored folders (`node_modules`, `target`,
/// `dist`) are rebuildable output and are not inspected. Fails closed: an
/// ignored file that cannot be listed or compared counts as unrecoverable.
fn has_unrecoverable_ignored_files(repository_root: &Path, worktree_path: &Path) -> bool {
    let entries = match ignored_entries(worktree_path) {
        Ok(entries) => entries,
        Err(error) => {
            warn!(error = %error.message(), "could not list ignored files; keeping worktree");
            return true;
        }
    };
    for (relative, is_dir) in entries {
        if is_dir
            || relative
                .file_name()
                .is_some_and(|name| IGNORABLE_FILES.iter().any(|n| name == *n))
        {
            continue;
        }
        let local = worktree_path.join(&relative);
        match std::fs::symlink_metadata(&local) {
            Ok(meta) if meta.is_file() => {}
            Ok(meta) if meta.file_type().is_symlink() => continue,
            Ok(_) => continue,
            Err(_) => return true,
        }
        if !same_file_content(&local, &repository_root.join(&relative)) {
            info!(file = %relative.display(), "ignored file differs from main checkout; not parking");
            return true;
        }
    }
    false
}

fn same_file_content(left: &Path, right: &Path) -> bool {
    let Ok(right_meta) = std::fs::symlink_metadata(right) else {
        return false;
    };
    let Ok(left_meta) = std::fs::symlink_metadata(left) else {
        return false;
    };
    right_meta.is_file()
        && left_meta.len() == right_meta.len()
        && matches!((std::fs::read(left), std::fs::read(right)), (Ok(a), Ok(b)) if a == b)
}

fn release_blocking(storage_root: &Path, allocation: &WorktreeAllocation) -> Result<ReleaseOutcome, WorktreeError> {
    let head_commit = match park_blocking(storage_root, allocation)? {
        ParkOutcome::Parked { head_commit } => head_commit,
        ParkOutcome::KeptUncommitted | ParkOutcome::KeptOffBranch => return Ok(ReleaseOutcome::KeptUncommitted),
    };
    let repository = verified_repository(allocation)?;
    let branch_kept = has_unlanded_commits(&repository, allocation, &head_commit)?;
    if !branch_kept {
        match repository.find_branch(&allocation.branch_name, BranchType::Local) {
            Ok(mut branch) => branch
                .delete()
                .map_err(|error| WorktreeError::git("delete conversation branch", error))?,
            Err(error) if error.code() == ErrorCode::NotFound => {}
            Err(error) => return Err(WorktreeError::git("find conversation branch", error)),
        }
    }
    info!(
        conversation_id = %allocation.conversation_id,
        branch = %allocation.branch_name,
        branch_kept,
        "released deleted conversation's worktree"
    );
    Ok(ReleaseOutcome::Released {
        head_commit,
        branch_kept,
    })
}

/// Whether `head_commit` holds work that neither the recorded base commit nor
/// the base branch's current tip already contains. Unknown counts as yes.
fn has_unlanded_commits(
    repository: &Repository,
    allocation: &WorktreeAllocation,
    head_commit: &str,
) -> Result<bool, WorktreeError> {
    let head = git2::Oid::from_str(head_commit).map_err(|error| WorktreeError::git("parse worktree head", error))?;
    let mut landed_in = Vec::new();
    if let Ok(base) = git2::Oid::from_str(&allocation.base_commit) {
        landed_in.push(base);
    }
    if let Ok(tip) = repository
        .revparse_single(&allocation.base_ref)
        .and_then(|object| object.peel_to_commit())
    {
        landed_in.push(tip.id());
    }
    for target in landed_in {
        if target == head || repository.graph_descendant_of(target, head).unwrap_or(false) {
            return Ok(false);
        }
    }
    Ok(true)
}

fn restore_blocking(
    allocation: &WorktreeAllocation,
    head_commit: Option<&str>,
) -> Result<WorktreeAllocation, WorktreeError> {
    let repository = verified_repository(allocation)?;
    let target = &allocation.worktree_path;
    if target.exists() {
        // Already rebuilt (an earlier attempt or a concurrent caller).
        return validate(&repository, allocation);
    }

    // A registration left behind by an interrupted park would block re-adding
    // the same name. It is only pruned once its folder is confirmed gone.
    if let Ok(stale) = repository.find_worktree(&allocation.worktree_name) {
        stale
            .prune(Some(WorktreePruneOptions::new().locked(true)))
            .map_err(|error| WorktreeError::git("prune stale worktree registration", error))?;
    }

    let branch = match repository.find_branch(&allocation.branch_name, BranchType::Local) {
        Ok(branch) => branch,
        Err(error) if error.code() == ErrorCode::NotFound => {
            let commit_id = head_commit.unwrap_or(&allocation.base_commit);
            warn!(
                conversation_id = %allocation.conversation_id,
                branch = %allocation.branch_name,
                "parked worktree branch is missing; recreating it at the recorded commit"
            );
            let commit = git2::Oid::from_str(commit_id)
                .and_then(|oid| repository.find_commit(oid))
                .map_err(|error| WorktreeError::git("find recorded worktree commit", error))?;
            repository
                .branch(&allocation.branch_name, &commit, false)
                .map_err(|error| WorktreeError::git("recreate conversation branch", error))?
        }
        Err(error) => return Err(WorktreeError::git("find conversation branch", error)),
    };

    if let Some(parent) = target.parent() {
        std::fs::create_dir_all(parent).map_err(|error| WorktreeError::io("create worktree parent", error))?;
    }
    let reference = branch.into_reference();
    let mut options = WorktreeAddOptions::new();
    options.reference(Some(&reference)).lock(true);
    repository
        .worktree(&allocation.worktree_name, target, Some(&options))
        .map_err(|error| WorktreeError::git("rebuild parked worktree", error))?;
    seed_worktree(&allocation.repository_root, target);

    info!(
        conversation_id = %allocation.conversation_id,
        branch = %allocation.branch_name,
        "restored parked conversation worktree"
    );
    validate(&repository, allocation)
}
