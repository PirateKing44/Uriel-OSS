//! Scan this computer for other tools' skills and link them into the library.
//!
//! Layered on [`crate::skill_link`] (discovery, path rules, hashing). This
//! module owns the library side: which scanned skill is already imported, how
//! byte-identical skills from several sources become one entry, how different
//! skills with the same name stay apart (`<name>-<source>`), and the upsert of
//! the linked row.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};

use aionui_api_types::{
    FailedLocalSkillDto, ImportLocalSkillsResponse, ImportedLocalSkillDto, LocalSkillDto, LocalSkillImportStatus,
    LocalSkillRef, LocalSkillSourceDto, MissingLinkedSkillDto, OnboardingScanResponse, SKILL_SOURCE_TOOLS,
};
use aionui_db::{CreateSkillImportRecordParams, ISkillRepository, SkillRow, UpsertLinkedSkillParams};
use tracing::{info, warn};

use crate::error::ExtensionError;
use crate::skill_link::{
    DiscoveredSkill, SOURCE_HERMES, SkillSourceRoot, check_linkable, discover_in_root, hash_skill_dir, is_under_a_root,
    source_roots,
};
use crate::skill_service::{SkillPaths, parse_frontmatter_fields};

const REASON_UNKNOWN_SOURCE: &str = "unknown_source";
const REASON_INVALID_SKILL: &str = "invalid_skill";
const REASON_NOT_LINKABLE: &str = "not_linkable";

/// The sources a linked library row lists, primary first. Rows written before
/// `link_sources` existed fall back to their single path.
pub fn row_link_sources(row: &SkillRow) -> Vec<LocalSkillRef> {
    if let Some(json) = row.link_sources.as_deref()
        && let Ok(parsed) = serde_json::from_str::<Vec<LocalSkillRef>>(json)
        && !parsed.is_empty()
    {
        return parsed;
    }
    match row.link_source_tool.as_deref() {
        Some(tool) => vec![LocalSkillRef {
            source_tool: tool.to_owned(),
            path: row.path.clone(),
        }],
        None => Vec::new(),
    }
}

/// A linked row whose every source directory is gone.
pub fn row_is_missing(row: &SkillRow) -> bool {
    row.link_source_tool.is_some() && !row_link_sources(row).iter().any(|s| Path::new(&s.path).is_dir())
}

/// The live directory a linked row should be delivered from: the primary path
/// if it is still there, otherwise the first other source that is.
pub fn row_live_dir(row: &SkillRow) -> Option<PathBuf> {
    let primary = PathBuf::from(&row.path);
    if primary.is_dir() {
        return Some(primary);
    }
    row_link_sources(row)
        .into_iter()
        .map(|s| PathBuf::from(s.path))
        .find(|p| p.is_dir())
}

/// One scanned skill that can be linked, normalised for planning.
#[derive(Debug, Clone)]
struct Candidate {
    tool: String,
    /// Canonical live directory.
    real: PathBuf,
    name: String,
    description: String,
    hash: Option<String>,
}

/// Library state the planner needs.
struct LibraryView {
    /// Every active library name (builtin, copied and linked).
    names: BTreeSet<String>,
    linked: Vec<SkillRow>,
}

impl LibraryView {
    async fn load(repo: &dyn ISkillRepository, user_id: &str) -> Result<Self, ExtensionError> {
        let rows = repo.list_for_user(user_id).await?;
        let names = rows.iter().map(|r| r.name.clone()).collect();
        let linked = rows
            .into_iter()
            .filter(|r| r.user_id.as_deref() == Some(user_id) && r.link_source_tool.is_some())
            .collect();
        Ok(Self { names, linked })
    }
}

/// A set of candidates that become one library entry.
struct Group {
    members: Vec<usize>,
    base_name: String,
    final_name: String,
    /// The existing linked row this group merges into.
    existing: Option<SkillRow>,
}

fn plan(cands: &[Candidate], library: &LibraryView) -> Vec<Group> {
    // 1. Group byte-identical skills (same hash and name), or the same
    //    directory reached twice.
    let mut groups: Vec<Group> = Vec::new();
    for (i, cand) in cands.iter().enumerate() {
        let same = groups.iter_mut().find(|g| {
            let first = &cands[g.members[0]];
            first.real == cand.real || (first.hash.is_some() && first.hash == cand.hash && first.name == cand.name)
        });
        match same {
            Some(group) => group.members.push(i),
            None => groups.push(Group {
                members: vec![i],
                base_name: cand.name.clone(),
                final_name: String::new(),
                existing: None,
            }),
        }
    }

    // 2. Name each group: merge into an existing linked row when it holds the
    //    same content or one of the same directories; otherwise keep the plain
    //    name unless a different skill already has it.
    let mut taken = library.names.clone();
    for group in &mut groups {
        let first = &cands[group.members[0]];
        let matching = library.linked.iter().find(|row| {
            let sources = row_link_sources(row);
            group
                .members
                .iter()
                .any(|&m| sources.iter().any(|s| Path::new(&s.path) == cands[m].real))
                || (first.hash.is_some() && row.content_hash == first.hash)
        });
        if let Some(row) = matching {
            group.final_name = row.name.clone();
            group.existing = Some(row.clone());
            taken.insert(row.name.clone());
            continue;
        }
        let mut name = group.base_name.clone();
        if taken.contains(&name) {
            name = format!("{}-{}", group.base_name, first.tool);
            let mut n = 2;
            while taken.contains(&name) {
                name = format!("{}-{}-{n}", group.base_name, first.tool);
                n += 1;
            }
        }
        taken.insert(name.clone());
        group.final_name = name;
    }
    groups
}

fn to_ref(cand: &Candidate) -> LocalSkillRef {
    LocalSkillRef {
        source_tool: cand.tool.clone(),
        path: cand.real.to_string_lossy().into_owned(),
    }
}

fn from_discovered(skill: &DiscoveredSkill) -> Option<Candidate> {
    let real = skill.linkable.as_ref().ok()?.clone();
    Some(Candidate {
        tool: skill.source_tool.to_owned(),
        real,
        name: skill.name.clone(),
        description: skill.description.clone(),
        hash: skill.content_hash.clone(),
    })
}

/// Scan every source for skills, without importing anything.
pub async fn onboarding_scan_for_user(
    paths: &SkillPaths,
    repo: &dyn ISkillRepository,
    user_id: &str,
    home: &Path,
) -> Result<OnboardingScanResponse, ExtensionError> {
    let (home_owned, data_dir) = (home.to_path_buf(), paths.data_dir.clone());
    let discovered: Vec<(SkillSourceRoot, Vec<DiscoveredSkill>)> = tokio::task::spawn_blocking(move || {
        source_roots(&home_owned)
            .into_iter()
            .map(|root| {
                let skills = if root.path.is_dir() {
                    discover_in_root(&root, &home_owned, &data_dir)
                } else {
                    Vec::new()
                };
                (root, skills)
            })
            .collect()
    })
    .await
    .map_err(|e| ExtensionError::Io(std::io::Error::other(e.to_string())))?;

    let library = LibraryView::load(repo, user_id).await?;

    // Plan over every linkable skill at once so names resolve exactly as an
    // "import all" would: first in scan order keeps the plain name.
    let mut cands = Vec::new();
    let mut index_of: HashMap<(usize, usize), usize> = HashMap::new();
    for (ri, (_, skills)) in discovered.iter().enumerate() {
        for (si, skill) in skills.iter().enumerate() {
            if let Some(cand) = from_discovered(skill) {
                index_of.insert((ri, si), cands.len());
                cands.push(cand);
            }
        }
    }
    let groups = plan(&cands, &library);
    let mut group_of: HashMap<usize, usize> = HashMap::new();
    for (gi, group) in groups.iter().enumerate() {
        for &m in &group.members {
            group_of.insert(m, gi);
        }
    }

    let mut sources = Vec::new();
    for (ri, (root, skills)) in discovered.iter().enumerate() {
        let mut dtos = Vec::new();
        for (si, skill) in skills.iter().enumerate() {
            let (linkable, reason) = match &skill.linkable {
                Ok(_) => (true, None),
                Err(reason) => (false, Some((*reason).to_owned())),
            };
            let (status, import_as) = match index_of.get(&(ri, si)) {
                Some(ci) => {
                    let group = &groups[group_of[ci]];
                    let already = group.existing.as_ref().is_some_and(|row| {
                        row_link_sources(row)
                            .iter()
                            .any(|s| Path::new(&s.path) == cands[*ci].real)
                    });
                    let status = if already {
                        LocalSkillImportStatus::Imported
                    } else if group.existing.is_none() && group.final_name != group.base_name {
                        LocalSkillImportStatus::Conflict
                    } else {
                        LocalSkillImportStatus::New
                    };
                    (status, group.final_name.clone())
                }
                None => (LocalSkillImportStatus::New, skill.name.clone()),
            };
            dtos.push(LocalSkillDto {
                name: skill.name.clone(),
                description: skill.description.clone(),
                path: skill.path.to_string_lossy().into_owned(),
                source_tool: skill.source_tool.to_owned(),
                linkable,
                unlinkable_reason: reason,
                import_status: status,
                import_as,
                may_need_hermes_tools: skill.source_tool == SOURCE_HERMES,
            });
        }
        sources.push(LocalSkillSourceDto {
            source_tool: root.source_tool.to_owned(),
            label: root.label.clone(),
            path: root.path.to_string_lossy().into_owned(),
            exists: root.path.is_dir(),
            skills: dtos,
        });
    }

    let missing = library
        .linked
        .iter()
        .filter(|row| row_is_missing(row))
        .map(|row| MissingLinkedSkillDto {
            name: row.name.clone(),
            source_tool: row.link_source_tool.clone().unwrap_or_default(),
            path: row.path.clone(),
        })
        .collect();

    Ok(OnboardingScanResponse { sources, missing })
}

/// Link the requested skills into the library.
pub async fn import_local_skills_for_user(
    paths: &SkillPaths,
    repo: &dyn ISkillRepository,
    user_id: &str,
    home: &Path,
    requested: &[LocalSkillRef],
) -> Result<ImportLocalSkillsResponse, ExtensionError> {
    let roots = source_roots(home);
    let mut failed = Vec::new();
    let mut cands: Vec<Candidate> = Vec::new();

    for req in requested {
        let fail = |code: &str, message: String| FailedLocalSkillDto {
            source_tool: req.source_tool.clone(),
            path: req.path.clone(),
            code: code.to_owned(),
            message,
        };
        if !SKILL_SOURCE_TOOLS.contains(&req.source_tool.as_str()) {
            failed.push(fail(
                REASON_UNKNOWN_SOURCE,
                format!("'{}' is not a skill source", req.source_tool),
            ));
            continue;
        }
        let path = PathBuf::from(&req.path);
        if !is_under_a_root(&path, &req.source_tool, &roots) {
            failed.push(fail(
                REASON_UNKNOWN_SOURCE,
                "the path is not inside that tool's skills folder".to_owned(),
            ));
            continue;
        }
        let info = read_info(&path).await;
        let Some((name, description)) = info else {
            failed.push(fail(
                REASON_INVALID_SKILL,
                "SKILL.md is missing or has no frontmatter".to_owned(),
            ));
            continue;
        };
        let (check_path, check_name, check_home, check_data) =
            (path.clone(), name.clone(), home.to_path_buf(), paths.data_dir.clone());
        let linkable = tokio::task::spawn_blocking(move || {
            check_linkable(&check_path, &check_name, &check_home, &check_data).map(|real| {
                let hash = hash_skill_dir(&real);
                (real, hash)
            })
        })
        .await
        .map_err(|e| ExtensionError::Io(std::io::Error::other(e.to_string())))?;
        match linkable {
            Ok((real, hash)) => cands.push(Candidate {
                tool: req.source_tool.clone(),
                real,
                name,
                description,
                hash,
            }),
            Err(reason) => {
                warn!(path = %req.path, reason, "refusing to link skill");
                let code = if reason == crate::skill_link::REASON_RESERVED_NAME
                    || reason == crate::skill_link::REASON_INVALID_NAME
                {
                    reason
                } else {
                    REASON_NOT_LINKABLE
                };
                failed.push(fail(code, format!("cannot link this skill: {reason}")));
            }
        }
    }

    let library = LibraryView::load(repo, user_id).await?;
    let groups = plan(&cands, &library);
    let operation_id = aionui_common::generate_prefixed_id("skillimp");
    let mut imported = Vec::new();

    for group in groups {
        let members: Vec<&Candidate> = group.members.iter().map(|&m| &cands[m]).collect();
        let first = members[0];
        let mut sources: Vec<LocalSkillRef> = group.existing.as_ref().map(row_link_sources).unwrap_or_default();
        for member in &members {
            let r = to_ref(member);
            if !sources.contains(&r) {
                sources.push(r);
            }
        }
        // Primary: the existing one while it is alive, else the first source that is.
        let primary = group
            .existing
            .as_ref()
            .and_then(row_live_dir)
            .map(|p| p.to_string_lossy().into_owned())
            .filter(|p| sources.iter().any(|s| &s.path == p))
            .or_else(|| {
                sources
                    .iter()
                    .find(|s| Path::new(&s.path).is_dir())
                    .map(|s| s.path.clone())
            })
            .unwrap_or_else(|| sources[0].path.clone());
        let primary_tool = sources
            .iter()
            .find(|s| s.path == primary)
            .map(|s| s.source_tool.clone())
            .unwrap_or_else(|| first.tool.clone());
        let sources_json =
            serde_json::to_string(&sources).map_err(|e| ExtensionError::Io(std::io::Error::other(e.to_string())))?;
        let hash = first
            .hash
            .clone()
            .or_else(|| group.existing.as_ref().and_then(|r| r.content_hash.clone()));
        let enabled_for_all = group.existing.as_ref().map(|r| r.enabled_for_all).unwrap_or(true);

        let row = repo
            .upsert_linked_for_user(
                user_id,
                UpsertLinkedSkillParams {
                    name: &group.final_name,
                    description: Some(&first.description),
                    path: &primary,
                    link_source_tool: &primary_tool,
                    link_sources: &sources_json,
                    content_hash: hash.as_deref(),
                    enabled_for_all,
                },
            )
            .await?;
        for member in &members {
            let real = member.real.to_string_lossy();
            if let Err(err) = repo
                .create_import_record_for_user(
                    user_id,
                    CreateSkillImportRecordParams {
                        operation_id: &operation_id,
                        source_label: &member.tool,
                        source_path: Some(&real),
                        source_name: &member.name,
                        skill_id: Some(&row.id),
                        skill_name: Some(&row.name),
                        status: "imported",
                        error_code: None,
                        error_path: None,
                        actual_bytes: None,
                        limit_bytes: None,
                        line: None,
                        column: None,
                    },
                )
                .await
            {
                warn!(skill = %row.name, error = %err, "could not record linked skill import");
            }
        }
        info!(
            skill = %row.name,
            sources = sources.len(),
            renamed = group.existing.is_none() && group.final_name != group.base_name,
            "linked skill imported"
        );
        imported.push(ImportedLocalSkillDto {
            renamed: group.existing.is_none() && group.final_name != group.base_name,
            name: row.name,
            sources,
        });
    }

    Ok(ImportLocalSkillsResponse { imported, failed })
}

async fn read_info(dir: &Path) -> Option<(String, String)> {
    let content = tokio::fs::read_to_string(dir.join(crate::constants::SKILL_MANIFEST_FILE))
        .await
        .ok()?;
    let (name, description) = parse_frontmatter_fields(&content)?;
    let name = if name.is_empty() {
        dir.file_name()?.to_string_lossy().into_owned()
    } else {
        name
    };
    Some((name, description))
}
