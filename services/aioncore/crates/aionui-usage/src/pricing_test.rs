//! Tests ported from t3code `usagePricing.test.ts` (MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`).

use serde_json::{Value, json};

use super::*;

fn rate(input: f64, cache_read: Option<f64>) -> Value {
    let mut v = json!({"input_cost_per_token": input, "output_cost_per_token": input * 5.0});
    if let Some(c) = cache_read {
        v["cache_read_input_token_cost"] = json!(c);
    }
    v
}

fn merge(mut base: Value, extra: Value) -> Value {
    for (k, v) in extra.as_object().unwrap() {
        base[k] = v.clone();
    }
    base
}

const TOTALS: UsageTokenTotals = UsageTokenTotals {
    uncached_input_tokens: 1_000_000,
    cached_input_tokens: 1_000_000,
    cache_creation_tokens: 1_000_000,
    output_tokens: 1_000_000,
    reasoning_tokens: 500_000,
};

fn record(model: &str, reported: Option<f64>, speed: UsageSpeed) -> PricedRecord<'_> {
    PricedRecord {
        model,
        totals: &TOTALS,
        speed,
        reported_cost_usd: reported,
    }
}

fn std_record(model: &str) -> PricedRecord<'_> {
    record(model, None, UsageSpeed::Standard)
}

/// (model, input, output, cache read, cache write) in USD per million tokens.
type OverrideRow<'a> = (&'a str, f64, f64, Option<f64>, Option<f64>);

fn overrides(entries: &[OverrideRow<'_>]) -> RateTable {
    create_override_rate_table(
        &entries
            .iter()
            .map(|(model, input, output, read, write)| {
                (
                    model.to_string(),
                    UsageModelPriceOverride {
                        input_cost_per_million_tokens: *input,
                        output_cost_per_million_tokens: *output,
                        cache_read_cost_per_million_tokens: *read,
                        cache_write_cost_per_million_tokens: *write,
                    },
                )
            })
            .collect(),
    )
}

fn close(a: f64, b: f64) {
    assert!((a - b).abs() < 1e-6 * b.abs().max(1.0), "{a} != {b}");
}

#[test]
fn uses_custom_token_rates_ahead_of_public_and_provider_reported_costs() {
    let table = parse_rate_table(&json!({"example-model": rate(1.0, None)}));
    let o = overrides(&[("example-model", 2.0, 8.0, Some(0.5), Some(3.0))]);
    for reported in [None, Some(99.0)] {
        let priced = price_usage(
            &table,
            &record("example-model", reported, UsageSpeed::Standard),
            Some(&o),
        );
        assert_eq!(priced.cost_usd, 13.5);
        assert_eq!(priced.cost_source, UsageCostSource::ModelPriced);
    }
    assert_eq!(cache_savings_usd(&table, &std_record("example-model"), Some(&o)), 1.5);
}

#[test]
fn prices_unknown_models_offline_and_uses_input_prices_for_omitted_cache_rates() {
    let table = parse_rate_table(&json!({}));
    let o = overrides(&[("example-model", 2.0, 8.0, None, None)]);
    let priced = price_usage(&table, &std_record("example-model"), Some(&o));
    assert_eq!(priced.cost_usd, 14.0);
    assert_eq!(priced.cost_source, UsageCostSource::ModelPriced);
    assert_eq!(cache_savings_usd(&table, &std_record("example-model"), Some(&o)), 0.0);
}

#[test]
fn preserves_explicit_zero_rates_and_matches_only_the_exact_trimmed_model_id() {
    let table = parse_rate_table(&json!({}));
    let o = overrides(&[(" vendor/example-model[1m] ", 0.0, 0.0, None, None)]);
    let priced = price_usage(
        &table,
        &record(" vendor/example-model[1m] ", Some(99.0), UsageSpeed::Standard),
        Some(&o),
    );
    assert_eq!(
        (priced.cost_usd, priced.cost_source),
        (0.0, UsageCostSource::ModelPriced)
    );
    for model in [
        "example-model[1m]",
        "vendor/example-model",
        "vendor/Example-model[1m]",
        "other/example-model[1m]",
    ] {
        assert_eq!(
            price_usage(&table, &std_record(model), Some(&o)).cost_source,
            UsageCostSource::Unpriced
        );
        assert_eq!(
            price_usage(&table, &record(model, Some(99.0), UsageSpeed::Standard), Some(&o)),
            PricedUsage {
                cost_usd: 99.0,
                cost_source: UsageCostSource::ProviderReported,
                category_cost_usd: None,
                speed_premium_usd: 0.0
            }
        );
    }
}

#[test]
fn prices_fast_mode_requests_at_the_models_published_fast_multiple() {
    let table = parse_rate_table(&json!({
        "claude-opus-5-5": merge(rate(4e-6, Some(2e-7)), json!({"provider_specific_entry": {"fast": 2, "us": 1.1}})),
        "claude-fable-5-1": merge(rate(1e-5, Some(2.5e-7)), json!({"provider_specific_entry": {"us": 1.1}})),
    }));
    let o = overrides(&[("claude-opus-5-5", 4.0, 20.0, None, None)]);
    let cost = |model: &str, speed, custom: Option<&RateTable>| {
        price_usage(&table, &record(model, None, speed), custom).cost_usd
    };
    close(
        cost("claude-opus-5-5", UsageSpeed::Fast, None),
        2.0 * cost("claude-opus-5-5", UsageSpeed::Standard, None),
    );
    close(
        cache_savings_usd(&table, &record("claude-opus-5-5", None, UsageSpeed::Fast), None),
        2.0 * cache_savings_usd(&table, &std_record("claude-opus-5-5"), None),
    );
    assert_eq!(
        cost("claude-fable-5-1", UsageSpeed::Fast, None),
        cost("claude-fable-5-1", UsageSpeed::Standard, None)
    );
    assert_eq!(
        cost("claude-opus-5-5", UsageSpeed::Fast, Some(&o)),
        cost("claude-opus-5-5", UsageSpeed::Standard, Some(&o))
    );
}

#[test]
fn splits_cost_by_category_and_prices_the_speed_premium() {
    let table = parse_rate_table(&json!({
        "claude-opus-5-5": merge(rate(4e-6, Some(4e-7)), json!({
            "cache_creation_input_token_cost": 5e-6,
            "provider_specific_entry": {"fast": 2}
        })),
    }));
    let fast = price_usage(&table, &record("claude-opus-5-5", None, UsageSpeed::Fast), None);
    close(fast.cost_usd, 58.8);
    assert_eq!(fast.cost_source, UsageCostSource::ModelPriced);
    let c = fast.category_cost_usd.unwrap();
    close(c.input, 8.0);
    close(c.cache_read, 0.8);
    close(c.cache_write, 10.0);
    close(c.output, 40.0);
    close(fast.speed_premium_usd, 29.4);

    let reported = price_usage(&table, &record("claude-opus-5-5", Some(29.4), UsageSpeed::Fast), None);
    assert_eq!(reported.cost_usd, 29.4);
    assert_eq!(reported.cost_source, UsageCostSource::ProviderReported);
    close(reported.category_cost_usd.unwrap().input, 4.0);
    close(reported.speed_premium_usd, 14.7);

    let unknown = price_usage(&table, &record("unknown-model", Some(29.4), UsageSpeed::Fast), None);
    assert_eq!(unknown.cost_usd, 29.4);
    assert_eq!(unknown.category_cost_usd, None);
    assert_eq!(unknown.speed_premium_usd, 0.0);
}

#[test]
fn prices_codex_priority_and_ultrafast_requests_at_their_published_tier_rates() {
    let table = parse_rate_table(&json!({
        "gpt-6-astra": merge(rate(1e-5, Some(1e-6)), json!({
            "input_cost_per_token_priority": 2e-5,
            "output_cost_per_token_priority": 1e-4,
            "cache_read_input_token_cost_priority": 2e-6,
            "input_cost_per_token_ultrafast": 6e-5,
            "output_cost_per_token_ultrafast": 3e-4,
        })),
        "gpt-6-sol": rate(2e-6, Some(2e-7)),
    }));
    let cost = |model: &str, speed| price_usage(&table, &record(model, None, speed), None).cost_usd;
    let standard = cost("gpt-6-astra", UsageSpeed::Standard);
    close(cost("gpt-6-astra", UsageSpeed::Fast), 2.0 * standard);
    close(cost("gpt-6-astra", UsageSpeed::Ultrafast), 6.0 * standard);
    close(
        cache_savings_usd(&table, &record("gpt-6-astra", None, UsageSpeed::Ultrafast), None),
        6.0 * cache_savings_usd(&table, &std_record("gpt-6-astra"), None),
    );
    assert_eq!(
        cost("gpt-6-sol", UsageSpeed::Ultrafast),
        cost("gpt-6-sol", UsageSpeed::Standard)
    );
}

#[test]
fn keeps_the_canonical_fable_rate_separate_from_deepinfra() {
    let table = parse_rate_table(&json!({
        "claude-fable-5": rate(1e-5, Some(1e-6)),
        "deepinfra/anthropic/claude-fable-5": rate(1e-5, None),
    }));
    assert_eq!(
        lookup_rate(&table, "claude-fable-5")
            .unwrap()
            .rates
            .cache_read_cost_per_token,
        1e-6
    );
    assert_eq!(
        lookup_rate(&table, "deepinfra/anthropic/claude-fable-5")
            .unwrap()
            .rates
            .cache_read_cost_per_token,
        1e-5
    );
    assert!(lookup_rate(&table, "other/claude-fable-5").is_none());
}

#[test]
fn prices_a_bracketed_context_tier_variant_at_the_base_models_rate() {
    let table = parse_rate_table(&json!({"claude-fable-5-1": rate(1e-5, Some(2.5e-7))}));
    assert_eq!(
        lookup_rate(&table, "claude-fable-5-1[1m]"),
        lookup_rate(&table, "claude-fable-5-1")
    );
    assert!(lookup_rate(&table, "claude-fable-5-1[1m]").is_some());
    assert!(lookup_rate(&table, "anthropic/Claude-Fable-5-1[1m]").is_none());
}

#[test]
fn bare_aliases_follow_the_upstream_disambiguation_rules() {
    // Same rate everywhere: alias added.
    let same = parse_rate_table(&json!({
        "provider-a/example-model": rate(1.0, None),
        "provider-b/example-model": rate(1.0, None),
    }));
    assert_eq!(
        lookup_rate(&same, "example-model"),
        lookup_rate(&same, "provider-a/example-model")
    );
    assert!(lookup_rate(&same, "example-model").is_some());

    // A reseller omitting the fast tier does not conflict.
    let tiers = parse_rate_table(&json!({
        "provider-a/example-model": merge(rate(1.0, None), json!({
            "input_cost_per_token_priority": 2, "output_cost_per_token_priority": 10})),
        "provider-b/example-model": rate(1.0, None),
    }));
    assert!(lookup_rate(&tiers, "example-model").is_some());
    assert_eq!(
        lookup_rate(&tiers, "example-model"),
        lookup_rate(&tiers, "provider-a/example-model")
    );

    // Ambiguous: unpriced.
    let ambiguous = parse_rate_table(&json!({
        "provider-a/example-model": rate(1.0, None),
        "provider-b/example-model": rate(3.0, None),
    }));
    assert_eq!(
        lookup_rate(&ambiguous, "provider-a/example-model")
            .unwrap()
            .rates
            .input_cost_per_token,
        1.0
    );
    assert!(lookup_rate(&ambiguous, "example-model").is_none());

    // Model maker beats a marked-up reseller.
    let makers = parse_rate_table(&json!({
        "kyma/gemini-4-argon": rate(5.4e-6, None),
        "gemini/gemini-4-argon": rate(2e-6, Some(1e-7)),
        "vertex_ai/gemini-4-argon": rate(2e-6, Some(1e-7)),
    }));
    assert_eq!(
        lookup_rate(&makers, "gemini-4-argon"),
        lookup_rate(&makers, "gemini/gemini-4-argon")
    );

    // Disagreeing makers: unpriced.
    let disagree = parse_rate_table(&json!({
        "openai/example-model": rate(1.0, None),
        "xai/example-model": rate(3.0, None),
        "kyma/example-model": rate(1.0, None),
    }));
    assert!(lookup_rate(&disagree, "example-model").is_none());
}

#[test]
fn bare_family_names_and_synthetic_stay_unpriced() {
    let table = parse_rate_table(&json!({"opus": rate(1.0, None), "<synthetic>": rate(1.0, None)}));
    assert!(lookup_rate(&table, "opus").is_none());
    assert!(lookup_rate(&table, "<synthetic>").is_none());
}

#[test]
fn drops_models_missing_input_or_output_rates() {
    let table = parse_rate_table(&json!({"half": {"input_cost_per_token": 1.0}, "junk": 3}));
    assert!(table.is_empty());
}
