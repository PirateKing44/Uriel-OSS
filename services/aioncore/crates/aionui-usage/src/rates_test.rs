use serde_json::json;
use tempfile::tempdir;
use wiremock::matchers::method;
use wiremock::{Mock, MockServer, ResponseTemplate};

use super::*;
use crate::pricing::lookup_rate;

fn table_json() -> Value {
    json!({"claude-x": {"input_cost_per_token": 1e-6, "output_cost_per_token": 5e-6}})
}

#[tokio::test]
async fn fetches_caches_and_reports_fresh() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(table_json()))
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let cache = dir.path().join("usage/rates.json");
    let store = RatesStore::new(cache.clone(), server.uri());
    let (table, pricing) = store.current().await;
    assert_eq!(pricing.status, UsagePricingStatus::Fresh);
    assert_eq!(pricing.known_models, 1);
    assert!(lookup_rate(&table, "claude-x").is_some());
    assert!(cache.exists());
    assert!(!cache.with_extension("json.tmp").exists());
}

#[tokio::test]
async fn works_offline_from_the_last_cached_table() {
    let dir = tempdir().unwrap();
    let cache = dir.path().join("rates.json");
    // An old cache (older than the TTL) and an unreachable server.
    let old = RatesCacheFile {
        fetched_at_ms: now_ms() - 3 * RATES_TTL_MS,
        document: table_json(),
    };
    std::fs::write(&cache, serde_json::to_vec(&old).unwrap()).unwrap();
    let store = RatesStore::new(cache, "http://127.0.0.1:1/never");
    let (table, pricing) = store.current().await;
    assert_eq!(pricing.status, UsagePricingStatus::Cached);
    assert!(lookup_rate(&table, "claude-x").is_some());
    assert!(pricing.fetched_at.is_some());
}

#[tokio::test]
async fn a_fresh_cache_is_used_without_any_network_call() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let cache = dir.path().join("rates.json");
    let recent = RatesCacheFile {
        fetched_at_ms: now_ms() - 1000,
        document: table_json(),
    };
    std::fs::write(&cache, serde_json::to_vec(&recent).unwrap()).unwrap();
    let store = RatesStore::new(cache, server.uri());
    let (_, pricing) = store.current().await;
    assert_eq!(pricing.status, UsagePricingStatus::Cached);
}

#[tokio::test]
async fn no_cache_and_no_network_is_unavailable_and_not_retried_inside_the_floor() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(503))
        .expect(1)
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let store = RatesStore::new(dir.path().join("rates.json"), server.uri());
    assert_eq!(store.current().await.1.status, UsagePricingStatus::Unavailable);
    assert_eq!(store.current().await.1.status, UsagePricingStatus::Unavailable);
}

#[tokio::test]
async fn a_corrupt_cache_or_unusable_download_never_replaces_a_good_table() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"junk": 1})))
        .mount(&server)
        .await;
    let dir = tempdir().unwrap();
    let cache = dir.path().join("rates.json");
    std::fs::write(&cache, b"{not json").unwrap();
    let store = RatesStore::new(cache.clone(), server.uri());
    assert_eq!(store.current().await.1.status, UsagePricingStatus::Unavailable);
    // The unusable download was not written over the (corrupt) cache.
    assert_eq!(std::fs::read(&cache).unwrap(), b"{not json");
}
