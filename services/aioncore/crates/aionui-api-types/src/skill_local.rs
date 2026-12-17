//! "Import your skills": skills already on this computer, from Claude, Codex,
//! Hermes, Claude plugins, the shared agents folder and Gemini.
//!
//! `GET /api/skills/onboarding-scan` lists them without importing anything;
//! `POST /api/skills/import-local` LINKS the chosen ones into the library, so
//! the library row points at the live source directory and edits in the
//! original tool show up in Uriel. JSON is camelCase.

use serde::{Deserialize, Serialize};

/// The tools skills are discovered in. Serialised as the strings the library
/// records in `source_tool`.
pub const SKILL_SOURCE_TOOLS: &[&str] = &["claude", "codex", "hermes", "claude-plugin", "agents", "gemini"];

/// Where a scanned skill stands against the library.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum LocalSkillImportStatus {
    /// Not in the library yet.
    New,
    /// Already linked: this exact directory is one of a library skill's sources.
    Imported,
    /// A different skill already uses this name; importing saves it as
    /// `<name>-<source>`.
    Conflict,
}

/// One discovered skill.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LocalSkillDto {
    pub name: String,
    pub description: String,
    /// Absolute path of the skill directory (the one holding `SKILL.md`).
    pub path: String,
    pub source_tool: String,
    /// Whether the directory can be linked: a real directory under the user's
    /// home, not a symlink that escapes it, not inside Uriel's own data.
    pub linkable: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub unlinkable_reason: Option<String>,
    pub import_status: LocalSkillImportStatus,
    /// The name the library would use (differs from `name` on a conflict).
    pub import_as: String,
    /// Hermes skills lean on Hermes' own tools and may not work elsewhere.
    pub may_need_hermes_tools: bool,
}

/// A place skills were looked for: one per tool, plus one per Hermes profile
/// and per installed Claude plugin.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LocalSkillSourceDto {
    pub source_tool: String,
    /// Human label, e.g. "Claude", "Hermes profile scribe".
    pub label: String,
    pub path: String,
    pub exists: bool,
    pub skills: Vec<LocalSkillDto>,
}

/// A linked library skill whose source directory is gone.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MissingLinkedSkillDto {
    pub name: String,
    pub source_tool: String,
    pub path: String,
}

/// `GET /api/skills/onboarding-scan`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OnboardingScanResponse {
    pub sources: Vec<LocalSkillSourceDto>,
    pub missing: Vec<MissingLinkedSkillDto>,
}

/// A source location: which tool, which directory.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LocalSkillRef {
    pub source_tool: String,
    pub path: String,
}

/// `POST /api/skills/import-local`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ImportLocalSkillsRequest {
    pub skills: Vec<LocalSkillRef>,
}

/// One library entry created or updated by an import.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ImportedLocalSkillDto {
    /// Library name (may be `<name>-<source>` after a conflict).
    pub name: String,
    /// Every source the entry lists, primary first.
    pub sources: Vec<LocalSkillRef>,
    /// True when the name was changed to avoid a clash with a different skill.
    pub renamed: bool,
}

/// A requested skill that was refused.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct FailedLocalSkillDto {
    pub source_tool: String,
    pub path: String,
    /// `not_linkable`, `invalid_skill`, `reserved_name`, `unknown_source`.
    pub code: String,
    pub message: String,
}

/// Answer to `POST /api/skills/import-local`.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ImportLocalSkillsResponse {
    pub imported: Vec<ImportedLocalSkillDto>,
    pub failed: Vec<FailedLocalSkillDto>,
}

/// `PUT /api/skills/{name}/enabled-for-all`.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SetSkillEnabledForAllRequest {
    pub enabled: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scan_response_is_camel_case() {
        let dto = LocalSkillDto {
            name: "pdf".into(),
            description: "d".into(),
            path: "/h/.hermes/skills/productivity/pdf".into(),
            source_tool: "hermes".into(),
            linkable: true,
            unlinkable_reason: None,
            import_status: LocalSkillImportStatus::Conflict,
            import_as: "pdf-hermes".into(),
            may_need_hermes_tools: true,
        };
        let json = serde_json::to_value(&dto).unwrap();
        assert_eq!(json["sourceTool"], "hermes");
        assert_eq!(json["importStatus"], "conflict");
        assert_eq!(json["mayNeedHermesTools"], true);
        assert!(json.get("unlinkableReason").is_none());
    }

    #[test]
    fn import_request_parses_the_documented_shape() {
        let req: ImportLocalSkillsRequest =
            serde_json::from_str(r#"{"skills":[{"sourceTool":"codex","path":"/h/.codex/skills/x"}]}"#).unwrap();
        assert_eq!(req.skills[0].source_tool, "codex");
    }
}
