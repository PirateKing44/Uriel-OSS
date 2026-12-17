use aionui_common::FileChangeOperation;
use serde::{Deserialize, Serialize};

// ---------------------------------------------------------------------------
// contentUpdate operation (distinct from snapshot FileChangeOperation)
// ---------------------------------------------------------------------------

/// Operation type for `fileStream.contentUpdate` events.
///
/// API Spec mandates exactly two values: `write` and `delete`.
/// This is intentionally separate from [`FileChangeOperation`] which tracks
/// git-style changes (Create/Modify/Delete) in the snapshot system.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ContentUpdateOperation {
    Write,
    Delete,
}

// ---------------------------------------------------------------------------
// File tree / directory browsing
// ---------------------------------------------------------------------------

/// A node in the directory tree (file or directory with optional children).
///
/// Used internally by `IFileService::get_files_by_dir`. Converted to
/// `DirOrFileResponse` at the API boundary.
#[derive(Debug, Clone, PartialEq)]
pub struct DirOrFile {
    pub name: String,
    pub full_path: String,
    pub relative_path: String,
    pub is_dir: bool,
    pub children: Vec<DirOrFile>,
}

/// A flat file entry in a workspace listing.
///
/// Used by `IFileService::list_workspace_files`. No children — just path info.
#[derive(Debug, Clone, PartialEq)]
pub struct WorkspaceFlatFile {
    pub name: String,
    pub full_path: String,
    pub relative_path: String,
}

// ---------------------------------------------------------------------------
// Host folder browser
// ---------------------------------------------------------------------------

/// Options for `IFileService::browse_directory`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct BrowseOptions {
    /// Include dot-entries.
    pub include_hidden: bool,
    /// Also list regular files, not just directories.
    pub include_files: bool,
}

/// One directory listing for the host folder picker.
#[derive(Debug, Clone, PartialEq)]
pub struct BrowseListing {
    /// Canonical absolute path of the listed directory.
    pub path: String,
    /// Canonical parent, `None` at the filesystem root.
    pub parent: Option<String>,
    /// The server user's home directory.
    pub home: String,
    pub entries: Vec<BrowseEntry>,
    pub shortcuts: Vec<BrowseShortcut>,
}

/// A child of a browsed directory (symlinks already followed for `is_dir`).
#[derive(Debug, Clone, PartialEq)]
pub struct BrowseEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub is_symlink: bool,
}

/// A well-known folder offered as a picker shortcut.
#[derive(Debug, Clone, PartialEq)]
pub struct BrowseShortcut {
    pub label: String,
    pub path: String,
}

/// Which agent CLI left a transcript in a scanned folder.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum AgentSessionSource {
    Claude,
    Codex,
}

/// A folder the host user recently worked in with an agent CLI.
#[derive(Debug, Clone, PartialEq)]
pub struct AgentProjectCandidate {
    /// Canonical absolute folder path.
    pub path: String,
    /// Last path component, for display.
    pub name: String,
    /// Agent CLIs with transcripts for this folder, sorted.
    pub sources: Vec<AgentSessionSource>,
    /// Transcripts found for this folder.
    pub session_count: u32,
    /// Newest transcript modification time, in Unix milliseconds.
    pub last_active_ms: Option<u64>,
    /// The folder is a git checkout (`git` is set).
    pub is_git: bool,
    /// Origin identity of the checkout; `None` for a folder outside git.
    pub git: Option<AgentGitIdentity>,
}

/// What `.git/config` says about a scanned folder's origin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentGitIdentity {
    /// Lower-case `host/owner/name`; clones of one repository share it.
    pub remote_key: Option<String>,
    /// `owner/name` for display.
    pub repository: Option<String>,
}

/// Result of scanning the host for agent session folders.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct AgentProjectScan {
    /// Most recently used first.
    pub candidates: Vec<AgentProjectCandidate>,
    /// A scan limit was reached, so older folders may be missing.
    pub truncated: bool,
}

// ---------------------------------------------------------------------------
// File metadata
// ---------------------------------------------------------------------------

/// Metadata for a single file or directory.
#[derive(Debug, Clone)]
pub struct FileMetadata {
    pub name: String,
    pub path: String,
    pub size: u64,
    pub mime_type: String,
    pub last_modified: i64,
    pub is_directory: bool,
}

// ---------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------

/// Payload for the `fileStream.contentUpdate` WebSocket event.
///
/// Emitted after `write_file` (operation = Write) or `remove_entry`
/// (operation = Delete).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ContentUpdateEvent {
    pub file_path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
    pub workspace: String,
    pub relative_path: String,
    pub operation: ContentUpdateOperation,
}

// ---------------------------------------------------------------------------
// Workspace snapshot
// ---------------------------------------------------------------------------

/// Snapshot mode for a workspace.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SnapshotMode {
    /// Directory already has a `.git` — use it directly.
    GitRepo,
    /// No `.git` — a temporary repo is created under `/tmp/aionui-snapshot-*`.
    Snapshot,
}

/// Information about a workspace snapshot.
#[derive(Debug, Clone)]
pub struct SnapshotInfo {
    pub mode: SnapshotMode,
    pub branch: Option<String>,
}

/// A single file change detected by the snapshot system.
#[derive(Debug, Clone, PartialEq)]
pub struct FileChangeInfo {
    pub file_path: String,
    pub relative_path: String,
    pub operation: FileChangeOperation,
}

/// Result of comparing workspace changes against the baseline.
#[derive(Debug, Clone)]
pub struct CompareResult {
    pub staged: Vec<FileChangeInfo>,
    pub unstaged: Vec<FileChangeInfo>,
}

/// Result of a batch copy operation.
#[derive(Debug, Clone)]
pub struct CopyResult {
    pub copied_files: Vec<String>,
    pub failed_files: Vec<aionui_api_types::CopyFailure>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn content_update_event_serialization() {
        let event = ContentUpdateEvent {
            file_path: "/ws/src/main.rs".into(),
            content: Some("fn main() {}".into()),
            workspace: "/ws".into(),
            relative_path: "src/main.rs".into(),
            operation: ContentUpdateOperation::Write,
        };
        let json = serde_json::to_value(&event).unwrap();
        assert_eq!(json["file_path"], "/ws/src/main.rs");
        assert_eq!(json["content"], "fn main() {}");
        assert_eq!(json["workspace"], "/ws");
        assert_eq!(json["relative_path"], "src/main.rs");
        assert_eq!(json["operation"], "write");
    }

    #[test]
    fn content_update_event_delete_omits_content() {
        let event = ContentUpdateEvent {
            file_path: "/ws/old.txt".into(),
            content: None,
            workspace: "/ws".into(),
            relative_path: "old.txt".into(),
            operation: ContentUpdateOperation::Delete,
        };
        let json = serde_json::to_value(&event).unwrap();
        assert!(json.get("content").is_none());
        assert_eq!(json["operation"], "delete");
    }

    #[test]
    fn content_update_event_deserialization() {
        let raw = json!({
            "file_path": "/ws/a.txt",
            "content": "hello",
            "workspace": "/ws",
            "relative_path": "a.txt",
            "operation": "write"
        });
        let event: ContentUpdateEvent = serde_json::from_value(raw).unwrap();
        assert_eq!(event.file_path, "/ws/a.txt");
        assert_eq!(event.content.as_deref(), Some("hello"));
        assert_eq!(event.operation, ContentUpdateOperation::Write);
    }

    #[test]
    fn snapshot_mode_equality() {
        assert_eq!(SnapshotMode::GitRepo, SnapshotMode::GitRepo);
        assert_ne!(SnapshotMode::GitRepo, SnapshotMode::Snapshot);
    }

    #[test]
    fn compare_result_empty() {
        let result = CompareResult {
            staged: vec![],
            unstaged: vec![],
        };
        assert!(result.staged.is_empty());
        assert!(result.unstaged.is_empty());
    }

    #[test]
    fn file_change_info_equality() {
        let a = FileChangeInfo {
            file_path: "/ws/a.txt".into(),
            relative_path: "a.txt".into(),
            operation: FileChangeOperation::Create,
        };
        let b = a.clone();
        assert_eq!(a, b);
    }

    #[test]
    fn dir_or_file_with_children() {
        let dir = DirOrFile {
            name: "src".into(),
            full_path: "/project/src".into(),
            relative_path: "src".into(),
            is_dir: true,
            children: vec![DirOrFile {
                name: "main.rs".into(),
                full_path: "/project/src/main.rs".into(),
                relative_path: "src/main.rs".into(),
                is_dir: false,
                children: vec![],
            }],
        };
        assert!(dir.is_dir);
        assert_eq!(dir.children.len(), 1);
        assert!(!dir.children[0].is_dir);
        assert!(dir.children[0].children.is_empty());
    }
}
