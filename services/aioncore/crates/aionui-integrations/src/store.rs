//! `{data_dir}/integrations/settings.json`.
//!
//! A missing, unreadable or invalid file means both integrations are off: the
//! switches fail closed.

use std::path::{Path, PathBuf};

use aionui_api_types::IntegrationsSettingsDto;

use crate::domain::IntegrationsError;

#[derive(Debug, Clone)]
pub struct SettingsFile {
    path: PathBuf,
}

impl SettingsFile {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    /// The conventional location under a host data dir.
    pub fn in_data_dir(data_dir: &Path) -> Self {
        Self::new(data_dir.join("integrations").join("settings.json"))
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn load(&self) -> IntegrationsSettingsDto {
        let bytes = match std::fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return IntegrationsSettingsDto::default(),
            Err(error) => {
                tracing::warn!(%error, path = %self.path.display(), "integrations: settings unreadable; both off");
                return IntegrationsSettingsDto::default();
            }
        };
        match serde_json::from_slice(&bytes) {
            Ok(settings) => settings,
            Err(error) => {
                tracing::warn!(%error, path = %self.path.display(), "integrations: settings invalid; both off");
                IntegrationsSettingsDto::default()
            }
        }
    }

    /// Write through a temp file and rename, so a crash never leaves half a file.
    pub async fn save(&self, settings: &IntegrationsSettingsDto) -> Result<(), IntegrationsError> {
        let storage = |e: &dyn std::fmt::Display| IntegrationsError::Storage(e.to_string());
        if let Some(parent) = self.path.parent() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| storage(&e))?;
        }
        let bytes = serde_json::to_vec_pretty(settings).map_err(|e| storage(&e))?;
        let tmp = self.path.with_extension("json.tmp");
        tokio::fs::write(&tmp, bytes).await.map_err(|e| storage(&e))?;
        tokio::fs::rename(&tmp, &self.path).await.map_err(|e| storage(&e))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_file_is_all_off() {
        let dir = tempfile::tempdir().unwrap();
        let file = SettingsFile::in_data_dir(dir.path());
        assert_eq!(file.load(), IntegrationsSettingsDto::default());
    }

    #[test]
    fn invalid_or_partial_file_is_all_off() {
        let dir = tempfile::tempdir().unwrap();
        let file = SettingsFile::in_data_dir(dir.path());
        std::fs::create_dir_all(file.path().parent().unwrap()).unwrap();
        for body in [
            "not json",
            r#"{"grokBotEnabled": "yes", "hermesEnabled": true}"#,
            r#"{"grokBotEnabled": true}"#,
            "[]",
        ] {
            std::fs::write(file.path(), body).unwrap();
            assert_eq!(file.load(), IntegrationsSettingsDto::default(), "{body}");
        }
    }

    #[tokio::test]
    async fn saved_settings_load_back() {
        let dir = tempfile::tempdir().unwrap();
        let file = SettingsFile::in_data_dir(dir.path());
        let on = IntegrationsSettingsDto {
            grok_bot_enabled: true,
            hermes_enabled: false,
        };
        file.save(&on).await.unwrap();
        assert_eq!(file.load(), on);
        assert!(!file.path().with_extension("json.tmp").exists());
    }
}
