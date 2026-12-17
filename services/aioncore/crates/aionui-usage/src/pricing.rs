//! API-equivalent pricing from a LiteLLM price table plus custom overrides.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/usage/usagePricing.ts` and `usagePricing.test.ts` as the
//! test spec. The Cursor `rateModel` indirection is dropped (Claude and Codex only).

use std::collections::{BTreeMap, HashMap};

use aionui_api_types::{UsageCategoryCost, UsageCostSource, UsageModelPriceOverride, UsageTokenTotals};
use serde_json::Value;

use crate::record::UsageSpeed;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TokenRates {
    pub input_cost_per_token: f64,
    pub output_cost_per_token: f64,
    pub cache_read_cost_per_token: f64,
    pub cache_creation_cost_per_token: f64,
}

/// Omits LiteLLM's above_272k_tokens, flex and batches variants, which transcripts do not record.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ModelRate {
    pub rates: TokenRates,
    pub fast: Option<TokenRates>,
    pub ultrafast: Option<TokenRates>,
}

pub type RateTable = HashMap<String, ModelRate>;

pub fn create_override_rate_table(overrides: &BTreeMap<String, UsageModelPriceOverride>) -> RateTable {
    overrides
        .iter()
        .map(|(model, prices)| {
            let per_token = |per_million: f64| per_million / 1_000_000.0;
            let input = prices.input_cost_per_million_tokens;
            (
                model.trim().to_string(),
                ModelRate {
                    rates: TokenRates {
                        input_cost_per_token: per_token(input),
                        output_cost_per_token: per_token(prices.output_cost_per_million_tokens),
                        cache_read_cost_per_token: per_token(
                            prices.cache_read_cost_per_million_tokens.unwrap_or(input),
                        ),
                        cache_creation_cost_per_token: per_token(
                            prices.cache_write_cost_per_million_tokens.unwrap_or(input),
                        ),
                    },
                    fast: None,
                    ultrafast: None,
                },
            )
        })
        .collect()
}

fn finite(entry: &Value, key: &str) -> Option<f64> {
    entry.get(key).and_then(Value::as_f64).filter(|v| v.is_finite())
}

// Missing cache rates fall back to input pricing; Anthropic normally discounts reads and charges
// extra for writes.
fn read_token_rates(entry: &Value, suffix: &str, standard: Option<&TokenRates>) -> Option<TokenRates> {
    let input = finite(entry, &format!("input_cost_per_token{suffix}"))?;
    let output = finite(entry, &format!("output_cost_per_token{suffix}"))?;
    let cache_rate = |name: &str, field: fn(&TokenRates) -> f64| {
        finite(entry, &format!("{name}{suffix}")).unwrap_or_else(|| match standard {
            Some(s) if s.input_cost_per_token > 0.0 => field(s) / s.input_cost_per_token * input,
            _ => input,
        })
    };
    Some(TokenRates {
        input_cost_per_token: input,
        output_cost_per_token: output,
        cache_read_cost_per_token: cache_rate("cache_read_input_token_cost", |r| r.cache_read_cost_per_token),
        cache_creation_cost_per_token: cache_rate("cache_creation_input_token_cost", |r| {
            r.cache_creation_cost_per_token
        }),
    })
}

fn scale_token_rates(r: &TokenRates, multiple: f64) -> TokenRates {
    TokenRates {
        input_cost_per_token: r.input_cost_per_token * multiple,
        output_cost_per_token: r.output_cost_per_token * multiple,
        cache_read_cost_per_token: r.cache_read_cost_per_token * multiple,
        cache_creation_cost_per_token: r.cache_creation_cost_per_token * multiple,
    }
}

fn fast_multiplier(entry: &Value) -> Option<f64> {
    finite(entry.get("provider_specific_entry")?, "fast").filter(|f| *f > 0.0)
}

// LiteLLM prefixes for the model makers' own APIs; their price beats a cloud's or reseller's
// for a bare name.
const FIRST_PARTY_PROVIDERS: &[&str] = &["anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"];

fn normalize_rate_key(model: &str) -> String {
    model.trim().to_lowercase()
}

fn bare_model_name(key: &str) -> &str {
    key.rsplit_once('/').map_or(key, |(_, bare)| bare)
}

/// Drops models missing input or output rates to avoid understating cost.
pub fn parse_rate_table(document: &Value) -> RateTable {
    let mut table = RateTable::new();
    let Some(entries) = document.as_object() else {
        return table;
    };
    for (name, raw) in entries {
        if !raw.is_object() {
            continue;
        }
        let Some(standard) = read_token_rates(raw, "", None) else {
            continue;
        };
        let key = normalize_rate_key(name);
        if key.is_empty() {
            continue;
        }
        let fast = match fast_multiplier(raw) {
            Some(multiple) => Some(scale_token_rates(&standard, multiple)),
            None => read_token_rates(raw, "_priority", Some(&standard)),
        };
        let ultrafast = read_token_rates(raw, "_ultrafast", Some(&standard));
        table.insert(
            key,
            ModelRate {
                rates: standard,
                fast,
                ultrafast,
            },
        );
    }

    // `None` rate marks an ambiguous alias that stays unpriced.
    struct Candidate {
        rate: Option<ModelRate>,
        first_party: bool,
    }
    let mut candidates: BTreeMap<String, Candidate> = BTreeMap::new();
    let mut keys: Vec<&String> = table.keys().collect();
    keys.sort();
    for key in keys {
        let rate = table[key];
        let alias = bare_model_name(key);
        if alias.is_empty() || alias == key || table.contains_key(alias) {
            continue;
        }
        let first_party = key
            .split_once('/')
            .is_some_and(|(prefix, _)| FIRST_PARTY_PROVIDERS.contains(&prefix));
        match candidates.get_mut(alias) {
            None => {
                candidates.insert(
                    alias.to_string(),
                    Candidate {
                        rate: Some(rate),
                        first_party,
                    },
                );
            }
            Some(held) if first_party && !held.first_party => {
                *held = Candidate {
                    rate: Some(rate),
                    first_party,
                };
            }
            Some(held) if first_party == held.first_party => {
                if let Some(held_rate) = held.rate {
                    held.rate = merge_alias_rate(&held_rate, &rate);
                }
            }
            Some(_) => {}
        }
    }
    for (alias, candidate) in candidates {
        if let Some(rate) = candidate.rate {
            table.insert(alias, rate);
        }
    }
    table
}

// Resellers often omit speed tiers, so a missing tier fills from the other entry instead of
// conflicting.
fn merge_alias_rate(a: &ModelRate, b: &ModelRate) -> Option<ModelRate> {
    let fast = a.fast.or(b.fast);
    let ultrafast = a.ultrafast.or(b.ultrafast);
    if a.rates != b.rates || fast != b.fast.or(fast) || ultrafast != b.ultrafast.or(ultrafast) {
        return None;
    }
    Some(ModelRate {
        rates: a.rates,
        fast,
        ultrafast,
    })
}

fn rates_at(rate: &ModelRate, speed: UsageSpeed) -> TokenRates {
    match speed {
        UsageSpeed::Standard => rate.rates,
        UsageSpeed::Fast => rate.fast.unwrap_or(rate.rates),
        UsageSpeed::Ultrafast => rate.ultrafast.unwrap_or(rate.rates),
    }
}

// Price Claude's bracketed context variants at the base tier, the only name the rate table knows.
fn strip_variant_suffix(key: &str) -> &str {
    key.find('[').map_or(key, |bracket| &key[..bracket])
}

// Synthetic messages are unbilled; bare family names are generation-ambiguous and stay unpriced.
const UNPRICEABLE_MODELS: &[&str] = &["<synthetic>", "synthetic", "opus", "sonnet", "haiku", "fable"];

pub fn lookup_rate<'a>(table: &'a RateTable, model: &str) -> Option<&'a ModelRate> {
    let normalized = normalize_rate_key(model);
    let key = strip_variant_suffix(&normalized);
    let bare = bare_model_name(key);
    if bare.is_empty() || UNPRICEABLE_MODELS.contains(&bare) {
        return None;
    }
    table.get(key)
}

/// The fields of a record that pricing reads.
#[derive(Debug, Clone)]
pub struct PricedRecord<'a> {
    pub model: &'a str,
    pub totals: &'a UsageTokenTotals,
    pub speed: UsageSpeed,
    pub reported_cost_usd: Option<f64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PricedUsage {
    pub cost_usd: f64,
    pub cost_source: UsageCostSource,
    pub category_cost_usd: Option<UsageCategoryCost>,
    pub speed_premium_usd: f64,
}

fn cost_by_category(totals: &UsageTokenTotals, rates: &TokenRates) -> UsageCategoryCost {
    UsageCategoryCost {
        input: totals.uncached_input_tokens as f64 * rates.input_cost_per_token,
        cache_read: totals.cached_input_tokens as f64 * rates.cache_read_cost_per_token,
        cache_write: totals.cache_creation_tokens as f64 * rates.cache_creation_cost_per_token,
        output: totals.output_tokens as f64 * rates.output_cost_per_token,
    }
}

fn sum_categories(cost: &UsageCategoryCost) -> f64 {
    cost.input + cost.cache_read + cost.cache_write + cost.output
}

/// Reasoning tokens are already included in output tokens; do not charge twice.
pub fn price_usage(table: &RateTable, record: &PricedRecord<'_>, overrides: Option<&RateTable>) -> PricedUsage {
    let override_rate = overrides.and_then(|o| o.get(record.model.trim()));
    let reported = if override_rate.is_none() {
        record.reported_cost_usd.filter(|c| c.is_finite())
    } else {
        None
    };
    let unsplit = |cost_usd: f64, cost_source: UsageCostSource| PricedUsage {
        cost_usd,
        cost_source,
        category_cost_usd: None,
        speed_premium_usd: 0.0,
    };
    let Some(rate) = override_rate.or_else(|| lookup_rate(table, record.model)) else {
        return match reported {
            None => unsplit(0.0, UsageCostSource::Unpriced),
            Some(cost) => unsplit(cost, UsageCostSource::ProviderReported),
        };
    };

    let list_cost = cost_by_category(record.totals, &rates_at(rate, record.speed));
    let list_cost_usd = sum_categories(&list_cost);
    if let Some(cost) = reported
        && list_cost_usd <= 0.0
    {
        return unsplit(cost, UsageCostSource::ProviderReported);
    }
    let premium_usd = if record.speed == UsageSpeed::Standard {
        0.0
    } else {
        list_cost_usd - sum_categories(&cost_by_category(record.totals, &rate.rates))
    };
    let scale = reported.map_or(1.0, |r| r / list_cost_usd);
    PricedUsage {
        cost_usd: reported.unwrap_or(list_cost_usd),
        cost_source: if reported.is_none() {
            UsageCostSource::ModelPriced
        } else {
            UsageCostSource::ProviderReported
        },
        category_cost_usd: Some(UsageCategoryCost {
            input: list_cost.input * scale,
            cache_read: list_cost.cache_read * scale,
            cache_write: list_cost.cache_write * scale,
            output: list_cost.output * scale,
        }),
        speed_premium_usd: premium_usd * scale,
    }
}

pub fn cache_savings_usd(table: &RateTable, record: &PricedRecord<'_>, overrides: Option<&RateTable>) -> f64 {
    let rate = overrides
        .and_then(|o| o.get(record.model.trim()))
        .or_else(|| lookup_rate(table, record.model));
    let Some(rate) = rate else {
        return 0.0;
    };
    let rates = rates_at(rate, record.speed);
    record.totals.cached_input_tokens as f64 * (rates.input_cost_per_token - rates.cache_read_cost_per_token)
}

#[cfg(test)]
#[path = "pricing_test.rs"]
mod tests;
