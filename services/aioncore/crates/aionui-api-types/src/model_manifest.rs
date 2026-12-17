//! Model manifest API contract (bundled model list that can refresh without a release).
//!
//! Shapes adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `ServerProviderUpdateRequiredModel` and
//! `ServerProviderCompatibilityAdvisory` in `packages/contracts/src/server.ts`.
//! camelCase on the wire, like the usage contract.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateRequiredModel {
    pub slug: String,
    pub name: String,
    /// The model was released within the last week.
    pub badge_new: bool,
    pub min_version: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CompatibilityAdvisory {
    /// `supported`, `graceful`, `unsupported`, `broken` or `unknown`.
    pub status: String,
    pub message: Option<String>,
    pub recommended_version: Option<String>,
    pub recommended_range: Option<String>,
}

/// A model as the picker lists it, to be checked against the catalog.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestModelInput {
    pub slug: String,
    #[serde(default)]
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AnnotateModelsRequest {
    /// `claudeAgent` or `codex`.
    pub driver: String,
    pub models: Vec<ManifestModelInput>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AnnotatedModel {
    pub slug: String,
    pub is_legacy: bool,
    pub is_default: bool,
    pub badge_new: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AnnotateModelsResponse {
    pub models: Vec<AnnotatedModel>,
    /// Catalog models the installed CLI is too old to offer ("needs a newer CLI").
    pub update_required_models: Vec<UpdateRequiredModel>,
    pub installed_version: Option<String>,
    pub compatibility: Option<CompatibilityAdvisory>,
    pub upgrade_message: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ModelManifestSource {
    Bundled,
    Cached,
    Remote,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelManifestStatus {
    pub source: ModelManifestSource,
    pub updated_at: Option<String>,
    pub fetched_at_ms: Option<i64>,
    /// `None` means remote refresh is off (the default).
    pub remote_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetModelManifestUrlRequest {
    pub remote_url: Option<String>,
}
