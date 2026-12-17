//! Local skill discovery and LINKED import.
//!
//! "Import your skills" finds the skills a user already has from other tools
//! and links them into the library: the row keeps the path of the live source
//! directory, delivery resolves to it, and an edit in the original tool shows
//! up in Uriel. Nothing is copied.
//!
//! Source layouts (observed on a real machine, see the tests for fixtures that
//! mirror them):
//!
//! | tool          | where                                             | layout                          |
//! |---------------|---------------------------------------------------|---------------------------------|
//! | claude        | `~/.claude/skills/`                               | `<skill>/SKILL.md`              |
//! | claude-plugin | `<installPath>/skills/` per entry in `~/.claude/plugins/installed_plugins.json` | `<skill>/SKILL.md` |
//! | codex         | `~/.codex/skills/`                                | `<skill>/SKILL.md`              |
//! | hermes        | `~/.hermes/skills/`, `~/.hermes/profiles/*/skills/` | `[<category>/]<skill>/SKILL.md` |
//! | agents        | `~/.agents/`                                      | `skills/<skill>/SKILL.md`       |
//! | gemini        | `~/.gemini/skills/`                               | `<skill>/SKILL.md`              |
//!
//! Hidden directories (`.system`, `.archive`, `.hub`, ...) are tool internals
//! and are never descended into. Grok Bot keeps no skill files on disk, so it
//! is not a source.
//!
//! Everything here is blocking filesystem work; async callers run it on the
//! blocking pool.

use std::collections::BTreeSet;
use std::fs;
use std::io::Read;
use std::path::{Component, Path, PathBuf};

use sha2::{Digest, Sha256};

use crate::constants::{RESERVED_NAME_PREFIXES, SKILL_MANIFEST_FILE};
use crate::skill_service::parse_frontmatter_fields;

/// Source tool identifiers, in scan order. This is also the order that decides
/// which of two same-named, different skills keeps the plain name.
pub const SOURCE_CLAUDE: &str = "claude";
pub const SOURCE_CLAUDE_PLUGIN: &str = "claude-plugin";
pub const SOURCE_CODEX: &str = "codex";
pub const SOURCE_AGENTS: &str = "agents";
pub const SOURCE_HERMES: &str = "hermes";
pub const SOURCE_GEMINI: &str = "gemini";

/// How deep below a source root a skill may sit. Hermes nests skills in
/// category folders (`<category>/<skill>`); the others are flat.
const HERMES_MAX_DEPTH: usize = 3;
const FLAT_MAX_DEPTH: usize = 1;
const AGENTS_MAX_DEPTH: usize = 2;

/// Hashing budget per skill: past this the skill is treated as unique rather
/// than read in full on every scan.
const HASH_MAX_FILES: usize = 2000;
const HASH_MAX_BYTES: u64 = 64 * 1024 * 1024;

/// Why a skill cannot be linked. Serialised as the `unlinkableReason` strings.
pub const REASON_OUTSIDE_HOME: &str = "outside_home";
pub const REASON_IN_DATA_DIR: &str = "in_uriel_data";
pub const REASON_NOT_A_DIRECTORY: &str = "not_a_directory";
pub const REASON_RESERVED_NAME: &str = "reserved_name";
pub const REASON_INVALID_NAME: &str = "invalid_name";

/// One place skills are looked for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillSourceRoot {
    pub source_tool: &'static str,
    pub label: String,
    pub path: PathBuf,
    pub max_depth: usize,
}

/// A skill found on disk, with what is needed to decide whether it can be linked.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredSkill {
    pub name: String,
    pub description: String,
    /// The path as found (may be a symlink).
    pub path: PathBuf,
    pub source_tool: &'static str,
    /// Hash of the skill directory; `None` when it is too large to hash.
    pub content_hash: Option<String>,
    /// `Err(reason)` when it cannot be linked.
    pub linkable: Result<PathBuf, &'static str>,
}

/// Every place skills live for the given home directory.
///
/// Roots that do not exist are still returned (with the path they would have),
/// so the UI can show "not found" for a tool; plugin and profile roots exist
/// only when something is installed.
pub fn source_roots(home: &Path) -> Vec<SkillSourceRoot> {
    let mut roots = vec![SkillSourceRoot {
        source_tool: SOURCE_CLAUDE,
        label: "Claude".to_owned(),
        path: home.join(".claude").join("skills"),
        max_depth: FLAT_MAX_DEPTH,
    }];
    roots.extend(claude_plugin_roots(home));
    roots.push(SkillSourceRoot {
        source_tool: SOURCE_CODEX,
        label: "Codex".to_owned(),
        path: home.join(".codex").join("skills"),
        max_depth: FLAT_MAX_DEPTH,
    });
    roots.push(SkillSourceRoot {
        source_tool: SOURCE_AGENTS,
        label: "Agents folder".to_owned(),
        path: home.join(".agents"),
        max_depth: AGENTS_MAX_DEPTH,
    });
    roots.push(SkillSourceRoot {
        source_tool: SOURCE_HERMES,
        label: "Hermes".to_owned(),
        path: home.join(".hermes").join("skills"),
        max_depth: HERMES_MAX_DEPTH,
    });
    roots.extend(hermes_profile_roots(home));
    roots.push(SkillSourceRoot {
        source_tool: SOURCE_GEMINI,
        label: "Gemini".to_owned(),
        path: home.join(".gemini").join("skills"),
        max_depth: FLAT_MAX_DEPTH,
    });
    roots
}

/// `~/.hermes/profiles/<profile>/skills`, one root per profile, sorted.
fn hermes_profile_roots(home: &Path) -> Vec<SkillSourceRoot> {
    let profiles = home.join(".hermes").join("profiles");
    let mut names: Vec<String> = match fs::read_dir(&profiles) {
        Ok(entries) => entries
            .flatten()
            .filter(|entry| !entry.file_name().to_string_lossy().starts_with('.'))
            .filter(|entry| fs::metadata(entry.path()).map(|m| m.is_dir()).unwrap_or(false))
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect(),
        Err(_) => Vec::new(),
    };
    names.sort();
    names
        .into_iter()
        .filter(|name| profiles.join(name).join("skills").is_dir())
        .map(|name| SkillSourceRoot {
            source_tool: SOURCE_HERMES,
            label: format!("Hermes profile {name}"),
            path: profiles.join(&name).join("skills"),
            max_depth: HERMES_MAX_DEPTH,
        })
        .collect()
}

/// Installed Claude plugins: `~/.claude/plugins/installed_plugins.json` maps
/// `<plugin>@<marketplace>` to install entries, each with an `installPath`
/// whose `skills/` folder holds `<skill>/SKILL.md`. Only the installed
/// version is read, never the other cached versions.
fn claude_plugin_roots(home: &Path) -> Vec<SkillSourceRoot> {
    let manifest = home.join(".claude").join("plugins").join("installed_plugins.json");
    let Ok(text) = fs::read_to_string(&manifest) else {
        return Vec::new();
    };
    let Ok(json) = serde_json::from_str::<serde_json::Value>(&text) else {
        tracing::warn!(path = %manifest.display(), "installed_plugins.json is not valid JSON; skipping Claude plugin skills");
        return Vec::new();
    };
    let Some(plugins) = json.get("plugins").and_then(|v| v.as_object()) else {
        return Vec::new();
    };
    let mut roots = Vec::new();
    let mut seen = BTreeSet::new();
    let mut keys: Vec<&String> = plugins.keys().collect();
    keys.sort();
    for key in keys {
        let plugin_name = key.split('@').next().unwrap_or(key);
        let Some(entries) = plugins[key].as_array() else {
            continue;
        };
        for entry in entries {
            let Some(install) = entry.get("installPath").and_then(|v| v.as_str()) else {
                continue;
            };
            let skills = Path::new(install).join("skills");
            if skills.is_dir() && seen.insert(skills.clone()) {
                roots.push(SkillSourceRoot {
                    source_tool: SOURCE_CLAUDE_PLUGIN,
                    label: format!("Claude plugin {plugin_name}"),
                    path: skills,
                    max_depth: FLAT_MAX_DEPTH,
                });
            }
        }
    }
    roots
}

/// Find the skills under one root. Hidden directories are skipped, symlinked
/// directories are accepted as skills but never descended into, and the walk
/// stops at the root's depth limit and at the first `SKILL.md` on a branch.
pub fn discover_in_root(root: &SkillSourceRoot, home: &Path, data_dir: &Path) -> Vec<DiscoveredSkill> {
    let mut dirs = Vec::new();
    collect_skill_dirs(&root.path, 1, root.max_depth, &mut dirs);
    dirs.sort();
    let mut skills = Vec::new();
    for dir in dirs {
        let Ok(content) = fs::read_to_string(dir.join(SKILL_MANIFEST_FILE)) else {
            continue;
        };
        let Some((name, description)) = parse_frontmatter_fields(&content) else {
            continue;
        };
        let name = if name.is_empty() {
            dir.file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default()
        } else {
            name
        };
        let linkable = check_linkable(&dir, &name, home, data_dir);
        let content_hash = match &linkable {
            Ok(real) => hash_skill_dir(real),
            Err(_) => None,
        };
        skills.push(DiscoveredSkill {
            name,
            description,
            path: dir,
            source_tool: root.source_tool,
            content_hash,
            linkable,
        });
    }
    skills.sort_by(|a, b| a.name.cmp(&b.name).then_with(|| a.path.cmp(&b.path)));
    skills
}

fn collect_skill_dirs(dir: &Path, depth: usize, max_depth: usize, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let path = entry.path();
        // `metadata` follows a symlink: a link to a skill directory is a skill.
        let Ok(meta) = fs::metadata(&path) else {
            continue; // dangling link or unreadable
        };
        if !meta.is_dir() {
            continue;
        }
        if path.join(SKILL_MANIFEST_FILE).is_file() {
            out.push(path);
            continue;
        }
        let is_link = entry.file_type().map(|t| t.is_symlink()).unwrap_or(false);
        if !is_link && depth < max_depth {
            collect_skill_dirs(&path, depth + 1, max_depth, out);
        }
    }
}

/// Can this skill directory be linked? Returns the canonical live directory.
///
/// The directory must resolve (through any symlinks) to a real directory under
/// the user's home, and not into Uriel's own data. A symlink inside home that
/// stays inside home is fine; one that leaves it is refused. The name must be
/// a usable library name.
pub fn check_linkable(dir: &Path, name: &str, home: &Path, data_dir: &Path) -> Result<PathBuf, &'static str> {
    check_name(name)?;
    let real = fs::canonicalize(dir).map_err(|_| REASON_NOT_A_DIRECTORY)?;
    if !real.is_dir() || !real.join(SKILL_MANIFEST_FILE).is_file() {
        return Err(REASON_NOT_A_DIRECTORY);
    }
    let home = fs::canonicalize(home).map_err(|_| REASON_OUTSIDE_HOME)?;
    if real == home || !real.starts_with(&home) {
        return Err(REASON_OUTSIDE_HOME);
    }
    if let Ok(data) = fs::canonicalize(data_dir)
        && real.starts_with(&data)
    {
        return Err(REASON_IN_DATA_DIR);
    }
    Ok(real)
}

/// Library name rules for imports: no path separators or `..`, and none of the
/// reserved prefixes (`aion-`, `internal-`, `builtin-`, `system-`) that
/// third-party content cannot use.
pub fn check_name(name: &str) -> Result<(), &'static str> {
    if name.is_empty() || name.contains('/') || name.contains('\\') || name.contains("..") {
        return Err(REASON_INVALID_NAME);
    }
    let lower = name.to_ascii_lowercase();
    if RESERVED_NAME_PREFIXES.iter().any(|prefix| lower.starts_with(prefix)) {
        return Err(REASON_RESERVED_NAME);
    }
    Ok(())
}

/// Is `requested` lexically inside one of `roots` (no `..` tricks)? This is
/// checked on the path as the client sent it, before symlinks are resolved,
/// because a skill inside a root may legitimately be a link to elsewhere in
/// home.
pub fn is_under_a_root(requested: &Path, tool: &str, roots: &[SkillSourceRoot]) -> bool {
    if !requested.is_absolute() || requested.components().any(|c| matches!(c, Component::ParentDir)) {
        return false;
    }
    roots
        .iter()
        .any(|root| root.source_tool == tool && requested != root.path && requested.starts_with(&root.path))
}

/// SHA-256 over a skill directory: relative paths and file bytes, sorted.
/// Symlinks inside the skill hash as their target text rather than being
/// followed. Editor/OS litter and caches are ignored. `None` when over budget.
pub fn hash_skill_dir(dir: &Path) -> Option<String> {
    let mut files = Vec::new();
    collect_hash_files(dir, dir, &mut files, 0)?;
    files.sort();
    let mut hasher = Sha256::new();
    let mut total = 0u64;
    for rel in files {
        let full = dir.join(&rel);
        hasher.update(rel.to_string_lossy().as_bytes());
        hasher.update([0]);
        let meta = fs::symlink_metadata(&full).ok()?;
        if meta.file_type().is_symlink() {
            hasher.update(b"L:");
            hasher.update(fs::read_link(&full).ok()?.to_string_lossy().as_bytes());
        } else {
            total += meta.len();
            if total > HASH_MAX_BYTES {
                return None;
            }
            let mut file = fs::File::open(&full).ok()?;
            let mut buf = [0u8; 16 * 1024];
            loop {
                let n = file.read(&mut buf).ok()?;
                if n == 0 {
                    break;
                }
                hasher.update(&buf[..n]);
            }
        }
        hasher.update([0]);
    }
    Some(hex::encode(hasher.finalize()))
}

fn collect_hash_files(root: &Path, dir: &Path, out: &mut Vec<PathBuf>, depth: usize) -> Option<()> {
    if depth > 12 {
        return Some(());
    }
    for entry in fs::read_dir(dir).ok()?.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if matches!(name.as_str(), ".DS_Store" | ".git" | "node_modules" | "__pycache__") || name.ends_with(".pyc") {
            continue;
        }
        let file_type = entry.file_type().ok()?;
        let path = entry.path();
        if file_type.is_dir() {
            collect_hash_files(root, &path, out, depth + 1)?;
        } else {
            out.push(path.strip_prefix(root).ok()?.to_path_buf());
            if out.len() > HASH_MAX_FILES {
                return None;
            }
        }
    }
    Some(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    fn write_skill(dir: &Path, name: &str, body: &str) {
        fs::create_dir_all(dir).unwrap();
        fs::write(
            dir.join("SKILL.md"),
            format!("---\nname: {name}\ndescription: about {name}\n---\n{body}\n"),
        )
        .unwrap();
    }

    fn home() -> (TempDir, PathBuf, PathBuf) {
        let tmp = TempDir::new().unwrap();
        let home = fs::canonicalize(tmp.path()).unwrap().join("home");
        let data = home.join("uriel-data");
        fs::create_dir_all(&data).unwrap();
        (tmp, home, data)
    }

    fn names(skills: &[DiscoveredSkill]) -> Vec<String> {
        skills.iter().map(|s| s.name.clone()).collect()
    }

    fn root_for<'a>(roots: &'a [SkillSourceRoot], tool: &str, label: &str) -> &'a SkillSourceRoot {
        roots
            .iter()
            .find(|r| r.source_tool == tool && r.label == label)
            .unwrap_or_else(|| panic!("no root {tool}/{label} in {roots:?}"))
    }

    #[test]
    fn claude_codex_and_gemini_are_flat_and_skip_hidden_dirs() {
        let (_t, home, data) = home();
        write_skill(&home.join(".claude/skills/alpha"), "alpha", "a");
        write_skill(&home.join(".claude/skills/.hidden"), "hidden", "h");
        // Claude's cloud-sync bucket is deeper than the flat layout: not scanned.
        write_skill(&home.join(".claude/skills/synced/uuid/morning"), "morning", "m");
        write_skill(&home.join(".codex/skills/beta"), "beta", "b");
        // Codex bundles its own skills under `.system`: a tool internal.
        write_skill(&home.join(".codex/skills/.system/imagegen"), "imagegen", "i");
        write_skill(&home.join(".gemini/skills/gamma"), "gamma", "g");

        let roots = source_roots(&home);
        let claude = discover_in_root(root_for(&roots, SOURCE_CLAUDE, "Claude"), &home, &data);
        assert_eq!(names(&claude), ["alpha"]);
        let codex = discover_in_root(root_for(&roots, SOURCE_CODEX, "Codex"), &home, &data);
        assert_eq!(names(&codex), ["beta"]);
        let gemini = discover_in_root(root_for(&roots, SOURCE_GEMINI, "Gemini"), &home, &data);
        assert_eq!(names(&gemini), ["gamma"]);
        assert!(claude[0].linkable.is_ok());
        assert_eq!(claude[0].source_tool, "claude");
    }

    #[test]
    fn agents_folder_reads_skills_subdir_and_ignores_the_lock_file() {
        let (_t, home, data) = home();
        write_skill(&home.join(".agents/skills/stripe-docs"), "stripe-docs", "s");
        fs::write(home.join(".agents/.skill-lock.json"), "{}").unwrap();
        let roots = source_roots(&home);
        let found = discover_in_root(root_for(&roots, SOURCE_AGENTS, "Agents folder"), &home, &data);
        assert_eq!(names(&found), ["stripe-docs"]);
    }

    #[test]
    fn hermes_finds_flat_and_category_nested_skills_and_skips_archive() {
        let (_t, home, data) = home();
        write_skill(
            &home.join(".hermes/skills/higgsfield-generate"),
            "higgsfield-generate",
            "flat",
        );
        write_skill(&home.join(".hermes/skills/productivity/pdf"), "pdf", "nested");
        write_skill(
            &home.join(".hermes/skills/autonomous-ai-agents/codex"),
            "codex",
            "nested",
        );
        // Too deep: category/sub/skill/inner is beyond the depth limit.
        write_skill(&home.join(".hermes/skills/a/b/c/deep"), "deep", "x");
        write_skill(&home.join(".hermes/skills/.archive/old"), "old", "archived");
        write_skill(
            &home.join(".hermes/profiles/scribe/skills/notes/scribe-notes"),
            "scribe-notes",
            "p",
        );
        write_skill(
            &home.join(".hermes/profiles/atlas/skills/atlas-only"),
            "atlas-only",
            "p",
        );
        // A profile with no skills folder is not a root.
        fs::create_dir_all(home.join(".hermes/profiles/empty")).unwrap();

        let roots = source_roots(&home);
        let main = discover_in_root(root_for(&roots, SOURCE_HERMES, "Hermes"), &home, &data);
        assert_eq!(names(&main), ["codex", "higgsfield-generate", "pdf"]);
        let scribe = discover_in_root(root_for(&roots, SOURCE_HERMES, "Hermes profile scribe"), &home, &data);
        assert_eq!(names(&scribe), ["scribe-notes"]);
        let atlas = discover_in_root(root_for(&roots, SOURCE_HERMES, "Hermes profile atlas"), &home, &data);
        assert_eq!(names(&atlas), ["atlas-only"]);
        assert!(roots.iter().all(|r| r.label != "Hermes profile empty"));
    }

    #[test]
    fn claude_plugin_skills_come_from_the_installed_path_only() {
        let (_t, home, data) = home();
        let cache = home.join(".claude/plugins/cache/market/stripe");
        write_skill(&cache.join("2.0.0/skills/stripe-pay"), "stripe-pay", "new");
        write_skill(
            &cache.join("1.0.0/skills/stripe-old"),
            "stripe-old",
            "stale cached version",
        );
        fs::write(
            home.join(".claude/plugins/installed_plugins.json"),
            format!(
                r#"{{"version":2,"plugins":{{"stripe@market":[{{"scope":"user","installPath":"{}","version":"2.0.0"}}],
                   "gone@market":[{{"installPath":"{}/nope"}}]}}}}"#,
                cache.join("2.0.0").display(),
                cache.display()
            ),
        )
        .unwrap();
        let roots = source_roots(&home);
        let plugin = root_for(&roots, SOURCE_CLAUDE_PLUGIN, "Claude plugin stripe");
        let found = discover_in_root(plugin, &home, &data);
        assert_eq!(names(&found), ["stripe-pay"]);
        assert!(roots.iter().all(|r| r.label != "Claude plugin gone"));
    }

    #[test]
    fn malformed_plugin_manifest_yields_no_plugin_roots() {
        let (_t, home, _data) = home();
        fs::create_dir_all(home.join(".claude/plugins")).unwrap();
        fs::write(home.join(".claude/plugins/installed_plugins.json"), "not json").unwrap();
        assert!(
            source_roots(&home)
                .iter()
                .all(|r| r.source_tool != SOURCE_CLAUDE_PLUGIN)
        );
    }

    #[cfg(unix)]
    #[test]
    fn symlink_inside_home_is_linkable_and_resolves_to_the_target() {
        let (_t, home, data) = home();
        write_skill(&home.join("projects/real-skill"), "real-skill", "r");
        fs::create_dir_all(home.join(".claude/skills")).unwrap();
        std::os::unix::fs::symlink(home.join("projects/real-skill"), home.join(".claude/skills/real-skill")).unwrap();
        let roots = source_roots(&home);
        let found = discover_in_root(root_for(&roots, SOURCE_CLAUDE, "Claude"), &home, &data);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].linkable, Ok(home.join("projects/real-skill")));
    }

    #[cfg(unix)]
    #[test]
    fn symlink_that_escapes_home_is_found_but_refused() {
        let tmp = TempDir::new().unwrap();
        let base = fs::canonicalize(tmp.path()).unwrap();
        let home = base.join("home");
        let data = home.join("data");
        fs::create_dir_all(&data).unwrap();
        let outside = base.join("elsewhere/evil");
        write_skill(&outside, "evil", "e");
        fs::create_dir_all(home.join(".claude/skills")).unwrap();
        std::os::unix::fs::symlink(&outside, home.join(".claude/skills/evil")).unwrap();

        let roots = source_roots(&home);
        let found = discover_in_root(root_for(&roots, SOURCE_CLAUDE, "Claude"), &home, &data);
        assert_eq!(names(&found), ["evil"]);
        assert_eq!(found[0].linkable, Err(REASON_OUTSIDE_HOME));
        assert!(found[0].content_hash.is_none(), "refused skills are not read");
    }

    #[cfg(unix)]
    #[test]
    fn symlinked_category_dirs_are_not_followed() {
        let (_t, home, data) = home();
        write_skill(&home.join("elsewhere/cat/inner"), "inner", "i");
        fs::create_dir_all(home.join(".hermes/skills")).unwrap();
        std::os::unix::fs::symlink(home.join("elsewhere/cat"), home.join(".hermes/skills/cat")).unwrap();
        let roots = source_roots(&home);
        assert!(discover_in_root(root_for(&roots, SOURCE_HERMES, "Hermes"), &home, &data).is_empty());
    }

    #[test]
    fn paths_inside_uriels_data_dir_are_refused() {
        let (_t, home, data) = home();
        write_skill(&data.join("skills/mine"), "mine", "m");
        assert_eq!(
            check_linkable(&data.join("skills/mine"), "mine", &home, &data),
            Err(REASON_IN_DATA_DIR)
        );
    }

    #[test]
    fn reserved_and_invalid_names_are_refused() {
        let (_t, home, data) = home();
        write_skill(&home.join("s/aion-thing"), "aion-thing", "x");
        for (name, reason) in [
            ("aion-thing", REASON_RESERVED_NAME),
            ("Builtin-x", REASON_RESERVED_NAME),
            ("system-y", REASON_RESERVED_NAME),
            ("internal-z", REASON_RESERVED_NAME),
            ("a/b", REASON_INVALID_NAME),
            ("..", REASON_INVALID_NAME),
            ("", REASON_INVALID_NAME),
        ] {
            assert_eq!(
                check_linkable(&home.join("s/aion-thing"), name, &home, &data),
                Err(reason),
                "{name}"
            );
        }
        assert!(check_name("pdf").is_ok());
    }

    #[test]
    fn requested_paths_must_sit_under_a_root_of_the_claimed_tool() {
        let (_t, home, _data) = home();
        let roots = source_roots(&home);
        let ok = home.join(".codex/skills/x");
        assert!(is_under_a_root(&ok, "codex", &roots));
        assert!(!is_under_a_root(&ok, "claude", &roots), "wrong tool");
        assert!(!is_under_a_root(&home.join("Documents/x"), "codex", &roots));
        assert!(!is_under_a_root(
            &home.join(".codex/skills/../../Documents/x"),
            "codex",
            &roots
        ));
        assert!(
            !is_under_a_root(&home.join(".codex/skills"), "codex", &roots),
            "the root itself"
        );
        assert!(!is_under_a_root(Path::new("relative/x"), "codex", &roots));
    }

    #[test]
    fn hash_is_stable_content_based_and_ignores_litter() {
        let (_t, home, _data) = home();
        write_skill(&home.join("a/s"), "s", "same");
        write_skill(&home.join("b/s"), "s", "same");
        fs::write(home.join("b/s/.DS_Store"), "junk").unwrap();
        fs::create_dir_all(home.join("b/s/__pycache__")).unwrap();
        fs::write(home.join("b/s/__pycache__/x.pyc"), "junk").unwrap();
        assert_eq!(hash_skill_dir(&home.join("a/s")), hash_skill_dir(&home.join("b/s")));
        fs::write(home.join("b/s/extra.md"), "more").unwrap();
        assert_ne!(hash_skill_dir(&home.join("a/s")), hash_skill_dir(&home.join("b/s")));
    }
}
