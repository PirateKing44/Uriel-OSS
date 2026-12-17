//! Restricts an open request to the conversation's workspace.

use std::path::{Component, Path, PathBuf};

/// Why a requested path was refused.
#[derive(Debug, PartialEq, Eq)]
pub enum TargetError {
    /// The conversation has no workspace folder, or it is gone from disk.
    NoWorkspace,
    /// The path leaves the workspace (`..`, another root, or a symlink out of it).
    OutsideWorkspace,
    /// The path does not exist.
    NotFound,
}

/// Resolve `requested` (absolute inside the workspace, relative to it, or empty for the workspace
/// itself) to a canonical path inside the canonical workspace.
/// Returns the path and whether it is a file.
pub fn resolve_target(workspace: &Path, requested: Option<&str>) -> Result<(PathBuf, bool), TargetError> {
    let base = workspace.canonicalize().map_err(|_| TargetError::NoWorkspace)?;
    let requested = requested.map(str::trim).unwrap_or("");
    let candidate = if requested.is_empty() {
        base.clone()
    } else {
        let path = Path::new(requested);
        if path.components().any(|c| matches!(c, Component::ParentDir)) {
            return Err(TargetError::OutsideWorkspace);
        }
        if path.is_absolute() {
            path.to_path_buf()
        } else {
            base.join(path)
        }
    };
    let canonical = candidate.canonicalize().map_err(|_| {
        // An absolute path outside the workspace is refused before existence is revealed.
        if candidate.is_absolute() && !candidate.starts_with(&base) && !candidate.starts_with(workspace) {
            TargetError::OutsideWorkspace
        } else {
            TargetError::NotFound
        }
    })?;
    if !canonical.starts_with(&base) {
        return Err(TargetError::OutsideWorkspace);
    }
    let is_file = canonical.is_file();
    Ok((canonical, is_file))
}
