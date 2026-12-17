//! Day/hour bucketing of usage records with pricing, dedupe and model aliases.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
//! `apps/server/src/usage/usageAggregation.ts` (`UsageAggregator`,
//! `resolveModelAliases`, `canonicalModelFilter`) and `usageAggregation.test.ts`.

use std::collections::{BTreeMap, HashMap, HashSet};

use aionui_api_types::{
    UsageBucket, UsageCategoryCost, UsageCostSource, UsageModelFilter, UsageModelSelector, UsageProviderKind,
    UsageResolution, UsageTokenTotals,
};
use chrono::{DateTime, FixedOffset, SecondsFormat, Utc};
use chrono_tz::Tz;

use crate::pricing::{PricedRecord, RateTable, cache_savings_usd, price_usage};
use crate::record::{UsageRecord, UsageSpeed};

const QUARTER_HOUR_MS: i64 = 15 * 60 * 1000;
const HOUR_MS: i64 = 60 * 60 * 1000;

pub struct AggregateOptions {
    pub time_zone: String,
    pub since_day: String,
    pub until_day: String,
    pub rates: RateTable,
    pub price_overrides: Option<RateTable>,
    pub model_aliases: HashMap<String, String>,
    pub model_filter: Option<UsageModelFilter>,
    pub resolution: UsageResolution,
    pub since_time_ms: Option<i64>,
    pub until_time_ms: Option<i64>,
}

/// Follows alias chains to their end; a cycle leaves its members out so they stay unmapped.
pub fn resolve_model_aliases(aliases: &BTreeMap<String, String>) -> HashMap<String, String> {
    let mut resolved = HashMap::new();
    for model in aliases.keys() {
        let mut seen: HashSet<&str> = HashSet::from([model.as_str()]);
        let mut target = aliases[model].as_str();
        while let Some(next) = aliases.get(target) {
            if !seen.insert(target) {
                break;
            }
            target = next;
        }
        if !aliases.contains_key(target) {
            resolved.insert(model.clone(), target.to_string());
        }
    }
    resolved
}

/// Matches original ids, so an alias cannot pull excluded usage into a kept model.
fn keeps_usage_record(filter: Option<&UsageModelFilter>, record: &UsageRecord) -> bool {
    let Some(filter) = filter else {
        return true;
    };
    let model = record.model.trim();
    let matches = |s: &UsageModelSelector| {
        s.model == model && s.provider.as_deref().is_none_or(|p| p == record.provider.as_str())
    };
    filter.include.as_ref().is_none_or(|i| i.iter().any(matches))
        && !filter.exclude.as_ref().is_some_and(|e| e.iter().any(matches))
}

fn canonical_selectors(selectors: &[UsageModelSelector]) -> Vec<UsageModelSelector> {
    let mut by_key: BTreeMap<(Option<String>, String), UsageModelSelector> = BTreeMap::new();
    for s in selectors {
        by_key.insert((s.provider.clone(), s.model.clone()), s.clone());
    }
    by_key.into_values().collect()
}

/// Equal filters get one form, so they share scans and clients can compare echoed filters.
pub fn canonical_model_filter(filter: Option<&UsageModelFilter>) -> Option<UsageModelFilter> {
    let filter = filter?;
    let exclude = filter
        .exclude
        .as_ref()
        .filter(|e| !e.is_empty())
        .map(|e| canonical_selectors(e));
    if filter.include.is_none() && exclude.is_none() {
        return None;
    }
    Some(UsageModelFilter {
        include: filter.include.as_ref().map(|i| canonical_selectors(i)),
        exclude,
    })
}

#[derive(Clone, Copy)]
enum Zone {
    Iana(Tz),
    Fixed(FixedOffset),
}

impl Zone {
    /// An IANA name or a fixed `+HH:MM` offset; anything else falls back to UTC, as upstream does.
    fn parse(name: &str) -> Self {
        if let Ok(tz) = name.parse::<Tz>() {
            return Self::Iana(tz);
        }
        let bytes = name.as_bytes();
        let sign = match bytes.first() {
            Some(b'+') => 1,
            Some(b'-') => -1,
            _ => return Self::Iana(Tz::UTC),
        };
        let digits: Vec<&str> = name[1..].split(':').collect();
        let parsed = match digits.as_slice() {
            [h, m] => h.parse::<i32>().ok().zip(m.parse::<i32>().ok()),
            [h] if h.len() == 4 => h[..2].parse::<i32>().ok().zip(h[2..].parse::<i32>().ok()),
            _ => None,
        };
        parsed
            .and_then(|(h, m)| FixedOffset::east_opt(sign * (h * 3600 + m * 60)))
            .map_or(Self::Iana(Tz::UTC), Self::Fixed)
    }
}

#[derive(Default)]
struct MutableBucket {
    totals: UsageTokenTotals,
    cost_usd: f64,
    cache_savings_usd: f64,
    category_cost_usd: Option<UsageCategoryCost>,
    fast_cost_usd: f64,
    ultrafast_cost_usd: f64,
    speed_premium_usd: f64,
    records: u64,
    unpriced_records: u64,
    provider_reported_records: u64,
    sessions: HashSet<String>,
}

type BucketKey = (String, String, UsageProviderKind, String, String);

#[derive(Debug, Default)]
pub struct AggregateResult {
    pub buckets: Vec<UsageBucket>,
    pub duplicates_dropped: u64,
    pub out_of_window: u64,
}

/// Deduplicates across the whole scan; Claude copies records into resumed/forked transcripts.
pub struct UsageAggregator {
    options: AggregateOptions,
    zone: Zone,
    day_slots: HashMap<i64, Option<String>>,
    buckets: BTreeMap<BucketKey, MutableBucket>,
    seen: HashSet<String>,
    duplicates_dropped: u64,
    out_of_window: u64,
}

impl UsageAggregator {
    /// Hourly aggregation needs exact time bounds.
    pub fn new(options: AggregateOptions) -> Result<Self, String> {
        if options.resolution == UsageResolution::Hour
            && (options.since_time_ms.is_none() || options.until_time_ms.is_none())
        {
            return Err("Hourly usage aggregation requires exact time bounds".to_string());
        }
        let zone = Zone::parse(&options.time_zone);
        Ok(Self {
            options,
            zone,
            day_slots: HashMap::new(),
            buckets: BTreeMap::new(),
            seen: HashSet::new(),
            duplicates_dropped: 0,
            out_of_window: 0,
        })
    }

    fn format_day(&self, timestamp_ms: i64) -> String {
        let utc = DateTime::<Utc>::from_timestamp_millis(timestamp_ms).unwrap_or_default();
        match self.zone {
            Zone::Iana(tz) => utc.with_timezone(&tz).format("%Y-%m-%d").to_string(),
            Zone::Fixed(offset) => utc.with_timezone(&offset).format("%Y-%m-%d").to_string(),
        }
    }

    // Cache quarter-hour slots to avoid per-record zone math; fixed-offset midnight can split
    // slots and needs exact formatting.
    fn day_of(&mut self, timestamp_ms: i64) -> String {
        let slot = timestamp_ms.div_euclid(QUARTER_HOUR_MS);
        if let Some(Some(day)) = self.day_slots.get(&slot) {
            return day.clone();
        }
        if let Some(None) = self.day_slots.get(&slot) {
            return self.format_day(timestamp_ms);
        }
        let first = self.format_day(slot * QUARTER_HOUR_MS);
        let last = self.format_day((slot + 1) * QUARTER_HOUR_MS - 1);
        let day = (first == last).then_some(first);
        self.day_slots.insert(slot, day.clone());
        day.unwrap_or_else(|| self.format_day(timestamp_ms))
    }

    /// Returns whether the record was counted.
    pub fn add(&mut self, input: &UsageRecord, source_path: &str) -> bool {
        if !keeps_usage_record(self.options.model_filter.as_ref(), input) {
            return false;
        }
        let mut record = input.clone();
        if let Some(model) = self.options.model_aliases.get(&record.model) {
            record.model = model.clone();
        }
        if let Some(key) = &record.dedupe_key
            && !self.seen.insert(key.clone())
        {
            self.duplicates_dropped += 1;
            return false;
        }

        let hourly = self.options.resolution == UsageResolution::Hour;
        let since_ms = self.options.since_time_ms.unwrap_or(0);
        let until_ms = self.options.until_time_ms.unwrap_or(0);
        if hourly && (record.timestamp_ms < since_ms || record.timestamp_ms >= until_ms) {
            self.out_of_window += 1;
            return false;
        }
        let day = self.day_of(record.timestamp_ms);
        if !hourly && (day < self.options.since_day || day > self.options.until_day) {
            self.out_of_window += 1;
            return false;
        }

        let hour_start = if hourly {
            let index = (record.timestamp_ms - since_ms).div_euclid(HOUR_MS);
            DateTime::<Utc>::from_timestamp_millis(since_ms + index * HOUR_MS)
                .unwrap_or_default()
                .to_rfc3339_opts(SecondsFormat::Millis, true)
        } else {
            String::new()
        };

        let priced_input = PricedRecord {
            model: &record.model,
            totals: &record.totals,
            speed: record.speed,
            reported_cost_usd: record.reported_cost_usd,
        };
        let overrides = self.options.price_overrides.as_ref();
        let priced = price_usage(&self.options.rates, &priced_input, overrides);
        let savings = cache_savings_usd(&self.options.rates, &priced_input, overrides);

        let key = (
            day,
            hour_start,
            record.provider,
            record.model.clone(),
            source_path.to_string(),
        );
        let bucket = self.buckets.entry(key).or_default();
        let t = &mut bucket.totals;
        t.uncached_input_tokens += record.totals.uncached_input_tokens;
        t.cached_input_tokens += record.totals.cached_input_tokens;
        t.cache_creation_tokens += record.totals.cache_creation_tokens;
        t.output_tokens += record.totals.output_tokens;
        t.reasoning_tokens += record.totals.reasoning_tokens;
        bucket.cost_usd += priced.cost_usd;
        if let Some(add) = priced.category_cost_usd {
            bucket.category_cost_usd = Some(match bucket.category_cost_usd {
                None => add,
                Some(sum) => UsageCategoryCost {
                    input: sum.input + add.input,
                    cache_read: sum.cache_read + add.cache_read,
                    cache_write: sum.cache_write + add.cache_write,
                    output: sum.output + add.output,
                },
            });
        }
        match record.speed {
            UsageSpeed::Fast => bucket.fast_cost_usd += priced.cost_usd,
            UsageSpeed::Ultrafast => bucket.ultrafast_cost_usd += priced.cost_usd,
            UsageSpeed::Standard => {}
        }
        bucket.speed_premium_usd += priced.speed_premium_usd;
        bucket.cache_savings_usd += savings;
        bucket.records += 1;
        match priced.cost_source {
            UsageCostSource::Unpriced => bucket.unpriced_records += 1,
            UsageCostSource::ProviderReported => bucket.provider_reported_records += 1,
            UsageCostSource::ModelPriced => {}
        }
        if !record.session_id.is_empty() {
            bucket.sessions.insert(record.session_id.clone());
        }
        true
    }

    pub fn finish(self) -> AggregateResult {
        let buckets = self
            .buckets
            .into_iter()
            .map(|((day, hour_start, provider, model, source_path), bucket)| {
                let fast = round_usd(bucket.fast_cost_usd);
                let ultrafast = round_usd(bucket.ultrafast_cost_usd);
                let premium = round_usd(bucket.speed_premium_usd);
                let cost_source = if bucket.unpriced_records == bucket.records {
                    UsageCostSource::Unpriced
                } else if bucket.provider_reported_records == bucket.records {
                    UsageCostSource::ProviderReported
                } else {
                    UsageCostSource::ModelPriced
                };
                UsageBucket {
                    day,
                    hour_start: (!hour_start.is_empty()).then_some(hour_start),
                    provider,
                    model,
                    source_path: (!source_path.is_empty()).then_some(source_path),
                    totals: bucket.totals,
                    cost_usd: bucket.cost_usd,
                    cache_savings_usd: bucket.cache_savings_usd,
                    category_cost_usd: bucket.category_cost_usd.map(|c| UsageCategoryCost {
                        input: round_usd(c.input),
                        cache_read: round_usd(c.cache_read),
                        cache_write: round_usd(c.cache_write),
                        output: round_usd(c.output),
                    }),
                    fast_cost_usd: (fast != 0.0).then_some(fast),
                    ultrafast_cost_usd: (ultrafast != 0.0).then_some(ultrafast),
                    speed_premium_usd: (premium != 0.0).then_some(premium),
                    cost_source,
                    records: bucket.records,
                    unpriced_records: bucket.unpriced_records,
                    sessions: bucket.sessions.len() as u64,
                }
            })
            .collect();
        AggregateResult {
            buckets,
            duplicates_dropped: self.duplicates_dropped,
            out_of_window: self.out_of_window,
        }
    }
}

fn round_usd(value: f64) -> f64 {
    (value * 1e6).round() / 1e6
}

#[cfg(test)]
#[path = "aggregate_test.rs"]
mod tests;
