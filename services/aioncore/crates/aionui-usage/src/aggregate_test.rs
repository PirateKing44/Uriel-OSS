//! Tests ported from t3code `usageAggregation.test.ts` (MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`).

use aionui_api_types::UsageModelSelector;
use chrono::DateTime;

use super::*;
use crate::pricing::{ModelRate, TokenRates};

fn ms(iso: &str) -> i64 {
    DateTime::parse_from_rfc3339(iso).unwrap().timestamp_millis()
}

fn rates() -> RateTable {
    let standard = TokenRates {
        input_cost_per_token: 1e-5,
        output_cost_per_token: 5e-5,
        cache_read_cost_per_token: 1e-6,
        cache_creation_cost_per_token: 1.25e-5,
    };
    let fast = TokenRates {
        input_cost_per_token: 2e-5,
        output_cost_per_token: 1e-4,
        cache_read_cost_per_token: 2e-6,
        cache_creation_cost_per_token: 2.5e-5,
    };
    RateTable::from([(
        "claude-fable-5".to_string(),
        ModelRate {
            rates: standard,
            fast: Some(fast),
            ultrafast: None,
        },
    )])
}

fn record() -> UsageRecord {
    UsageRecord {
        provider: UsageProviderKind::Claude,
        timestamp_ms: ms("2026-08-07T04:05:13.944Z"),
        model: "claude-fable-5".to_string(),
        session_id: "session-a".to_string(),
        totals: UsageTokenTotals {
            uncached_input_tokens: 100,
            cached_input_tokens: 1000,
            cache_creation_tokens: 10,
            output_tokens: 50,
            reasoning_tokens: 0,
        },
        reported_cost_usd: None,
        speed: UsageSpeed::Standard,
        dedupe_key: None,
    }
}

fn options(time_zone: &str, resolution: UsageResolution) -> AggregateOptions {
    let hourly = resolution == UsageResolution::Hour;
    AggregateOptions {
        time_zone: time_zone.to_string(),
        since_day: "2026-08-01".to_string(),
        until_day: "2026-08-31".to_string(),
        rates: rates(),
        price_overrides: None,
        model_aliases: HashMap::new(),
        model_filter: None,
        resolution,
        since_time_ms: hourly.then(|| ms("2026-08-06T04:37:00.000Z")),
        until_time_ms: hourly.then(|| ms("2026-08-07T04:37:00.000Z")),
    }
}

fn aggregate_with(records: &[UsageRecord], options: AggregateOptions) -> AggregateResult {
    let mut aggregator = UsageAggregator::new(options).unwrap();
    for r in records {
        aggregator.add(r, "");
    }
    aggregator.finish()
}

fn aggregate(records: &[UsageRecord], tz: &str) -> AggregateResult {
    aggregate_with(records, options(tz, UsageResolution::Day))
}

fn close(a: f64, b: f64) {
    assert!((a - b).abs() < 1e-9, "{a} != {b}");
}

#[test]
fn splits_a_buckets_cost_by_category_and_speed() {
    let fast = UsageRecord {
        speed: UsageSpeed::Fast,
        ..record()
    };
    let result = aggregate(&[record(), fast], "UTC");
    let bucket = &result.buckets[0];
    // Upstream asserts 0.016875 with `closeTo` (2 digits), which hides that the category sums below add to 0.013875.
    close(bucket.cost_usd, 0.013875);
    let c = bucket.category_cost_usd.unwrap();
    close(c.input, 0.003);
    close(c.cache_read, 0.003);
    close(c.cache_write, 0.000375);
    close(c.output, 0.0075);
    close(bucket.fast_cost_usd.unwrap(), 0.00925);
    close(bucket.speed_premium_usd.unwrap(), 0.004625);
    assert!(bucket.ultrafast_cost_usd.is_none());
}

#[test]
fn keeps_only_the_first_record_for_a_repeated_dedupe_key() {
    let keyed = UsageRecord {
        dedupe_key: Some("msg_1:".to_string()),
        ..record()
    };
    let result = aggregate(&[keyed.clone(), keyed.clone(), keyed], "UTC");
    assert_eq!(result.duplicates_dropped, 2);
    assert_eq!(result.buckets.len(), 1);
    assert_eq!(result.buckets[0].records, 1);
    assert_eq!(result.buckets[0].totals.output_tokens, 50);
}

#[test]
fn buckets_by_the_day_in_the_requested_time_zone() {
    assert_eq!(aggregate(&[record()], "UTC").buckets[0].day, "2026-08-07");
    assert_eq!(
        aggregate(&[record()], "America/Los_Angeles").buckets[0].day,
        "2026-08-06"
    );
}

#[test]
fn finds_the_day_at_a_quarter_hour_zones_midnight_across_interleaved_buckets() {
    let at = |iso: &str, model: &str| UsageRecord {
        timestamp_ms: ms(iso),
        model: model.to_string(),
        ..record()
    };
    let result = aggregate(
        &[
            at("2026-08-01T18:14:59.999Z", "claude-fable-5"),
            at("2026-08-01T18:15:00.000Z", "claude-fable-5"),
            at("2026-08-01T18:15:00.000Z", "claude-opus-5"),
            at("2026-08-01T18:16:00.000Z", "claude-fable-5"),
        ],
        "Asia/Kathmandu",
    );
    let summary: Vec<_> = result
        .buckets
        .iter()
        .map(|b| (b.day.as_str(), b.model.as_str(), b.records))
        .collect();
    assert_eq!(
        summary,
        vec![
            ("2026-08-01", "claude-fable-5", 1),
            ("2026-08-02", "claude-fable-5", 2),
            ("2026-08-02", "claude-opus-5", 1)
        ]
    );
}

#[test]
fn finds_the_day_at_a_fixed_offsets_midnight_between_quarter_hours() {
    let at = |iso: &str| UsageRecord {
        timestamp_ms: ms(iso),
        ..record()
    };
    let result = aggregate(
        &[at("2026-08-01T23:58:59.999Z"), at("2026-08-01T23:59:00.000Z")],
        "+00:01",
    );
    let summary: Vec<_> = result.buckets.iter().map(|b| (b.day.as_str(), b.records)).collect();
    assert_eq!(summary, vec![("2026-08-01", 1), ("2026-08-02", 1)]);
}

#[test]
fn splits_an_hourly_request_into_fixed_buckets_anchored_to_its_exact_start() {
    let at = |iso: &str| UsageRecord {
        timestamp_ms: ms(iso),
        ..record()
    };
    let result = aggregate_with(
        &[
            at("2026-08-07T02:40:13.944Z"),
            at("2026-08-07T03:40:13.944Z"),
            at("2026-08-07T04:40:13.944Z"),
        ],
        options("America/Los_Angeles", UsageResolution::Hour),
    );
    let hours: Vec<_> = result.buckets.iter().map(|b| b.hour_start.clone().unwrap()).collect();
    assert_eq!(hours, vec!["2026-08-07T02:37:00.000Z", "2026-08-07T03:37:00.000Z"]);
    assert_eq!(result.out_of_window, 1);
}

#[test]
fn hourly_aggregation_requires_exact_bounds() {
    let mut o = options("UTC", UsageResolution::Hour);
    o.since_time_ms = None;
    assert!(UsageAggregator::new(o).is_err());
}

#[test]
fn drops_days_outside_the_requested_window() {
    let early = UsageRecord {
        timestamp_ms: ms("2026-07-01T00:00:00Z"),
        ..record()
    };
    let result = aggregate(&[early], "UTC");
    assert!(result.buckets.is_empty());
    assert_eq!(result.out_of_window, 1);
}

#[test]
fn resolves_alias_chains_and_leaves_cycles_unmapped() {
    let aliases: BTreeMap<String, String> = [("a", "b"), ("b", "c"), ("x", "y"), ("y", "x"), ("m", "n")]
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    let resolved = resolve_model_aliases(&aliases);
    assert_eq!(resolved.get("a").map(String::as_str), Some("c"));
    assert_eq!(resolved.get("b").map(String::as_str), Some("c"));
    assert_eq!(resolved.get("m").map(String::as_str), Some("n"));
    assert!(!resolved.contains_key("x"));
    assert!(!resolved.contains_key("y"));
}

#[test]
fn an_alias_uses_the_targets_rate_and_merges_into_its_bucket() {
    let aliased = UsageRecord {
        model: "drift-9".to_string(),
        ..record()
    };
    let mut o = options("UTC", UsageResolution::Day);
    o.model_aliases = HashMap::from([("drift-9".to_string(), "claude-fable-5".to_string())]);
    let result = aggregate_with(&[record(), aliased], o);
    assert_eq!(result.buckets.len(), 1);
    assert_eq!(result.buckets[0].records, 2);
    assert_eq!(result.buckets[0].cost_source, UsageCostSource::ModelPriced);
}

#[test]
fn model_filters_match_original_ids_and_canonicalize() {
    let selector = |provider: Option<&str>, model: &str| UsageModelSelector {
        provider: provider.map(str::to_string),
        model: model.to_string(),
    };
    let mut o = options("UTC", UsageResolution::Day);
    o.model_filter = Some(UsageModelFilter {
        include: None,
        exclude: Some(vec![selector(Some("codex"), "claude-fable-5")]),
    });
    // Provider mismatch: not excluded.
    assert_eq!(aggregate_with(&[record()], o).buckets.len(), 1);

    let mut o = options("UTC", UsageResolution::Day);
    o.model_filter = Some(UsageModelFilter {
        include: Some(vec![selector(None, "other")]),
        exclude: None,
    });
    assert!(aggregate_with(&[record()], o).buckets.is_empty());

    let filter = UsageModelFilter {
        include: None,
        exclude: Some(vec![selector(None, "b"), selector(None, "a"), selector(None, "b")]),
    };
    let canon = canonical_model_filter(Some(&filter)).unwrap();
    assert_eq!(canon.exclude.unwrap(), vec![selector(None, "a"), selector(None, "b")]);
    assert!(canonical_model_filter(Some(&UsageModelFilter::default())).is_none());
}
