//! Crate-owned error type; mapped to `ApiError` in `routes.rs`.

#[derive(Debug, thiserror::Error)]
pub enum UsageError {
    /// The request is well-formed JSON but not a valid usage query or setting.
    #[error("{0}")]
    Invalid(String),
    #[error("usage scan failed: {0}")]
    Scan(String),
    #[error("usage settings could not be saved: {0}")]
    Storage(String),
}
