//! Prepare a new or restored conversation worktree with the main checkout's
//! gitignored working files, so a chat can run the project without reinstalling
//! dependencies or losing local configuration.
//!
//! Two kinds of ignored entries are carried over, both best-effort:
//!
//! - **Environment files.** Files listed by `.worktreeinclude` at the repository
//!   root (gitignore syntax, the same file Claude Code reads), or every ignored
//!   file named `.env*` when there is no such file. They are copied.
//! - **`node_modules` folders.** Cloned copy-on-write, and only when the
//!   lockfile that governs them is identical in the main checkout and the
//!   worktree. A clone shares disk blocks until either side changes a file, so
//!   it costs no space and stays independent of the main checkout. Where clones
//!   are unavailable (another volume, a non-APFS disk, other platforms) the
//!   folder is skipped and the agent installs dependencies as before; a full
//!   copy would reintroduce the disk cost this avoids.
//!
//! Nothing here can fail allocation: every problem is logged and skipped.

use std::path::{Path, PathBuf};

use git2::{Repository, Status, StatusOptions};
use ignore::gitignore::{Gitignore, GitignoreBuilder};
use tracing::{info, warn};

/// Lockfiles that pin a `node_modules` tree, in lookup order.
const LOCKFILES: [&str; 6] = [
    "package-lock.json",
    "npm-shrinkwrap.json",
    "pnpm-lock.yaml",
    "yarn.lock",
    "bun.lock",
    "bun.lockb",
];

const INCLUDE_FILE: &str = ".worktreeinclude";

/// What seeding did, for logs and tests.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub(crate) struct SeedReport {
    /// Relative paths of `node_modules` folders cloned into the worktree.
    pub cloned: Vec<PathBuf>,
    /// Relative paths of ignored files copied into the worktree.
    pub copied: Vec<PathBuf>,
    /// `node_modules` folders left for the agent to install, with the reason.
    pub skipped: Vec<(PathBuf, &'static str)>,
}

/// Seed `worktree_path` from the main checkout at `repository_root`.
pub(crate) fn seed_worktree(repository_root: &Path, worktree_path: &Path) -> SeedReport {
    let mut report = SeedReport::default();
    let entries = match ignored_entries(repository_root) {
        Ok(entries) => entries,
        Err(error) => {
            warn!(
                repository = %repository_root.display(),
                error = %error.message(),
                "worktree seeding skipped: could not list ignored files"
            );
            return report;
        }
    };
    let include = include_matcher(repository_root);

    for (relative, is_dir) in entries {
        if is_dir {
            if relative.file_name().is_some_and(|name| name == "node_modules") {
                seed_dependencies(repository_root, worktree_path, &relative, &mut report);
            }
        } else if wants_file(include.as_ref(), &relative) {
            copy_file(repository_root, worktree_path, &relative, &mut report);
        }
    }

    if !report.cloned.is_empty() || !report.copied.is_empty() || !report.skipped.is_empty() {
        info!(
            worktree = %worktree_path.display(),
            cloned = report.cloned.len(),
            copied = report.copied.len(),
            skipped = report.skipped.len(),
            "seeded worktree from the main checkout"
        );
    }
    report
}

/// Ignored entries of the main checkout, without descending into ignored
/// folders: an ignored `node_modules` is reported once as a folder.
pub(super) fn ignored_entries(repository_root: &Path) -> Result<Vec<(PathBuf, bool)>, git2::Error> {
    let repository = Repository::open(repository_root)?;
    let mut options = StatusOptions::new();
    options
        .include_ignored(true)
        .recurse_ignored_dirs(false)
        .include_untracked(false)
        .exclude_submodules(true);
    let statuses = repository.statuses(Some(&mut options))?;
    Ok(statuses
        .iter()
        .filter(|entry| entry.status().contains(Status::IGNORED))
        .filter_map(|entry| {
            let path = entry.path().ok()?;
            let is_dir = path.ends_with('/');
            Some((PathBuf::from(path.trim_end_matches('/')), is_dir))
        })
        .collect())
}

fn include_matcher(repository_root: &Path) -> Option<Gitignore> {
    let path = repository_root.join(INCLUDE_FILE);
    if !path.is_file() {
        return None;
    }
    let mut builder = GitignoreBuilder::new(repository_root);
    if let Some(error) = builder.add(&path) {
        warn!(file = %path.display(), error = %error, "ignoring unreadable .worktreeinclude");
        return None;
    }
    match builder.build() {
        Ok(matcher) => Some(matcher),
        Err(error) => {
            warn!(file = %path.display(), error = %error, "ignoring invalid .worktreeinclude");
            None
        }
    }
}

fn wants_file(include: Option<&Gitignore>, relative: &Path) -> bool {
    match include {
        Some(matcher) => matcher.matched_path_or_any_parents(relative, false).is_ignore(),
        None => relative
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| name.starts_with(".env")),
    }
}

fn copy_file(repository_root: &Path, worktree_path: &Path, relative: &Path, report: &mut SeedReport) {
    let source = repository_root.join(relative);
    let destination = worktree_path.join(relative);
    // Never follow a symlink out of the checkout, never overwrite.
    if !std::fs::symlink_metadata(&source).is_ok_and(|meta| meta.is_file()) || destination.exists() {
        return;
    }
    let copied = destination
        .parent()
        .map_or(Ok(()), std::fs::create_dir_all)
        .and_then(|()| std::fs::copy(&source, &destination));
    match copied {
        Ok(_) => report.copied.push(relative.to_path_buf()),
        Err(error) => warn!(file = %relative.display(), error = %error, "could not copy ignored file into worktree"),
    }
}

fn seed_dependencies(repository_root: &Path, worktree_path: &Path, relative: &Path, report: &mut SeedReport) {
    let source = repository_root.join(relative);
    let destination = worktree_path.join(relative);
    let package_dir = relative.parent().unwrap_or(Path::new(""));
    let skip = |report: &mut SeedReport, reason| report.skipped.push((relative.to_path_buf(), reason));

    if !std::fs::symlink_metadata(&source).is_ok_and(|meta| meta.is_dir()) {
        return skip(report, "not a folder");
    }
    if destination.exists() {
        return skip(report, "already present");
    }
    if !worktree_path.join(package_dir).is_dir() {
        return skip(report, "package folder not in worktree");
    }
    match lockfiles_match(repository_root, worktree_path, package_dir) {
        Some(true) => {}
        Some(false) => return skip(report, "lockfile differs"),
        None => return skip(report, "no lockfile"),
    }
    match clone_directory(&source, &destination) {
        Ok(()) => report.cloned.push(relative.to_path_buf()),
        Err(error) => {
            info!(
                folder = %relative.display(),
                error = %error,
                "dependency clone unavailable; the agent will install dependencies"
            );
            skip(report, "clone unavailable");
        }
    }
}

/// Compare the nearest lockfile at or above `package_dir`. `None` when neither
/// side has one, so an unpinned tree is never assumed to match.
fn lockfiles_match(repository_root: &Path, worktree_path: &Path, package_dir: &Path) -> Option<bool> {
    for directory in package_dir.ancestors() {
        for name in LOCKFILES {
            let main = repository_root.join(directory).join(name);
            if main.is_file() {
                let worktree = worktree_path.join(directory).join(name);
                let same = match (std::fs::read(&main), std::fs::read(&worktree)) {
                    (Ok(left), Ok(right)) => left == right,
                    _ => false,
                };
                return Some(same);
            }
        }
    }
    None
}

#[cfg(target_os = "macos")]
fn clone_directory(source: &Path, destination: &Path) -> std::io::Result<()> {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};

    let source = CString::new(source.as_os_str().as_bytes())?;
    let destination = CString::new(destination.as_os_str().as_bytes())?;
    // SAFETY: both arguments are valid NUL-terminated paths that outlive the
    // call; clonefile does not retain them.
    let status = unsafe { libc::clonefile(source.as_ptr(), destination.as_ptr(), 0) };
    if status == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "macos"))]
fn clone_directory(_source: &Path, _destination: &Path) -> std::io::Result<()> {
    Err(std::io::Error::new(
        std::io::ErrorKind::Unsupported,
        "copy-on-write folder clones are only used on macOS",
    ))
}
