//! Cases ported from t3code `ModelManifest.test.ts` (fetch, stale, last-good, newer-bundle,
//! opt-out) plus TTL, backoff and clock rollback.

use serde_json::{Value, json};
use tempfile::{TempDir, tempdir};
use wiremock::matchers::method;
use wiremock::{Mock, MockServer, ResponseTemplate};

use super::*;

fn remote(updated_at: &str, model: &str) -> Value {
    json!({"version": 1, "updatedAt": updated_at, "currentModels": {},
        "providers": {"codex": {"profiles": {}, "models": [
            {"slug": model, "name": model, "status": "current"}]}}})
}

fn store(dir: &TempDir) -> ManifestStore {
    ManifestStore::new(dir.path().join("model-manifest.json"), dir.path().join("settings.json"))
}

fn first_codex_slug(snap: &ManifestSnapshot) -> String {
    snap.manifest.providers.as_ref().unwrap()["codex"].models[0]
        .slug
        .clone()
}

async fn serve(body: Value) -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(body))
        .mount(&server)
        .await;
    server
}

#[test]
fn bundled_manifest_is_valid_and_has_only_claude_and_codex() {
    let bundled = ModelManifestData::bundled();
    let providers: Vec<_> = bundled.providers.as_ref().unwrap().keys().cloned().collect();
    assert_eq!(providers, vec!["claudeAgent", "codex"]);
    assert!(
        bundled
            .compatibility
            .as_ref()
            .unwrap()
            .iter()
            .all(|p| p.driver == "codex" || p.driver == "claudeAgent")
    );
    assert!(bundled.updated_at_ms() > 0);
}

#[tokio::test]
async fn with_no_remote_url_the_network_is_never_touched_and_the_bundle_is_used() {
    let dir = tempdir().unwrap();
    let store = store(&dir);
    let snap = store.refresh(true).await;
    assert_eq!(snap.source, ManifestSource::Bundled);
    assert!(snap.remote_url.is_none());
    assert!(!dir.path().join("model-manifest.json").exists());
}

#[tokio::test]
async fn prefers_a_fetched_manifest_over_the_bundle_and_caches_it_to_disk() {
    let server = serve(remote("2099-01-01T00:00:00Z", "remote-model")).await;
    let dir = tempdir().unwrap();
    let store = store(&dir);
    store
        .set_remote_url(Some(format!("{}/m.json", server.uri())))
        .await
        .unwrap();
    let snap = store.refresh(true).await;
    assert_eq!(snap.source, ManifestSource::Remote);
    assert_eq!(first_codex_slug(&snap), "remote-model");
    assert!(dir.path().join("model-manifest.json").exists());
    assert!(!dir.path().join("model-manifest.json.tmp").exists());

    // A fresh process reads the cache without any URL configured.
    let fresh = ManifestStore::new(dir.path().join("model-manifest.json"), dir.path().join("none.json"));
    let snap = fresh.current();
    assert_eq!(snap.source, ManifestSource::Cached);
    assert_eq!(first_codex_slug(&snap), "remote-model");
}

#[tokio::test]
async fn ignores_older_remote_edits_without_replacing_the_manifest_or_cache() {
    let server = serve(remote("2000-01-01T00:00:00Z", "old-remote")).await;
    let dir = tempdir().unwrap();
    let store = store(&dir);
    store.set_remote_url(Some(server.uri())).await.unwrap();
    let snap = store.refresh(true).await;
    assert_eq!(snap.source, ManifestSource::Bundled);
    assert_ne!(first_codex_slug(&snap), "old-remote");
    assert!(!dir.path().join("model-manifest.json").exists());
}

#[tokio::test]
async fn preserves_the_last_good_cache_when_later_payloads_are_invalid() {
    let dir = tempdir().unwrap();
    let good = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(remote("2099-01-01T00:00:00Z", "good")))
        .up_to_n_times(1)
        .mount(&good)
        .await;
    let store = store(&dir);
    store.set_remote_url(Some(good.uri())).await.unwrap();
    assert_eq!(first_codex_slug(&store.refresh(true).await), "good");

    let invalids = [
        json!({"version": 2, "currentModels": {}}),
        // duplicate slugs
        json!({"version": 1, "updatedAt": "2100-01-01T00:00:00Z", "currentModels": {}, "providers": {"codex": {"profiles": {},
            "models": [{"slug": "a", "name": "A", "status": "current"}, {"slug": "a", "name": "B", "status": "current"}]}}}),
        // missing profile
        json!({"version": 1, "updatedAt": "2100-01-01T00:00:00Z", "currentModels": {}, "providers": {"codex": {"profiles": {},
            "models": [{"slug": "a", "name": "A", "status": "current", "profile": "nope"}]}}}),
        // bad Claude adapter
        json!({"version": 1, "updatedAt": "2100-01-01T00:00:00Z", "currentModels": {}, "providers": {"claudeAgent": {
            "profiles": {"p": {"adapter": {"claudeCode": {"effortMap": {"extreme": 123}}}}},
            "models": [{"slug": "a", "name": "A", "status": "current", "profile": "p"}]}}}),
        // inverted version bounds
        json!({"version": 1, "updatedAt": "2100-01-01T00:00:00Z", "currentModels": {}, "providers": {"claudeAgent": {
            "profiles": {}, "models": [{"slug": "a", "name": "A", "status": "current",
            "adapter": {"claudeCode": {"minVersion": "2.0.0", "maxVersionExclusive": "1.0.0"}}}]}}}),
    ];
    for invalid in invalids {
        let bad = serve(invalid).await;
        store.set_remote_url(Some(bad.uri())).await.unwrap();
        let snap = store.refresh(true).await;
        assert_eq!(first_codex_slug(&snap), "good");
        assert_eq!(snap.source, ManifestSource::Remote);
    }
    let on_disk: Value =
        serde_json::from_slice(&std::fs::read(dir.path().join("model-manifest.json")).unwrap()).unwrap();
    assert_eq!(on_disk["manifest"]["providers"]["codex"]["models"][0]["slug"], "good");
}

#[tokio::test]
async fn drops_a_disk_cache_of_a_manifest_older_than_the_bundled_one() {
    let dir = tempdir().unwrap();
    let cache = ManifestCacheFile {
        fetched_at_ms: now_ms(),
        manifest: remote("2000-01-01T00:00:00Z", "stale-cache"),
    };
    std::fs::write(
        dir.path().join("model-manifest.json"),
        serde_json::to_vec(&cache).unwrap(),
    )
    .unwrap();
    let snap = store(&dir).current();
    assert_eq!(snap.source, ManifestSource::Bundled);
    assert_ne!(first_codex_slug(&snap), "stale-cache");
}

#[tokio::test]
async fn a_corrupt_cache_file_falls_back_to_the_bundle() {
    let dir = tempdir().unwrap();
    std::fs::write(dir.path().join("model-manifest.json"), b"{nope").unwrap();
    assert_eq!(store(&dir).current().source, ManifestSource::Bundled);
}

#[tokio::test]
async fn respects_the_ttl_the_retry_backoff_and_clock_rollback() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(remote("2099-01-01T00:00:00Z", "m")))
        .expect(3)
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let store = store(&dir);
    store.set_remote_url(Some(server.uri())).await.unwrap();
    let t0 = 10_000_000_000_i64;
    store.refresh_at(t0, false).await; // fetch 1
    store.refresh_at(t0 + MANIFEST_TTL_MS - 1, false).await; // within TTL: no fetch
    store.refresh_at(t0 + MANIFEST_TTL_MS, false).await; // TTL elapsed: fetch 2
    store.refresh_at(t0 + MANIFEST_TTL_MS - 5000, false).await; // clock rolled back: cache expired -> fetch 3
}

#[tokio::test]
async fn failed_fetches_back_off() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(500))
        .expect(2)
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let store = store(&dir);
    store.set_remote_url(Some(server.uri())).await.unwrap();
    let t0 = 10_000_000_000_i64;
    store.refresh_at(t0, false).await; // attempt 1
    store.refresh_at(t0 + MANIFEST_RETRY_MS - 1, false).await; // backoff
    store.refresh_at(t0 + MANIFEST_RETRY_MS, false).await; // attempt 2
}

#[tokio::test]
async fn the_remote_url_setting_validates_persists_and_can_be_turned_off() {
    let dir = tempdir().unwrap();
    let store = store(&dir);
    let err = store
        .set_remote_url(Some("ftp://example.com/m.json".to_string()))
        .await
        .err()
        .unwrap();
    assert_eq!(
        err,
        "The manifest URL must start with https:// (or http://localhost for testing)."
    );
    store
        .set_remote_url(Some("https://example.com/m.json".to_string()))
        .await
        .unwrap();
    let reloaded = ManifestStore::new(dir.path().join("c.json"), dir.path().join("settings.json"));
    assert_eq!(
        reloaded.current().remote_url.as_deref(),
        Some("https://example.com/m.json")
    );
    assert!(store.set_remote_url(None).await.unwrap().remote_url.is_none());
}
