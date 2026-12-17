//! Crate-owned error type; mapped to `ApiError` in `routes.rs`.

#[derive(Debug, thiserror::Error)]
pub enum ModelManifestError {
    #[error("{0}")]
    Invalid(String),
}
