//! Tests ported from t3code `codexUsage.test.ts` (MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`).

use serde_json::{Value, json};

use super::*;
use crate::record::total_tokens;

const TS: &str = "2026-08-01T05:17:49.919Z";

fn session_meta() -> String {
    json!({"type": "session_meta", "timestamp": "2026-08-01T05:17:41.289Z",
        "payload": {"type": "session_meta", "id": "01900006-0000-7000-8000-000000000006"}})
    .to_string()
}

fn turn_context() -> String {
    json!({"type": "turn_context", "timestamp": "2026-08-01T05:17:42.694Z",
        "payload": {"type": "turn_context", "model": "gpt-5.6-sol"}})
    .to_string()
}

fn counters(input: i64, output: i64) -> Value {
    json!({"input_tokens": input, "cached_input_tokens": 0, "cache_write_input_tokens": 0,
        "output_tokens": output, "reasoning_output_tokens": 0, "total_tokens": input + output})
}

fn counted_at(ts: &str, last: Value, total: Option<Value>, extra: Value) -> String {
    let mut info = json!({"last_token_usage": last});
    if let Some(total) = total {
        info["total_token_usage"] = total;
    }
    if let Some(extra) = extra.as_object() {
        for (k, v) in extra {
            info[k] = v.clone();
        }
    }
    json!({"type": "event_msg", "timestamp": ts, "payload": {"type": "token_count", "info": info}}).to_string()
}

fn counted(last: Value, total: Option<Value>) -> String {
    counted_at(TS, last, total, json!({}))
}

fn legacy_count(input: i64, cached: i64, output: i64, reasoning: i64) -> String {
    counted(
        json!({"input_tokens": input, "cached_input_tokens": cached, "cache_write_input_tokens": 0,
            "output_tokens": output, "reasoning_output_tokens": reasoning}),
        None,
    )
}

fn stamped(ts: &str, line: &str) -> String {
    let mut v: Value = serde_json::from_str(line).unwrap();
    v["timestamp"] = json!(ts);
    v.to_string()
}

/// Parses one line and asserts it yields at most one record.
fn one(line: &str, state: &mut CodexScanState) -> Option<UsageRecord> {
    let mut records = parse_codex_line(line, state);
    assert!(records.len() <= 1);
    records.pop()
}

fn started() -> CodexScanState {
    let mut state = CodexScanState::new();
    one(&turn_context(), &mut state);
    state
}

#[test]
fn attributes_usage_to_the_model_from_the_preceding_turn_context() {
    let mut state = CodexScanState::new();
    one(&session_meta(), &mut state);
    one(&turn_context(), &mut state);
    let record = one(&legacy_count(19239, 11008, 299, 116), &mut state).unwrap();
    assert_eq!(record.provider, UsageProviderKind::Codex);
    assert_eq!(record.model, "gpt-5.6-sol");
    assert_eq!(record.session_id, "01900006-0000-7000-8000-000000000006");
    assert_eq!(record.totals.uncached_input_tokens, 19239 - 11008);
    assert_eq!(record.totals.cached_input_tokens, 11008);
    assert_eq!(record.totals.reasoning_tokens, 116);
}

#[test]
fn skips_a_repeated_token_count_so_deltas_are_not_double_counted() {
    let mut state = started();
    assert!(one(&legacy_count(100, 0, 10, 0), &mut state).is_some());
    assert!(one(&legacy_count(100, 0, 10, 0), &mut state).is_none());
}

#[test]
fn does_not_consume_counters_before_the_model_and_timestamp_are_valid() {
    let mut state = CodexScanState::new();
    assert!(one(&legacy_count(100, 0, 10, 0), &mut state).is_none());
    one(&turn_context(), &mut state);
    assert!(one(&legacy_count(100, 0, 10, 0), &mut state).is_some());

    let mut cumulative_state = CodexScanState::new();
    let line = counted(counters(100, 20), Some(counters(100, 20)));
    assert!(one(&line, &mut cumulative_state).is_none());
    one(&turn_context(), &mut cumulative_state);
    assert!(one(&line.replace(TS, "invalid"), &mut cumulative_state).is_none());
    assert_eq!(one(&line, &mut cumulative_state).unwrap().totals.output_tokens, 20);
    assert_eq!(cumulative_state.malformed_records(), 0);
}

#[test]
fn ignores_stale_changed_requests_but_counts_equal_requests_when_totals_advance() {
    let mut state = started();
    let request = counters(100, 20);
    assert_eq!(
        one(&counted(request.clone(), Some(request.clone())), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        20
    );
    assert!(one(&counted(counters(20, 5), Some(request.clone())), &mut state).is_none());
    let estimate = json!({"input_tokens": 0, "cached_input_tokens": 0, "cache_write_input_tokens": 0,
        "output_tokens": 0, "reasoning_output_tokens": 0, "total_tokens": 20330});
    assert!(
        one(
            &counted_at(
                TS,
                estimate,
                Some(request.clone()),
                json!({"model_context_window": 258400})
            ),
            &mut state
        )
        .is_none()
    );
    assert_eq!(
        one(&counted(request.clone(), Some(counters(200, 40))), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        20
    );

    for (index, tier) in ["priority", "ultrafast"].iter().enumerate() {
        one(
            &json!({"type": "turn_context", "payload": {"model": "gpt-6-astra"}}).to_string(),
            &mut state,
        );
        one(
            &json!({"type": "event_msg", "payload": {"type": "thread_settings_applied",
                "thread_settings": {"service_tier": tier}}})
            .to_string(),
            &mut state,
        );
        let n = index as i64 + 3;
        let record = one(&counted(request.clone(), Some(counters(100 * n, 20 * n))), &mut state).unwrap();
        assert_eq!(record.model, "gpt-6-astra");
        assert_eq!(
            record.speed,
            if *tier == "priority" {
                UsageSpeed::Fast
            } else {
                UsageSpeed::Ultrafast
            }
        );
        assert_eq!(record.totals.uncached_input_tokens, 100);
        assert_eq!(record.totals.output_tokens, 20);
    }
    assert_eq!(state.malformed_records(), 0);
}

#[test]
fn does_not_rebill_legacy_requests_or_drop_the_next_cumulative_delta() {
    for initial_cumulative in [false, true] {
        let mut state = started();
        let first = counters(100, 20);
        let total = initial_cumulative.then(|| first.clone());
        assert_eq!(
            one(&counted(first.clone(), total), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            20
        );
        assert!(one(&counted(first.clone(), None), &mut state).is_none());
        assert_eq!(
            one(&counted(counters(20, 5), None), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            5
        );
        assert!(one(&counted(counters(20, 5), Some(counters(120, 25))), &mut state).is_none());
        assert_eq!(
            one(&counted(counters(10, 2), Some(counters(130, 27))), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            2
        );
        assert_eq!(state.malformed_records(), 0);
    }
}

fn mixed_request() -> Value {
    json!({"input_tokens": 100, "cached_input_tokens": 30, "cache_write_input_tokens": 10,
        "output_tokens": 20, "reasoning_output_tokens": 5, "total_tokens": 120})
}

#[test]
fn checks_every_cumulative_component_and_recovers_using_the_valid_baseline() {
    let request = mixed_request();
    let keys = [
        "input_tokens",
        "cached_input_tokens",
        "cache_write_input_tokens",
        "output_tokens",
        "reasoning_output_tokens",
        "total_tokens",
    ];
    for field in keys {
        let mut state = started();
        let first = one(&counted(request.clone(), Some(request.clone())), &mut state).unwrap();
        assert_eq!(first.totals.uncached_input_tokens, 60, "{field}");
        assert_eq!(first.totals.cached_input_tokens, 30);
        assert_eq!(first.totals.cache_creation_tokens, 10);
        assert_eq!(first.totals.reasoning_tokens, 5);

        let mut total = request.clone();
        for key in keys {
            total[key] = json!(request[key].as_i64().unwrap() * 2);
        }
        total[field] = json!(total[field].as_i64().unwrap() + 1);
        if field == "input_tokens" || field == "output_tokens" {
            total["total_tokens"] = json!(total["total_tokens"].as_i64().unwrap() + 1);
        }
        assert!(
            one(&counted(request.clone(), Some(total.clone())), &mut state).is_none(),
            "{field}"
        );
        assert_eq!(state.malformed_records(), 1, "{field}");
        for key in keys {
            total[key] = json!(total[key].as_i64().unwrap() + request[key].as_i64().unwrap());
        }
        assert_eq!(
            one(&counted(request.clone(), Some(total)), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            20,
            "{field}"
        );
        assert_eq!(state.malformed_records(), 1, "{field}");
    }
}

#[test]
fn bills_only_the_latest_request_when_a_continuation_fork_or_subagent_has_no_baseline() {
    for source in ["continuation", "fork", "subagent"] {
        let mut state = CodexScanState::new();
        let mut payload = json!({"id": "child", "model_provider": "openai"});
        match source {
            "fork" => {
                payload["forked_from_id"] = json!("parent");
                payload["source"] = json!("vscode");
            }
            "subagent" => {
                payload["source"] = json!({"subagent": {"thread_spawn": {"parent_thread_id": "parent"}}});
            }
            _ => payload["source"] = json!("vscode"),
        }
        one(
            &json!({"type": "session_meta", "timestamp": "2026-08-01T05:17:41.000Z", "payload": payload}).to_string(),
            &mut state,
        );
        one(&turn_context(), &mut state);
        let cumulative = json!({"input_tokens": 500, "cached_input_tokens": 200, "cache_write_input_tokens": 20,
            "output_tokens": 60, "reasoning_output_tokens": 15, "total_tokens": 560});
        let first = counted(mixed_request(), Some(cumulative.clone()));
        let record = one(&first, &mut state).unwrap_or_else(|| panic!("{source}: first request billed"));
        assert_eq!(record.session_id, "child");
        assert_eq!(record.totals.uncached_input_tokens, 60);
        assert_eq!(record.totals.output_tokens, 20);
        assert!(one(&first, &mut state).is_none(), "{source}: replay");
        assert!(one(&counted(counters(10, 2), Some(cumulative.clone())), &mut state).is_none());
        let mut next = cumulative.clone();
        next["input_tokens"] = json!(510);
        next["output_tokens"] = json!(62);
        next["total_tokens"] = json!(572);
        assert_eq!(
            one(&counted(counters(10, 2), Some(next)), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            2,
            "{source}"
        );
        assert_eq!(state.malformed_records(), 0, "{source}");
    }
}

#[test]
fn rejects_an_initial_snapshot_with_an_impossible_inherited_baseline() {
    let bad = [
        (90, 40, 60, 20, 10),
        (200, 10, 60, 20, 5),
        (200, 40, 20, 20, 10),
        (200, 40, 60, 5, 10),
        (200, 40, 60, 20, 3),
        (110, 40, 60, 20, 10),
        (200, 30, 60, 20, 20),
    ];
    for (input, output, cached, write, reasoning) in bad {
        let cumulative = json!({"input_tokens": input, "cached_input_tokens": cached,
            "cache_write_input_tokens": write, "output_tokens": output,
            "reasoning_output_tokens": reasoning, "total_tokens": input + output});
        let mut state = started();
        assert!(one(&counted(mixed_request(), Some(cumulative)), &mut state).is_none());
        assert_eq!(state.malformed_records(), 1, "{input}/{output}");
    }
}

#[test]
fn skips_malformed_request_and_cumulative_counters_and_recovers() {
    for malformed in ["request", "cumulative"] {
        let mut state = started();
        let request = counters(100, 20);
        one(&counted(request.clone(), Some(request.clone())), &mut state);
        let (last, total) = if malformed == "request" {
            let mut bad = request.clone();
            bad["cached_input_tokens"] = json!(-1);
            (bad, counters(200, 40))
        } else {
            let mut bad = counters(200, 40);
            bad["output_tokens"] = json!("40");
            (request.clone(), bad)
        };
        assert!(one(&counted(last, Some(total)), &mut state).is_none(), "{malformed}");
        assert_eq!(state.malformed_records(), 1);
        let next = if malformed == "request" {
            counters(300, 60)
        } else {
            counters(200, 40)
        };
        assert_eq!(
            one(&counted(request, Some(next)), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            20,
            "{malformed}"
        );
        assert_eq!(state.malformed_records(), 1);
    }
}

#[test]
fn bills_only_the_reported_request_when_usage_records_sit_between_snapshots() {
    let mut state = started();
    let usage_record = |usage: Value| {
        json!({"type": "token_usage_record", "timestamp": "2026-08-01T05:17:45.000Z", "payload": {"usage": usage}})
            .to_string()
    };
    one(&counted(counters(100, 20), Some(counters(100, 20))), &mut state);
    for usage in [counters(40, 5), counters(60, 15), counters(30, 3)] {
        assert!(one(&usage_record(usage), &mut state).is_none());
    }
    assert_eq!(
        one(&counted(counters(100, 20), Some(counters(200, 40))), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        20
    );
    // Records explained by an earlier snapshot cannot bridge a later gap.
    one(&usage_record(counters(10, 2)), &mut state);
    assert!(one(&counted(counters(10, 2), Some(counters(340, 65))), &mut state).is_none());
    assert_eq!(state.malformed_records(), 1);
}

#[test]
fn does_not_bill_a_context_window_estimate_or_lose_the_following_real_request() {
    let mut state = started();
    one(&counted(counters(100, 20), Some(counters(100, 20))), &mut state);
    let mut estimate = counters(0, 0);
    estimate["total_tokens"] = json!(1000);
    let mut last = estimate.clone();
    last["total_tokens"] = json!(880);
    assert!(
        one(
            &counted_at(TS, last, Some(estimate), json!({"model_context_window": 1000})),
            &mut state
        )
        .is_none()
    );
    let mut next_total = counters(10, 2);
    next_total["total_tokens"] = json!(1012);
    assert_eq!(
        one(&counted(counters(10, 2), Some(next_total)), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        2
    );
    assert_eq!(state.malformed_records(), 0);
}

#[test]
fn accepts_the_post_compaction_context_marker_without_a_malformed_record() {
    for prior_request in [false, true] {
        let mut state = started();
        if prior_request {
            one(&counted(counters(100, 20), Some(counters(100, 20))), &mut state);
        }
        let mut marker_last = counters(0, 0);
        marker_last["total_tokens"] = json!(26387);
        let marker = counted_at(
            TS,
            marker_last,
            Some(counters(0, 0)),
            json!({"model_context_window": 475000}),
        );
        assert!(one(&marker, &mut state).is_none());
        assert_eq!(
            one(&counted(counters(30, 5), Some(counters(30, 5))), &mut state)
                .unwrap()
                .totals
                .output_tokens,
            5
        );
        assert_eq!(state.malformed_records(), 0);
    }
}

#[test]
fn bills_the_first_request_after_a_resume_restarts_the_cumulative_counters() {
    let mut state = started();
    one(&counted(counters(100, 20), Some(counters(100, 20))), &mut state);
    assert_eq!(
        one(&counted(counters(30, 5), Some(counters(30, 5))), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        5
    );
    assert_eq!(
        one(&counted(counters(10, 2), Some(counters(40, 7))), &mut state)
            .unwrap()
            .totals
            .output_tokens,
        2
    );
    assert_eq!(state.malformed_records(), 0);
}

#[test]
fn ignores_a_replay_of_the_current_sequences_first_request_without_rewinding() {
    let mut state = started();
    let request = counters(100, 20);
    let processed: Vec<u64> = [
        counted(request.clone(), Some(request.clone())),
        counted(request.clone(), Some(counters(200, 40))),
        counted(request.clone(), Some(request.clone())),
        counted(request.clone(), Some(counters(300, 60))),
    ]
    .iter()
    .map(|line| one(line, &mut state).map_or(0, |r| total_tokens(&r.totals)))
    .collect();
    assert_eq!(processed, vec![120, 120, 0, 120]);
    assert_eq!(state.malformed_records(), 0);
}

mod forks {
    use super::*;

    fn meta(id: &str, timestamp: &str, forked_from: Option<&str>, spawn_parent: Option<&str>) -> String {
        let mut payload = json!({"id": id});
        if let Some(parent) = forked_from {
            payload["forked_from_id"] = json!(parent);
        }
        if let Some(parent) = spawn_parent {
            payload["source"] = json!({"subagent": {"thread_spawn": {"parent_thread_id": parent}}});
        }
        json!({"type": "session_meta", "timestamp": timestamp, "payload": payload}).to_string()
    }

    #[test]
    fn drops_the_restamped_copied_burst_and_keeps_the_first_real_event() {
        let mut state = CodexScanState::new();
        let instant = "2026-08-01T05:00:00.000Z";
        one(&meta("child", instant, Some("parent"), None), &mut state);
        one(&meta("parent", instant, None, None), &mut state);
        one(&stamped(instant, &turn_context()), &mut state);

        assert!(
            one(
                &stamped(
                    "2026-08-01T05:00:00.001Z",
                    &counted(counters(100, 10), Some(counters(100, 10)))
                ),
                &mut state
            )
            .is_none()
        );
        assert!(
            one(
                &stamped(
                    "2026-08-01T05:00:00.002Z",
                    &counted(counters(200, 20), Some(counters(300, 30)))
                ),
                &mut state
            )
            .is_none()
        );
        let real = one(
            &stamped(
                "2026-08-01T05:00:06.000Z",
                &counted(counters(200, 20), Some(counters(500, 50))),
            ),
            &mut state,
        )
        .unwrap();
        assert_eq!(real.session_id, "child");
        assert_eq!(real.totals.output_tokens, 20);
        assert!(
            one(
                &stamped(
                    "2026-08-01T05:00:06.100Z",
                    &counted(counters(400, 40), Some(counters(900, 90)))
                ),
                &mut state
            )
            .is_some()
        );
        assert_eq!(state.malformed_records(), 0);
    }

    #[test]
    fn recognizes_subagent_spawns_without_forked_from_id() {
        let mut state = CodexScanState::new();
        let instant = "2026-08-01T05:00:00.000Z";
        one(&meta("child", instant, None, Some("parent")), &mut state);
        one(&stamped(instant, &turn_context()), &mut state);
        assert!(
            one(
                &stamped("2026-08-01T05:00:00.001Z", &legacy_count(100, 0, 10, 0)),
                &mut state
            )
            .is_none()
        );
    }

    #[test]
    fn does_not_suppress_anything_in_a_rollout_that_is_not_a_fork() {
        let mut state = CodexScanState::new();
        one(&meta("root", "2026-08-01T05:00:00.000Z", None, None), &mut state);
        one(&stamped("2026-08-01T05:00:00.100Z", &turn_context()), &mut state);
        assert!(
            one(
                &stamped("2026-08-01T05:00:00.200Z", &legacy_count(100, 0, 10, 0)),
                &mut state
            )
            .is_some()
        );
    }

    #[test]
    fn forgets_the_old_sequence_start_when_a_copied_zero_baseline_rebases() {
        let mut state = CodexScanState::new();
        let request = counters(100, 20);
        let mut billed = |line: String| one(&line, &mut state).map_or(0, |r| total_tokens(&r.totals));
        billed(stamped("2026-08-01T04:59:00.000Z", &turn_context()));
        let first = billed(stamped(
            "2026-08-01T04:59:01.000Z",
            &counted(request.clone(), Some(request.clone())),
        ));
        billed(meta("child", "2026-08-01T05:00:00.000Z", Some("parent"), None));
        let mut zero_last = counters(0, 0);
        zero_last["total_tokens"] = json!(26387);
        let copied = billed(stamped(
            "2026-08-01T05:00:00.001Z",
            &counted(zero_last, Some(counters(0, 0))),
        ));
        let after_burst = billed(stamped(
            "2026-08-01T05:00:06.000Z",
            &counted(request.clone(), Some(request.clone())),
        ));
        let next = billed(stamped(
            "2026-08-01T05:00:06.100Z",
            &counted(counters(30, 5), Some(counters(130, 25))),
        ));
        assert_eq!([first, copied, after_burst, next], [120, 0, 120, 35]);
        assert_eq!(state.malformed_records(), 0);
    }

    #[test]
    fn bills_the_childs_first_request_when_its_turn_is_interrupted_before_any_snapshot() {
        let mut state = CodexScanState::new();
        let instant = "2026-08-01T05:00:00.000Z";
        let request = |ts: &str, usage: Value| {
            json!({"type": "token_usage_record", "timestamp": ts, "payload": {"usage": usage}}).to_string()
        };
        let lines = [
            meta("child", instant, Some("parent"), None),
            stamped(instant, &turn_context()),
            request("2026-08-01T05:00:00.001Z", counters(100, 20)),
            stamped(
                "2026-08-01T05:00:00.001Z",
                &counted(counters(100, 20), Some(counters(100, 20))),
            ),
            request("2026-08-01T05:00:06.000Z", counters(150, 10)),
            request("2026-08-01T05:00:10.000Z", counters(200, 30)),
            stamped(
                "2026-08-01T05:00:10.000Z",
                &counted(counters(200, 30), Some(counters(450, 60))),
            ),
        ];
        let billed: Vec<u64> = lines
            .iter()
            .flat_map(|line| parse_codex_line(line, &mut state))
            .map(|r| total_tokens(&r.totals))
            .collect();
        assert_eq!(billed, vec![160, 230]);
        assert_eq!(state.malformed_records(), 0);
        let _ = state.last_cumulative();
    }
}
