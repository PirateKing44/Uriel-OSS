use aionui_api_types::ForgeFailure;

/// Why a pull request operation failed.
#[derive(Debug, thiserror::Error)]
pub enum ForgeError {
    #[error("{0}")]
    NotFound(String),
    #[error("{0}")]
    BadRequest(String),
    /// GitHub (through `gh`) refused a user action.
    #[error("{message}")]
    Refused { code: &'static str, message: String },
    #[error("internal error")]
    Internal,
}

impl From<aionui_db::DbError> for ForgeError {
    fn from(error: aionui_db::DbError) -> Self {
        tracing::error!(error = %aionui_common::ErrorChain(&error), "pull request store failed");
        Self::Internal
    }
}

impl From<ForgeFailure> for ForgeError {
    fn from(failure: ForgeFailure) -> Self {
        Self::Refused {
            code: "forge_unavailable",
            message: failure.message,
        }
    }
}
