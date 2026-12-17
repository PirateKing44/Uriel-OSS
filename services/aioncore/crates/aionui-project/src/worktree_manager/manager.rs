use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    time::Instant,
};

use git2::{BranchType, ErrorCode, IndexAddOption, Repository, Signature, Status, StatusOptions, WorktreeAddOptions};
use tracing::{info, warn};

use super::seed::seed_worktree;
use super::types::{
    CleanupBlocker, CleanupReadiness, WorkspaceRepositoryAllocation, WorktreeAllocation, WorktreeError, WorktreeState,
};

pub(crate) const MAX_MULTI_ROOT_REPOSITORIES: usize = 5;

/// Allocates and inspects Aion-owned linked worktrees.
#[derive(Debug, Clone)]
pub struct WorktreeManager {
    storage_root: PathBuf,
}

impl WorktreeManager {
    pub fn new(storage_root: PathBuf) -> Self {
        Self { storage_root }
    }

    pub fn storage_root(&self) -> &Path {
        &self.storage_root
    }

    /// Allocate one worktree for one coding conversation.
    ///
    /// Existing matching worktrees are returned idempotently. An orphan branch
    /// is preserved and reported instead of being reset or reused implicitly.
    pub async fn allocate_conversation(
        &self,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        let planned = self
            .plan_conversation(repository_root, project_id, conversation_id, None)
            .await?;
        self.allocate_planned(planned).await
    }

    /// Resolve immutable allocation identity without changing Git. The service
    /// persists this intent before calling `allocate_planned`.
    ///
    /// `project_name` makes the folder and branch readable in Git clients and in
    /// Claude Code / Codex (see [`readable_label`]).
    pub async fn plan_conversation(
        &self,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
        project_name: Option<String>,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        let storage_root = self.storage_root.clone();
        tokio::task::spawn_blocking(move || {
            plan_conversation_blocking(
                storage_root,
                repository_root,
                project_id,
                conversation_id,
                None,
                project_name,
            )
        })
        .await
        .map_err(|error| WorktreeError::TaskJoin {
            message: error.to_string(),
        })?
    }

    /// Resolve a worktree identity that lives below a composite workspace.
    pub(crate) async fn plan_collection_conversation(
        &self,
        repository_root: PathBuf,
        project_id: String,
        conversation_id: String,
        repository_key: String,
        project_name: Option<String>,
    ) -> Result<WorktreeAllocation, WorktreeError> {
        let storage_root = self.storage_root.clone();
        tokio::task::spawn_blocking(move || {
            plan_conversation_blocking(
                storage_root,
                repository_root,
                project_id,
                conversation_id,
                Some(repository_key),
                project_name,
            )
        })
        .await
        .map_err(|error| WorktreeError::TaskJoin {
            message: error.to_string(),
        })?
    }

    pub(crate) async fn discover_workspace_repositories(
        &self,
        workspace_root: PathBuf,
    ) -> Result<Vec<(PathBuf, PathBuf)>, WorktreeError> {
        tokio::task::spawn_blocking(move || discover_workspace_repositories_blocking(&workspace_root))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    /// Whether a workspace folder is, or directly contains, a Git repository
    /// that a coding worktree can be cut from.
    pub async fn workspace_has_repository(&self, workspace_root: PathBuf) -> Result<bool, WorktreeError> {
        match self.discover_workspace_repositories(workspace_root).await {
            Ok(repositories) => Ok(!repositories.is_empty()),
            Err(WorktreeError::NotGitRepository { .. }) => Ok(false),
            Err(error) => Err(error),
        }
    }

    /// Turn a plain folder into a Git repository with one commit holding its
    /// current files, so coding worktrees have a base to branch from.
    /// Returns `false` when the folder already is a repository root.
    pub async fn initialize_repository(&self, workspace_root: PathBuf) -> Result<bool, WorktreeError> {
        tokio::task::spawn_blocking(move || initialize_repository_blocking(&workspace_root))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    pub(crate) async fn compose_workspace(
        &self,
        source_root: PathBuf,
        project_id: String,
        conversation_id: String,
        repositories: Vec<WorkspaceRepositoryAllocation>,
    ) -> Result<(PathBuf, Vec<PathBuf>), WorktreeError> {
        let storage_root = self.storage_root.clone();
        tokio::task::spawn_blocking(move || {
            compose_workspace_blocking(storage_root, source_root, project_id, conversation_id, repositories)
        })
        .await
        .map_err(|error| WorktreeError::TaskJoin {
            message: error.to_string(),
        })?
    }

    pub async fn allocate_planned(&self, planned: WorktreeAllocation) -> Result<WorktreeAllocation, WorktreeError> {
        tokio::task::spawn_blocking(move || allocate_planned_blocking(planned))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    /// Read-only validation against Git's registered worktree, its path and the
    /// canonical common repository, not just the existence of a directory. The
    /// checked-out branch may differ from the recorded one.
    pub async fn verify(&self, allocation: WorktreeAllocation) -> Result<WorktreeState, WorktreeError> {
        tokio::task::spawn_blocking(move || {
            let repository = open_repository_root(&allocation.repository_root)?;
            validate_existing_worktree(
                &repository,
                &allocation.repository_root,
                &allocation.worktree_path,
                &allocation.worktree_name,
                &allocation.branch_name,
                &allocation.project_id,
                &allocation.conversation_id,
                &allocation.base_ref,
                &allocation.base_commit,
            )?;
            inspect_blocking(&allocation.worktree_path)
        })
        .await
        .map_err(|error| WorktreeError::TaskJoin {
            message: error.to_string(),
        })?
    }

    pub async fn inspect(&self, worktree_path: PathBuf) -> Result<WorktreeState, WorktreeError> {
        tokio::task::spawn_blocking(move || inspect_blocking(&worktree_path))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }

    /// Decide whether a worktree can be removed without losing work.
    ///
    /// `base_ref` must name the branch the worktree will ultimately land in.
    /// Squash integrations are intentionally not inferred: callers must keep
    /// the worktree until an explicit integration receipt exists.
    pub async fn cleanup_readiness(
        &self,
        repository_root: PathBuf,
        worktree_path: PathBuf,
        base_ref: String,
    ) -> Result<CleanupReadiness, WorktreeError> {
        tokio::task::spawn_blocking(move || cleanup_readiness_blocking(&repository_root, &worktree_path, &base_ref))
            .await
            .map_err(|error| WorktreeError::TaskJoin {
                message: error.to_string(),
            })?
    }
}

fn plan_conversation_blocking(
    storage_root: PathBuf,
    repository_root: PathBuf,
    project_id: String,
    conversation_id: String,
    repository_key: Option<String>,
    project_name: Option<String>,
) -> Result<WorktreeAllocation, WorktreeError> {
    let project_segment = safe_segment("project_id", &project_id)?;
    let conversation_segment = safe_segment("conversation_id", &conversation_id)?;
    let repository_root = canonical_repository_root(&repository_root)?;

    std::fs::create_dir_all(&storage_root).map_err(|error| WorktreeError::io("create storage root", error))?;
    let storage_root =
        std::fs::canonicalize(&storage_root).map_err(|error| WorktreeError::io("canonicalize storage root", error))?;
    let repository = open_repository_root(&repository_root)?;
    ensure_storage_outside_tracked_tree(&repository, &repository_root, &storage_root)?;
    let legacy_branch = format!("aion/chat/{conversation_segment}");
    let legacy_single_path = storage_root.join(&project_segment).join(&conversation_segment);
    // A chat that already owns a legacy worktree or branch keeps that identity:
    // allocation must stay idempotent for it, never mint a second checkout.
    let has_legacy_identity = match repository.find_branch(&legacy_branch, BranchType::Local) {
        Ok(_) => true,
        Err(error) if error.code() == ErrorCode::NotFound => repository_key.is_none() && legacy_single_path.exists(),
        Err(error) => return Err(WorktreeError::git("inspect legacy conversation branch", error)),
    };
    // Without a project context (the bare `allocate_conversation` API) naming
    // stays legacy. With one, prefer the project name and fall back to the
    // repository folder name when the project name is an opaque id.
    let label = match project_name {
        Some(project_name) if !has_legacy_identity => readable_label(&project_name).or_else(|| {
            repository_root
                .file_name()
                .and_then(|name| readable_label(&name.to_string_lossy()))
        }),
        _ => None,
    };

    let (target_path, worktree_name) = match repository_key {
        Some(repository_key) => {
            let repository_segment = safe_segment("repository_key", &repository_key)?;
            (
                storage_root
                    .join(&project_segment)
                    .join(&conversation_segment)
                    .join("repositories")
                    .join(&repository_segment),
                format!("aion-{project_segment}-chat-{conversation_segment}-{repository_segment}"),
            )
        }
        None => (
            match &label {
                Some(label) => storage_root
                    .join(&project_segment)
                    .join(format!("{label}-{conversation_segment}")),
                None => legacy_single_path,
            },
            format!("aion-{project_segment}-chat-{conversation_segment}"),
        ),
    };
    let branch_name = match &label {
        Some(label) => format!("uriel/{label}/{conversation_segment}"),
        None => legacy_branch,
    };

    let (base_ref, base_commit) = source_head(&repository)?;

    Ok(WorktreeAllocation {
        project_id,
        conversation_id,
        repository_root,
        worktree_path: target_path,
        worktree_name,
        branch_name,
        base_ref,
        base_commit,
        reused: false,
    })
}

/// Turn a project or repository name into a short, Git-safe label such as
/// `sample-project` or `example-studio`, so a worktree reads `uriel/sample-project/d1842e6d`
/// instead of `aion/chat/d1842e6d`. Returns `None` for names that would not help
/// a reader: empty after normalization, or an opaque id such as `0a88c3e3`.
pub(crate) fn readable_label(name: &str) -> Option<String> {
    const MAX_LABEL_CHARS: usize = 32;
    let mut label = String::new();
    for character in name.trim().chars() {
        if character.is_ascii_alphanumeric() {
            label.push(character.to_ascii_lowercase());
        } else if !label.is_empty() && !label.ends_with('-') {
            label.push('-');
        }
        if label.len() >= MAX_LABEL_CHARS {
            break;
        }
    }
    let label = label.trim_matches('-').to_owned();
    let opaque_id = label.len() >= 6 && label.chars().all(|c| c.is_ascii_hexdigit() || c == '-');
    (!label.is_empty() && !opaque_id).then_some(label)
}

fn discover_workspace_repositories_blocking(workspace_root: &Path) -> Result<Vec<(PathBuf, PathBuf)>, WorktreeError> {
    let source_root = canonical_repository_root(workspace_root)?;
    if open_repository_root(&source_root).is_ok() {
        return Ok(vec![(PathBuf::from("."), source_root)]);
    }

    let mut pending = vec![source_root.clone()];
    let mut repositories = Vec::new();
    while let Some(directory) = pending.pop() {
        let entries =
            std::fs::read_dir(&directory).map_err(|error| WorktreeError::io("scan workspace repositories", error))?;
        let mut child_directories = Vec::new();
        for entry in entries {
            let entry = entry.map_err(|error| WorktreeError::io("read workspace entry", error))?;
            let file_type = entry
                .file_type()
                .map_err(|error| WorktreeError::io("inspect workspace entry", error))?;
            if !file_type.is_dir() || file_type.is_symlink() {
                continue;
            }
            let name = entry.file_name();
            if matches!(name.to_str(), Some(".git" | "node_modules" | "target" | ".Trash")) {
                continue;
            }
            let path = entry.path();
            if open_repository_root(&path).is_ok() {
                let canonical = std::fs::canonicalize(&path)
                    .map_err(|error| WorktreeError::io("canonicalize nested repository", error))?;
                let relative = canonical
                    .strip_prefix(&source_root)
                    .map_err(|_| WorktreeError::OwnershipMismatch)?
                    .to_path_buf();
                repositories.push((relative, canonical));
                if repositories.len() > MAX_MULTI_ROOT_REPOSITORIES {
                    return Err(WorktreeError::TooManyRepositories {
                        limit: MAX_MULTI_ROOT_REPOSITORIES,
                    });
                }
            } else {
                child_directories.push(path);
            }
        }
        child_directories.sort();
        pending.extend(child_directories.into_iter().rev());
    }
    repositories.sort_by(|left, right| left.0.cmp(&right.0));
    if repositories.is_empty() {
        return Err(WorktreeError::NotGitRepository { path: source_root });
    }
    Ok(repositories)
}

fn compose_workspace_blocking(
    storage_root: PathBuf,
    source_root: PathBuf,
    project_id: String,
    conversation_id: String,
    repositories: Vec<WorkspaceRepositoryAllocation>,
) -> Result<(PathBuf, Vec<PathBuf>), WorktreeError> {
    let source_root = std::fs::canonicalize(source_root)
        .map_err(|error| WorktreeError::io("canonicalize composite workspace source", error))?;
    let workspace_path = storage_root
        .join(safe_segment("project_id", &project_id)?)
        .join(safe_segment("conversation_id", &conversation_id)?)
        .join("workspace");
    std::fs::create_dir_all(&workspace_path).map_err(|error| WorktreeError::io("create composite workspace", error))?;

    let repository_targets: BTreeMap<_, _> = repositories
        .iter()
        .map(|repository| {
            (
                repository.relative_path.clone(),
                repository.allocation.worktree_path.clone(),
            )
        })
        .collect();
    let mut shared_paths = Vec::new();
    compose_directory(
        &source_root,
        Path::new(""),
        &workspace_path,
        &repository_targets,
        &mut shared_paths,
    )?;

    let manifest = serde_json::json!({
        "version": 1,
        "source_root": source_root,
        "git_repositories": repositories.iter().map(|repository| serde_json::json!({
            "relative_path": repository.relative_path,
            "repository_root": repository.allocation.repository_root,
            "worktree_path": repository.allocation.worktree_path,
            "branch": repository.allocation.branch_name,
            "base_commit": repository.allocation.base_commit,
        })).collect::<Vec<_>>(),
        "shared_paths": shared_paths,
        "shared_paths_policy": "visible_shared_links",
    });
    let manifest = serde_json::to_vec_pretty(&manifest).map_err(|error| WorktreeError::Io {
        operation: "serialize composite workspace manifest",
        message: error.to_string(),
    })?;
    std::fs::write(workspace_path.join(".uriel-multi-root.json"), manifest)
        .map_err(|error| WorktreeError::io("write composite workspace manifest", error))?;
    Ok((workspace_path, shared_paths))
}

fn compose_directory(
    source_root: &Path,
    relative_directory: &Path,
    workspace_root: &Path,
    repositories: &BTreeMap<PathBuf, PathBuf>,
    shared_paths: &mut Vec<PathBuf>,
) -> Result<(), WorktreeError> {
    let source_directory = source_root.join(relative_directory);
    let workspace_directory = workspace_root.join(relative_directory);
    std::fs::create_dir_all(&workspace_directory)
        .map_err(|error| WorktreeError::io("create composite workspace directory", error))?;
    let entries = std::fs::read_dir(&source_directory)
        .map_err(|error| WorktreeError::io("read composite workspace source", error))?;
    for entry in entries {
        let entry = entry.map_err(|error| WorktreeError::io("read composite workspace entry", error))?;
        let relative = relative_directory.join(entry.file_name());
        let destination = workspace_root.join(&relative);
        if let Some(target) = repositories.get(&relative) {
            ensure_workspace_link(target, &destination)?;
            continue;
        }
        let is_repository_ancestor = repositories.keys().any(|repository| repository.starts_with(&relative));
        let file_type = entry
            .file_type()
            .map_err(|error| WorktreeError::io("inspect composite workspace entry", error))?;
        if file_type.is_dir() && !file_type.is_symlink() && is_repository_ancestor {
            compose_directory(source_root, &relative, workspace_root, repositories, shared_paths)?;
        } else {
            ensure_workspace_link(&entry.path(), &destination)?;
            shared_paths.push(relative);
        }
    }
    Ok(())
}

fn ensure_workspace_link(target: &Path, destination: &Path) -> Result<(), WorktreeError> {
    if let Ok(existing) = std::fs::read_link(destination) {
        if existing == target {
            return Ok(());
        }
        return Err(WorktreeError::TargetOccupied {
            path: destination.to_path_buf(),
        });
    }
    if destination.exists() {
        return Err(WorktreeError::TargetOccupied {
            path: destination.to_path_buf(),
        });
    }
    #[cfg(unix)]
    std::os::unix::fs::symlink(target, destination)
        .map_err(|error| WorktreeError::io("link composite workspace entry", error))?;
    #[cfg(windows)]
    {
        if target.is_dir() {
            std::os::windows::fs::symlink_dir(target, destination)
                .map_err(|error| WorktreeError::io("link composite workspace directory", error))?;
        } else {
            std::os::windows::fs::symlink_file(target, destination)
                .map_err(|error| WorktreeError::io("link composite workspace file", error))?;
        }
    }
    Ok(())
}

pub(crate) fn repository_key(relative_path: &Path) -> Result<String, WorktreeError> {
    let label = relative_path
        .file_name()
        .and_then(|value| value.to_str())
        .unwrap_or("repository");
    let label = safe_segment("repository_key", label)?;
    let hash = stable_path_hash(relative_path);
    Ok(format!("{}-{hash:08x}", label.chars().take(40).collect::<String>()))
}

pub(crate) fn repository_id(repository_root: &Path) -> String {
    format!("repo-{:016x}", stable_path_hash(repository_root))
}

fn stable_path_hash(path: &Path) -> u64 {
    let mut hash = 0xcbf29ce484222325_u64;
    for byte in path.to_string_lossy().as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

fn allocate_planned_blocking(planned: WorktreeAllocation) -> Result<WorktreeAllocation, WorktreeError> {
    let allocation = Instant::now();
    let WorktreeAllocation {
        project_id,
        conversation_id,
        repository_root,
        worktree_path: target_path,
        worktree_name,
        branch_name,
        base_ref,
        base_commit,
        ..
    } = planned;
    let repository = open_repository_root(&repository_root)?;

    if target_path.exists() {
        let allocation = validate_existing_worktree(
            &repository,
            &repository_root,
            &target_path,
            &worktree_name,
            &branch_name,
            &project_id,
            &conversation_id,
            &base_ref,
            &base_commit,
        )?;
        info!(
            project_id,
            conversation_id,
            branch = %branch_name,
            "reused conversation worktree"
        );
        return Ok(allocation);
    }

    match repository.find_branch(&branch_name, BranchType::Local) {
        Ok(_) => return Err(WorktreeError::OrphanedBranch { branch: branch_name }),
        Err(error) if error.code() == ErrorCode::NotFound => {}
        Err(error) => return Err(WorktreeError::git("inspect conversation branch", error)),
    }

    let target_parent = target_path.parent().ok_or_else(|| WorktreeError::TargetOccupied {
        path: target_path.clone(),
    })?;
    std::fs::create_dir_all(target_parent).map_err(|error| WorktreeError::io("create worktree parent", error))?;

    let commit = repository
        .find_commit(git2::Oid::from_str(&base_commit).map_err(|error| WorktreeError::git("parse base commit", error))?)
        .map_err(|error| WorktreeError::git("find base commit", error))?;
    repository
        .branch(&branch_name, &commit, false)
        .map_err(|error| WorktreeError::git("create conversation branch", error))?;

    let add_result = (|| {
        let reference_name = format!("refs/heads/{branch_name}");
        let reference = repository
            .find_reference(&reference_name)
            .map_err(|error| WorktreeError::git("find conversation branch reference", error))?;
        let mut options = WorktreeAddOptions::new();
        options.reference(Some(&reference)).lock(true);
        let worktree = repository
            .worktree(&worktree_name, &target_path, Some(&options))
            .map_err(|error| WorktreeError::git("create linked worktree", error))?;
        worktree
            .validate()
            .map_err(|error| WorktreeError::git("validate linked worktree", error))?;
        Ok::<(), WorktreeError>(())
    })();

    if let Err(error) = add_result {
        warn!(
            project_id,
            conversation_id,
            branch = %branch_name,
            error = %error,
            "conversation worktree allocation failed; preserving branch for recovery"
        );
        return Err(error);
    }

    info!(
        project_id,
        conversation_id,
        allocation_ms = allocation.elapsed().as_millis() as u64,
        "allocated conversation worktree"
    );
    let seeding = Instant::now();
    seed_worktree(&repository_root, &target_path);
    info!(
        conversation_id,
        seed_ms = seeding.elapsed().as_millis() as u64,
        "conversation worktree seeding finished"
    );

    Ok(WorktreeAllocation {
        project_id,
        conversation_id,
        repository_root,
        worktree_path: target_path,
        worktree_name,
        branch_name,
        base_ref,
        base_commit,
        reused: false,
    })
}

#[allow(clippy::too_many_arguments)]
pub(super) fn validate_existing_worktree(
    repository: &Repository,
    repository_root: &Path,
    target_path: &Path,
    worktree_name: &str,
    branch_name: &str,
    project_id: &str,
    conversation_id: &str,
    base_ref: &str,
    base_commit: &str,
) -> Result<WorktreeAllocation, WorktreeError> {
    let worktree = repository
        .find_worktree(worktree_name)
        .map_err(|_| WorktreeError::ExistingWorktreeMismatch {
            path: target_path.to_path_buf(),
        })?;
    worktree
        .validate()
        .map_err(|_| WorktreeError::ExistingWorktreeMismatch {
            path: target_path.to_path_buf(),
        })?;

    let recorded_path =
        std::fs::canonicalize(worktree.path()).map_err(|_| WorktreeError::ExistingWorktreeMismatch {
            path: target_path.to_path_buf(),
        })?;
    let requested_path = std::fs::canonicalize(target_path).map_err(|_| WorktreeError::ExistingWorktreeMismatch {
        path: target_path.to_path_buf(),
    })?;
    if recorded_path != requested_path {
        return Err(WorktreeError::ExistingWorktreeMismatch {
            path: target_path.to_path_buf(),
        });
    }

    let linked = Repository::open(target_path).map_err(|_| WorktreeError::TargetOccupied {
        path: target_path.to_path_buf(),
    })?;
    let source_common = std::fs::canonicalize(repository.commondir())
        .map_err(|error| WorktreeError::io("canonicalize source Git directory", error))?;
    let linked_common = std::fs::canonicalize(linked.commondir())
        .map_err(|error| WorktreeError::io("canonicalize linked Git directory", error))?;
    if source_common != linked_common {
        return Err(WorktreeError::ExistingWorktreeMismatch {
            path: target_path.to_path_buf(),
        });
    }
    // Identity is the registered worktree name, its path and the shared Git
    // directory. The checked-out branch is not part of it: agents routinely
    // `git checkout -b` a feature branch inside their worktree, and treating
    // that as a different worktree locked the chat out on its next turn.
    // Integration merges the worktree's HEAD, and parking refuses to remove a
    // folder that is off its recorded branch, so no work is lost either way.
    let linked_branch = linked
        .head()
        .ok()
        .and_then(|head| head.shorthand().ok().map(str::to_owned));
    if linked_branch.as_deref() != Some(branch_name) {
        info!(
            project_id,
            conversation_id,
            recorded_branch = %branch_name,
            current_branch = linked_branch.as_deref().unwrap_or("(detached)"),
            "conversation worktree is on a branch other than its recorded one"
        );
    }

    Ok(WorktreeAllocation {
        project_id: project_id.to_owned(),
        conversation_id: conversation_id.to_owned(),
        repository_root: repository_root.to_path_buf(),
        worktree_path: requested_path,
        worktree_name: worktree_name.to_owned(),
        branch_name: branch_name.to_owned(),
        base_ref: base_ref.to_owned(),
        base_commit: base_commit.to_owned(),
        reused: true,
    })
}

fn cleanup_readiness_blocking(
    repository_root: &Path,
    worktree_path: &Path,
    base_ref: &str,
) -> Result<CleanupReadiness, WorktreeError> {
    let repository_root = canonical_repository_root(repository_root)?;
    let repository = open_repository_root(&repository_root)?;
    let state = inspect_blocking(worktree_path)?;

    let base_commit = repository
        .revparse_single(base_ref)
        .and_then(|object| object.peel_to_commit())
        .map_err(|error| WorktreeError::git("resolve cleanup base reference", error))?;
    let worktree_commit =
        git2::Oid::from_str(&state.head_commit).map_err(|error| WorktreeError::git("parse worktree head", error))?;
    let merged = worktree_commit == base_commit.id()
        || repository
            .graph_descendant_of(base_commit.id(), worktree_commit)
            .map_err(|error| WorktreeError::git("check worktree integration", error))?;

    let mut blockers = Vec::new();
    if state.dirty {
        blockers.push(CleanupBlocker::Dirty);
    }
    if state.conflicted {
        blockers.push(CleanupBlocker::Conflicted);
    }
    if !merged {
        blockers.push(CleanupBlocker::Unmerged);
    }

    Ok(CleanupReadiness {
        can_remove: blockers.is_empty(),
        blockers,
        state,
    })
}

pub(super) fn inspect_blocking(worktree_path: &Path) -> Result<WorktreeState, WorktreeError> {
    let worktree_path =
        std::fs::canonicalize(worktree_path).map_err(|error| WorktreeError::io("open worktree", error))?;
    let repository = Repository::open(&worktree_path).map_err(|error| WorktreeError::git("open worktree", error))?;
    let head = repository
        .head()
        .and_then(|head| head.peel_to_commit())
        .map_err(|error| WorktreeError::git("read worktree head", error))?;
    let branch_name = repository
        .head()
        .ok()
        .and_then(|head| head.shorthand().ok().map(str::to_owned));

    let mut options = StatusOptions::new();
    options
        .include_untracked(true)
        .recurse_untracked_dirs(true)
        .include_ignored(false);
    let statuses = repository
        .statuses(Some(&mut options))
        .map_err(|error| WorktreeError::git("inspect worktree status", error))?;
    let conflicted = statuses.iter().any(|entry| entry.status().contains(Status::CONFLICTED));

    Ok(WorktreeState {
        worktree_path,
        branch_name,
        head_commit: head.id().to_string(),
        dirty: !statuses.is_empty(),
        conflicted,
    })
}

fn initialize_repository_blocking(workspace_root: &Path) -> Result<bool, WorktreeError> {
    let root = canonical_repository_root(workspace_root)?;
    if open_repository_root(&root).is_ok() {
        return Ok(false);
    }
    if let Ok(enclosing) = Repository::discover(&root) {
        let path = enclosing
            .workdir()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| enclosing.path().to_path_buf());
        return Err(WorktreeError::InsideRepository { path });
    }

    let repository = Repository::init(&root).map_err(|error| WorktreeError::git("initialize repository", error))?;
    let mut index = repository
        .index()
        .map_err(|error| WorktreeError::git("open new repository index", error))?;
    index
        .add_all(["*"], IndexAddOption::DEFAULT, None)
        .map_err(|error| WorktreeError::git("stage existing files", error))?;
    index
        .write()
        .map_err(|error| WorktreeError::git("write new repository index", error))?;
    let tree_id = index
        .write_tree()
        .map_err(|error| WorktreeError::git("write initial tree", error))?;
    let tree = repository
        .find_tree(tree_id)
        .map_err(|error| WorktreeError::git("read initial tree", error))?;
    let signature = repository
        .signature()
        .or_else(|_| Signature::now("Uriel", "uriel@localhost"))
        .map_err(|error| WorktreeError::git("create commit signature", error))?;
    repository
        .commit(Some("HEAD"), &signature, &signature, "Initial commit", &tree, &[])
        .map_err(|error| WorktreeError::git("create initial commit", error))?;
    info!(path = %root.display(), "initialized Git repository for coding worktrees");
    Ok(true)
}

pub(super) fn canonical_repository_root(path: &Path) -> Result<PathBuf, WorktreeError> {
    if !path.is_dir() {
        return Err(WorktreeError::RepositoryUnavailable {
            path: path.to_path_buf(),
        });
    }
    std::fs::canonicalize(path).map_err(|error| WorktreeError::io("canonicalize repository root", error))
}

/// Refuse storage that would put worktrees into the source repository's
/// working tree. Storage under a Git-ignored folder is allowed: the source
/// never sees those worktrees as changes. This is how the host runs when its
/// data lives inside its own source checkout (an ignored `.cc-command-center/`).
fn ensure_storage_outside_tracked_tree(
    repository: &Repository,
    repository_root: &Path,
    storage_root: &Path,
) -> Result<(), WorktreeError> {
    let Ok(relative) = storage_root.strip_prefix(repository_root) else {
        return Ok(());
    };
    let refused = || WorktreeError::StorageInsideRepository {
        path: storage_root.to_path_buf(),
    };
    if relative.as_os_str().is_empty() || relative.starts_with(".git") {
        return Err(refused());
    }
    match repository.is_path_ignored(relative) {
        Ok(true) => Ok(()),
        Ok(false) => Err(refused()),
        Err(error) => Err(WorktreeError::git("check whether worktree storage is ignored", error)),
    }
}

pub(super) fn open_repository_root(path: &Path) -> Result<Repository, WorktreeError> {
    let repository = Repository::open(path).map_err(|_| WorktreeError::NotGitRepository {
        path: path.to_path_buf(),
    })?;
    if repository.is_bare() || repository.workdir().is_none() {
        return Err(WorktreeError::BareRepository {
            path: path.to_path_buf(),
        });
    }
    let workdir = repository
        .workdir()
        .and_then(|workdir| std::fs::canonicalize(workdir).ok())
        .ok_or_else(|| WorktreeError::NotGitRepository {
            path: path.to_path_buf(),
        })?;
    if workdir != path {
        return Err(WorktreeError::NotGitRepository {
            path: path.to_path_buf(),
        });
    }
    Ok(repository)
}

fn source_head(repository: &Repository) -> Result<(String, String), WorktreeError> {
    let head = repository.head().map_err(|error| {
        if error.code() == ErrorCode::UnbornBranch || error.code() == ErrorCode::NotFound {
            WorktreeError::UnbornHead
        } else {
            WorktreeError::git("read source head", error)
        }
    })?;
    if !head.is_branch() {
        return Err(WorktreeError::DetachedHead);
    }
    let base_ref = head
        .name()
        .map_err(|error| WorktreeError::git("read source branch name", error))?
        .to_owned();
    let base_commit = head
        .peel_to_commit()
        .map_err(|error| WorktreeError::git("resolve source head commit", error))?
        .id()
        .to_string();
    Ok((base_ref, base_commit))
}

fn safe_segment(field: &'static str, value: &str) -> Result<String, WorktreeError> {
    let normalized: String = value
        .chars()
        .map(|character| {
            if character.is_ascii_alphanumeric() || matches!(character, '-' | '_') {
                character
            } else {
                '-'
            }
        })
        .collect();
    let normalized = normalized.trim_matches('-').to_owned();
    if normalized.is_empty() {
        return Err(WorktreeError::InvalidIdentifier { field });
    }
    Ok(normalized)
}
