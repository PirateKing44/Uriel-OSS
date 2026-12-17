//! Host folder browser behind `POST /api/fs/browse`.
//!
//! Lists exactly one directory for the WebUI server-side folder picker. Unlike
//! `get_files_by_dir` it never reads grandchildren, follows symlinks when
//! deciding whether an entry is a directory, and skips entries it cannot
//! inspect instead of failing the whole listing. Read-only.

use std::io;
use std::path::{Path, PathBuf};

use crate::error::BrowseError;
use crate::path_safety::strip_verbatim_prefix;
use crate::types::{BrowseEntry, BrowseListing, BrowseOptions, BrowseShortcut};

/// Folders under home offered as shortcuts when they exist, in display order.
const HOME_SHORTCUTS: &[&str] = &["Desktop", "Documents", "Downloads", "LocalProjects", "Projects"];

/// The server user's home directory, falling back to the filesystem root.
pub(crate) fn server_home_dir() -> PathBuf {
    dirs::home_dir().unwrap_or_else(|| PathBuf::from(std::path::MAIN_SEPARATOR_STR))
}

/// List one directory. `raw_path` may be absolute or start with `~`; empty or
/// missing means `home`.
pub(crate) fn browse_directory_sync(
    raw_path: Option<&str>,
    home: &Path,
    options: BrowseOptions,
) -> Result<BrowseListing, BrowseError> {
    let requested = resolve_requested_path(raw_path, home)?;
    let shown = display_path(&requested);

    let canonical = std::fs::canonicalize(&requested).map_err(|err| map_io_error(&err, &shown))?;
    let shown = display_path(&canonical);
    let metadata = std::fs::metadata(&canonical).map_err(|err| map_io_error(&err, &shown))?;
    if !metadata.is_dir() {
        return Err(not_a_directory(&shown));
    }

    let reader = std::fs::read_dir(&canonical).map_err(|err| map_io_error(&err, &shown))?;
    let mut entries: Vec<BrowseEntry> = reader
        .filter_map(Result::ok)
        .filter_map(|entry| browse_entry(&entry, options))
        .collect();
    entries.sort_by_cached_key(|entry| (!entry.is_dir, entry.name.to_lowercase(), entry.name.clone()));

    let home_canonical = std::fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());

    Ok(BrowseListing {
        path: shown,
        parent: canonical.parent().map(display_path),
        home: display_path(&home_canonical),
        entries,
        shortcuts: shortcuts_for(&home_canonical),
    })
}

/// Expand `~` and reject relative paths. Does not touch the filesystem.
fn resolve_requested_path(raw_path: Option<&str>, home: &Path) -> Result<PathBuf, BrowseError> {
    let trimmed = raw_path.map(str::trim).unwrap_or_default();
    if trimmed.is_empty() || trimmed == "~" {
        return Ok(home.to_path_buf());
    }
    if let Some(rest) = trimmed.strip_prefix('~') {
        let Some(rest) = rest.strip_prefix(['/', std::path::MAIN_SEPARATOR]) else {
            return Err(BrowseError::InvalidPath(
                "Only ~ for your own home folder is supported, not ~user paths.".to_owned(),
            ));
        };
        let rest = rest.trim_start_matches(['/', std::path::MAIN_SEPARATOR]);
        return Ok(if rest.is_empty() {
            home.to_path_buf()
        } else {
            home.join(rest)
        });
    }
    let path = PathBuf::from(trimmed);
    if path.is_absolute() {
        Ok(path)
    } else {
        Err(BrowseError::InvalidPath(format!(
            "Enter a full path starting with / or ~ (got \"{trimmed}\")."
        )))
    }
}

/// Classify one directory entry, or `None` to skip it (hidden, unreadable,
/// broken symlink, or a file when only directories were asked for).
fn browse_entry(entry: &std::fs::DirEntry, options: BrowseOptions) -> Option<BrowseEntry> {
    let name = entry.file_name().to_string_lossy().into_owned();
    if !options.include_hidden && name.starts_with('.') {
        return None;
    }
    let file_type = entry.file_type().ok()?;
    let is_symlink = file_type.is_symlink();
    let (is_dir, is_file) = if is_symlink {
        // Follow the link: a symlink to a directory is browsable.
        let target = std::fs::metadata(entry.path()).ok()?;
        (target.is_dir(), target.is_file())
    } else {
        (file_type.is_dir(), file_type.is_file())
    };
    let wanted = is_dir || (options.include_files && is_file);
    if !wanted {
        return None;
    }
    Some(BrowseEntry {
        name,
        path: display_path(&entry.path()),
        is_dir,
        is_symlink,
    })
}

fn shortcuts_for(home: &Path) -> Vec<BrowseShortcut> {
    let mut shortcuts = vec![BrowseShortcut {
        label: "Home".to_owned(),
        path: display_path(home),
    }];
    for name in HOME_SHORTCUTS {
        let candidate = home.join(name);
        if candidate.is_dir() {
            let resolved = std::fs::canonicalize(&candidate).unwrap_or(candidate);
            shortcuts.push(BrowseShortcut {
                label: (*name).to_owned(),
                path: display_path(&resolved),
            });
        }
    }
    shortcuts
}

fn display_path(path: &Path) -> String {
    strip_verbatim_prefix(&path.to_string_lossy())
}

fn not_a_directory(shown: &str) -> BrowseError {
    BrowseError::NotADirectory(format!("Not a folder: {shown}"))
}

/// Message for EACCES/EPERM. On macOS the usual cause is privacy control
/// (TCC) over Desktop, Documents, Downloads, removable volumes and the like.
pub(crate) fn access_denied_message(shown: &str) -> String {
    format!(
        "Permission denied: {shown}. macOS privacy settings may be blocking Uriel's access to this folder. \
         On the host, allow Uriel under System Settings > Privacy & Security > Files and Folders \
         (or Full Disk Access), then try again."
    )
}

fn map_io_error(err: &io::Error, shown: &str) -> BrowseError {
    match err.kind() {
        io::ErrorKind::NotFound => BrowseError::NotFound(format!("Folder not found: {shown}")),
        // Rust maps both EACCES and EPERM to PermissionDenied.
        io::ErrorKind::PermissionDenied => BrowseError::AccessDenied(access_denied_message(shown)),
        io::ErrorKind::NotADirectory => not_a_directory(shown),
        _ => BrowseError::InvalidPath(format!("Cannot open {shown}: {err}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn canonical(path: &Path) -> String {
        display_path(&fs::canonicalize(path).unwrap())
    }

    fn names(listing: &BrowseListing) -> Vec<&str> {
        listing.entries.iter().map(|e| e.name.as_str()).collect()
    }

    #[test]
    fn lists_only_directories_sorted_case_insensitively() {
        let dir = tempfile::tempdir().unwrap();
        for name in ["beta", "Alpha", "gamma", "Delta"] {
            fs::create_dir(dir.path().join(name)).unwrap();
        }
        fs::write(dir.path().join("aaa.txt"), "x").unwrap();

        let listing = browse_directory_sync(dir.path().to_str(), dir.path(), BrowseOptions::default()).unwrap();

        assert_eq!(names(&listing), vec!["Alpha", "beta", "Delta", "gamma"]);
        assert!(listing.entries.iter().all(|e| e.is_dir && !e.is_symlink));
        assert_eq!(listing.path, canonical(dir.path()));
        assert_eq!(listing.entries[0].path, format!("{}/Alpha", canonical(dir.path())));
    }

    #[test]
    fn include_files_lists_regular_files_after_directories() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir(dir.path().join("zeta")).unwrap();
        fs::write(dir.path().join("Apple.md"), "x").unwrap();

        let options = BrowseOptions {
            include_files: true,
            ..BrowseOptions::default()
        };
        let listing = browse_directory_sync(dir.path().to_str(), dir.path(), options).unwrap();

        assert_eq!(names(&listing), vec!["zeta", "Apple.md"]);
        assert!(!listing.entries[1].is_dir);
    }

    #[test]
    fn hides_dot_folders_unless_requested() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir(dir.path().join(".git")).unwrap();
        fs::create_dir(dir.path().join("src")).unwrap();

        let hidden_off = browse_directory_sync(dir.path().to_str(), dir.path(), BrowseOptions::default()).unwrap();
        assert_eq!(names(&hidden_off), vec!["src"]);

        let options = BrowseOptions {
            include_hidden: true,
            ..BrowseOptions::default()
        };
        let hidden_on = browse_directory_sync(dir.path().to_str(), dir.path(), options).unwrap();
        assert_eq!(names(&hidden_on), vec![".git", "src"]);
    }

    #[cfg(unix)]
    #[test]
    fn follows_directory_symlinks_and_skips_file_and_broken_links() {
        let dir = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("file.txt"), "x").unwrap();
        std::os::unix::fs::symlink(target.path(), dir.path().join("linked")).unwrap();
        std::os::unix::fs::symlink(dir.path().join("file.txt"), dir.path().join("file-link")).unwrap();
        std::os::unix::fs::symlink(dir.path().join("missing"), dir.path().join("broken")).unwrap();

        let listing = browse_directory_sync(dir.path().to_str(), dir.path(), BrowseOptions::default()).unwrap();

        assert_eq!(names(&listing), vec!["linked"]);
        let linked = &listing.entries[0];
        assert!(linked.is_dir);
        assert!(linked.is_symlink);
        // The entry keeps the link's own path; browsing it resolves the target.
        assert_eq!(linked.path, format!("{}/linked", canonical(dir.path())));
        let inside = browse_directory_sync(Some(&linked.path), dir.path(), BrowseOptions::default()).unwrap();
        assert_eq!(inside.path, canonical(target.path()));
    }

    #[cfg(unix)]
    #[test]
    fn unreadable_child_is_still_listed_because_grandchildren_are_not_read() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let locked = dir.path().join("locked");
        fs::create_dir(&locked).unwrap();
        fs::create_dir(locked.join("inner")).unwrap();
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();

        let result = browse_directory_sync(dir.path().to_str(), dir.path(), BrowseOptions::default());
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();

        assert_eq!(names(&result.unwrap()), vec!["locked"]);
    }

    #[cfg(unix)]
    #[test]
    fn permission_denied_mentions_macos_privacy_settings() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let locked = dir.path().join("locked");
        fs::create_dir(&locked).unwrap();
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();
        // Root ignores mode bits; the case is then not reproducible here.
        let readable = fs::read_dir(&locked).is_ok();

        let result = browse_directory_sync(locked.to_str(), dir.path(), BrowseOptions::default());
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();

        if readable {
            return;
        }
        match result {
            Err(BrowseError::AccessDenied(message)) => {
                assert!(message.contains("macOS privacy settings"), "{message}");
                assert!(message.contains("locked"), "{message}");
            }
            other => panic!("expected AccessDenied, got {other:?}"),
        }
    }

    #[test]
    fn empty_missing_and_tilde_paths_resolve_to_home() {
        let home = tempfile::tempdir().unwrap();
        fs::create_dir(home.path().join("code")).unwrap();

        for raw in [None, Some(""), Some("   "), Some("~"), Some("~/")] {
            let listing = browse_directory_sync(raw, home.path(), BrowseOptions::default()).unwrap();
            assert_eq!(listing.path, canonical(home.path()), "input {raw:?}");
            assert_eq!(listing.home, canonical(home.path()));
        }

        let listing = browse_directory_sync(Some("~/code"), home.path(), BrowseOptions::default()).unwrap();
        assert_eq!(listing.path, canonical(&home.path().join("code")));
        assert_eq!(listing.parent.as_deref(), Some(canonical(home.path()).as_str()));
    }

    #[test]
    fn rejects_relative_and_other_user_tilde_paths() {
        let home = tempfile::tempdir().unwrap();
        for raw in ["relative/path", "~someone/code"] {
            match browse_directory_sync(Some(raw), home.path(), BrowseOptions::default()) {
                Err(BrowseError::InvalidPath(_)) => {}
                other => panic!("expected InvalidPath for {raw}, got {other:?}"),
            }
        }
    }

    #[test]
    fn missing_path_and_file_path_give_distinct_errors() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("notes.md");
        fs::write(&file, "x").unwrap();

        match browse_directory_sync(dir.path().join("nope").to_str(), dir.path(), BrowseOptions::default()) {
            Err(BrowseError::NotFound(message)) => assert!(message.starts_with("Folder not found: "), "{message}"),
            other => panic!("expected NotFound, got {other:?}"),
        }
        match browse_directory_sync(file.to_str(), dir.path(), BrowseOptions::default()) {
            Err(BrowseError::NotADirectory(message)) => assert!(message.starts_with("Not a folder: "), "{message}"),
            other => panic!("expected NotADirectory, got {other:?}"),
        }
    }

    #[test]
    fn dot_dot_segments_are_canonicalized() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir(dir.path().join("a")).unwrap();
        let raw = format!("{}/a/..", dir.path().display());

        let listing = browse_directory_sync(Some(&raw), dir.path(), BrowseOptions::default()).unwrap();

        assert_eq!(listing.path, canonical(dir.path()));
    }

    #[cfg(unix)]
    #[test]
    fn filesystem_root_has_no_parent() {
        let home = tempfile::tempdir().unwrap();
        let listing = browse_directory_sync(Some("/"), home.path(), BrowseOptions::default()).unwrap();
        assert_eq!(listing.path, "/");
        assert_eq!(listing.parent, None);
    }

    #[test]
    fn shortcuts_list_home_then_existing_known_folders_in_order() {
        let home = tempfile::tempdir().unwrap();
        for name in ["Projects", "Documents", "Music"] {
            fs::create_dir(home.path().join(name)).unwrap();
        }
        fs::write(home.path().join("Desktop"), "not a folder").unwrap();

        let listing = browse_directory_sync(None, home.path(), BrowseOptions::default()).unwrap();

        let labels: Vec<&str> = listing.shortcuts.iter().map(|s| s.label.as_str()).collect();
        assert_eq!(labels, vec!["Home", "Documents", "Projects"]);
        assert_eq!(listing.shortcuts[0].path, canonical(home.path()));
        assert_eq!(listing.shortcuts[2].path, canonical(&home.path().join("Projects")));
    }
}
