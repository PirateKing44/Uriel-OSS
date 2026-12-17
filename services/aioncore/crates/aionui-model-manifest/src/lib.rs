//! Model list that updates without a release: a bundled manifest of Claude and Codex models,
//! refreshed from an optional remote URL, plus the "needs a newer CLI" computation.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`; each module names its upstream file.

mod catalog;
mod compat;
mod error;
mod manifest;
mod semver;
mod service;
mod store;
mod update_required;
mod versions;

pub mod routes;

pub use error::ModelManifestError;
pub use routes::{ModelManifestRouterState, model_manifest_routes};
pub use service::ModelManifestService;
pub use store::ManifestStore;
pub use versions::{CliVersionProbe, CliVersionSource};
