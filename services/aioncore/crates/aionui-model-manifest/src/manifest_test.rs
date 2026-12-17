//! Tests ported from t3code `ModelManifest.test.ts` (`resolveProviderCatalog`).

use serde_json::json;

use super::*;

fn synthetic(models: serde_json::Value, extra: serde_json::Value) -> ModelManifestData {
    let mut catalog = json!({"profiles": {}, "models": models});
    if let Some(extra) = extra.as_object() {
        for (k, v) in extra {
            catalog[k] = v.clone();
        }
    }
    serde_json::from_value(json!({"version": 1, "currentModels": {}, "providers": {"synthetic": catalog}})).unwrap()
}

fn ms(iso: &str) -> i64 {
    parse_instant_ms(iso).unwrap()
}

#[test]
fn derives_the_new_badge_from_released_at() {
    let cases = [
        (Some("2026-01-01"), "2026-01-01T00:00:00Z", true),
        (Some("2026-01-01"), "2026-01-07T23:59:59.999Z", true),
        (Some("2026-01-01"), "2026-01-08T00:00:00Z", false),
        (Some("2026-01-01"), "2026-02-01T00:00:00Z", false),
        (Some("2026-01-02T00:00:00Z"), "2026-01-01T00:00:00Z", false),
        (None, "2026-01-01T00:00:00Z", false),
        (Some("invalid"), "2026-01-01T00:00:00Z", false),
    ];
    for (released, now, expected) in cases {
        let mut next = json!({"slug": "model-next", "name": "Model Next", "status": "current"});
        if let Some(r) = released {
            next["releasedAt"] = json!(r);
        }
        let legacy = json!({"slug": "model-legacy", "name": "Model Legacy", "status": "legacy", "releasedAt": now});
        let manifest = synthetic(json!([next, legacy]), json!({}));
        let catalog = resolve_provider_catalog(&manifest, "synthetic", ms(now)).unwrap();
        assert_eq!(catalog.models[0].badge_new, expected, "{released:?} at {now}");
        assert!(!catalog.models[1].badge_new);
    }
}

#[test]
fn the_badge_expires_when_the_same_manifest_is_reread_later() {
    let manifest = synthetic(
        json!([{"slug": "m", "name": "M", "status": "current", "releasedAt": "1970-01-01T00:00:00Z"}]),
        json!({}),
    );
    assert!(resolve_provider_catalog(&manifest, "synthetic", 0).unwrap().models[0].badge_new);
    let week = 7 * 24 * 60 * 60 * 1000;
    assert!(!resolve_provider_catalog(&manifest, "synthetic", week).unwrap().models[0].badge_new);
}

#[test]
fn rejects_invalid_catalog_references() {
    let invalid = [
        synthetic(
            json!([{"slug": "duplicate", "name": "First", "status": "current"},
                   {"slug": "duplicate", "name": "Second", "status": "current"}]),
            json!({}),
        ),
        synthetic(
            json!([{"slug": "missing-profile", "name": "X", "status": "current", "profile": "missing"}]),
            json!({}),
        ),
        synthetic(
            json!([{"slug": "present", "name": "P", "status": "current"}]),
            json!({"defaults": {"chat": "absent"}}),
        ),
    ];
    for manifest in &invalid {
        assert!(resolve_provider_catalog(manifest, "synthetic", 0).is_none());
        assert!(manifest.validate().is_err());
    }
}

#[test]
fn an_unknown_provider_resolves_to_none_and_the_default_chat_model_is_reported() {
    let manifest = synthetic(
        json!([{"slug": "a", "name": "A", "status": "current"}]),
        json!({"defaults": {"chat": "a"}}),
    );
    assert!(resolve_provider_catalog(&manifest, "other", 0).is_none());
    assert_eq!(
        resolve_provider_catalog(&manifest, "synthetic", 0)
            .unwrap()
            .default_chat_model
            .as_deref(),
        Some("a")
    );
}

#[test]
fn compatibility_policies_require_valid_ranges_and_a_supported_recommended_version() {
    let policy = |recommended_version: &str| {
        json!({"version": 1, "currentModels": {}, "compatibility": [{
            "driver": "codex", "t3CodeRange": ">=0.0.1", "recommendedRange": ">=1.0.0",
            "recommendedVersion": recommended_version,
            "ranges": [{"range": ">=1.0.0", "status": "supported"}, {"range": "<1.0.0", "status": "broken"}]}]})
    };
    assert!(ModelManifestData::from_value(policy("1.2.3")).is_ok());
    assert!(ModelManifestData::from_value(policy("0.9.0")).is_err());
    assert!(ModelManifestData::from_value(policy("1.2")).is_err());
    let bad_range = json!({"version": 1, "currentModels": {}, "compatibility": [{
        "driver": "codex", "t3CodeRange": "banana", "ranges": []}]});
    assert!(ModelManifestData::from_value(bad_range).is_err());
}
