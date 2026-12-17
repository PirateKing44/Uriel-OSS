use aionui_api_types::ManifestModelInput;
use tempfile::tempdir;

use super::*;

struct FakeVersions(Option<&'static str>);

#[async_trait::async_trait]
impl CliVersionSource for FakeVersions {
    async fn installed_version(&self, _driver: &str) -> Option<String> {
        self.0.map(str::to_string)
    }
}

fn service(version: Option<&'static str>) -> (tempfile::TempDir, ModelManifestService) {
    let dir = tempdir().unwrap();
    let store = Arc::new(ManifestStore::new(dir.path().join("c.json"), dir.path().join("s.json")));
    (dir, ModelManifestService::new(store, Arc::new(FakeVersions(version))))
}

fn request(driver: &str, slugs: &[&str]) -> AnnotateModelsRequest {
    AnnotateModelsRequest {
        driver: driver.to_string(),
        models: slugs
            .iter()
            .map(|s| ManifestModelInput {
                slug: s.to_string(),
                name: String::new(),
            })
            .collect(),
    }
}

#[tokio::test]
async fn codex_old_cli_gets_a_needs_newer_cli_hint_for_unlisted_catalog_models() {
    let (_dir, service) = service(Some("0.152.0"));
    let response = service
        .annotate(request("codex", &["gpt-6-astra", "gpt-5.5"]))
        .await
        .unwrap();
    let hints: Vec<_> = response
        .update_required_models
        .iter()
        .map(|m| (m.slug.as_str(), m.min_version.as_str()))
        .collect();
    assert_eq!(hints, vec![("gpt-6.1-sol", "0.153.0"), ("gpt-6-luna", "0.155.0")]);
    assert_eq!(response.installed_version.as_deref(), Some("0.152.0"));
    // gpt-5.5 is a legacy catalog entry.
    let legacy: Vec<_> = response.models.iter().map(|m| (m.slug.as_str(), m.is_legacy)).collect();
    assert_eq!(legacy, vec![("gpt-6-astra", false), ("gpt-5.5", true)]);
    assert_eq!(response.compatibility.unwrap().status, "unsupported");
}

#[tokio::test]
async fn a_current_cli_that_lists_everything_needs_no_hints() {
    let (_dir, service) = service(Some("0.167.0"));
    let response = service
        .annotate(request("codex", &["gpt-6.1-sol", "gpt-6-astra", "gpt-6-luna"]))
        .await
        .unwrap();
    assert!(response.update_required_models.is_empty());
    assert_eq!(response.compatibility.unwrap().status, "supported");
}

#[tokio::test]
async fn claude_hints_and_the_default_model_come_from_the_bundled_catalog() {
    let (_dir, service) = service(Some("2.1.281"));
    let response = service
        .annotate(request("claudeAgent", &["claude-opus-5-5", "claude-sonnet-5-5"]))
        .await
        .unwrap();
    assert!(response.models[0].is_default);
    assert!(
        response
            .update_required_models
            .iter()
            .any(|m| m.slug == "claude-sonnet-5-5")
    );
    assert!(
        response
            .upgrade_message
            .unwrap()
            .starts_with("Claude Code v2.1.281 is too old for")
    );
}

#[tokio::test]
async fn an_unreadable_cli_version_degrades_to_no_hints_and_unknown_compatibility() {
    let (_dir, service) = service(None);
    let response = service.annotate(request("codex", &["gpt-6-astra"])).await.unwrap();
    assert!(response.update_required_models.is_empty());
    assert_eq!(response.compatibility.unwrap().status, "unknown");
}

#[tokio::test]
async fn rejects_unsupported_drivers_with_a_specific_message() {
    let (_dir, service) = service(None);
    let err = service.annotate(request("gemini", &[])).await.unwrap_err();
    assert_eq!(err.to_string(), "Unsupported driver gemini. Use claudeAgent or codex.");
}

#[tokio::test]
async fn status_reports_bundled_with_remote_off_by_default() {
    let (_dir, service) = service(None);
    let status = service.status();
    assert_eq!(status.source, ModelManifestSource::Bundled);
    assert!(status.remote_url.is_none());
    assert!(status.updated_at.is_some());
}
