//! Tests ported from t3code `codexUsageLimits.test.ts` (MIT, © 2026 T3 Tools Inc., commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`), plus a real `account/rateLimits/read` shape
//! captured from codex-cli 0.167.0.

use serde_json::json;

use super::*;

const CHECKED_AT: &str = "2026-07-18T10:00:00.000Z";

fn window(
    id: &str,
    kind: ProviderUsageWindowKind,
    label: &str,
    used: f64,
    resets: Option<&str>,
    mins: Option<u64>,
) -> ProviderUsageWindow {
    ProviderUsageWindow {
        id: id.to_string(),
        kind,
        label: label.to_string(),
        used_percent: used,
        resets_at: resets.map(str::to_string),
        window_duration_mins: mins,
    }
}

#[test]
fn shows_an_enterprise_monthly_credit_allowance_without_a_duration() {
    let snapshot = json!({"limitId": "codex", "planType": "enterprise_cbp_usage_based", "primary": null,
        "secondary": null, "individualLimit": {"remainingPercent": 99, "resetsAt": 1_784_500_000}});
    let response = json!({"rateLimits": {"limitId": "spark"}, "rateLimitsByLimitId": {"codex": snapshot}});
    let limits = codex_rate_limits_to_limits(&response, CHECKED_AT);
    assert_eq!(
        limits.windows,
        vec![window(
            "individual",
            ProviderUsageWindowKind::Monthly,
            "Monthly credit limit",
            1.0,
            Some("2026-07-19T22:26:40.000Z"),
            None
        )]
    );
}

#[test]
fn maps_primary_and_secondary_onto_session_and_weekly_windows() {
    let response = json!({"rateLimits": {"planType": "plus",
        "primary": {"usedPercent": 12, "resetsAt": 1_784_000_000, "windowDurationMins": 300},
        "secondary": {"usedPercent": 47, "resetsAt": 1_784_500_000, "windowDurationMins": 10080}}});
    let limits = codex_rate_limits_to_limits(&response, CHECKED_AT);
    assert_eq!(limits.checked_at, CHECKED_AT);
    assert_eq!(limits.windows.len(), 2);
    assert_eq!(limits.windows[0].id, "primary");
    assert_eq!(limits.windows[0].kind, ProviderUsageWindowKind::Session);
    assert_eq!(limits.windows[0].label, "Session");
    assert_eq!(limits.windows[0].window_duration_mins, Some(300));
    assert_eq!(limits.windows[0].resets_at.as_deref(), Some("2026-07-14T03:33:20.000Z"));
    assert_eq!(limits.windows[1].kind, ProviderUsageWindowKind::Weekly);
    assert_eq!(limits.windows[1].used_percent, 47.0);
}

#[test]
fn without_durations_paid_plans_use_session_and_weekly_and_free_uses_monthly() {
    let paid =
        json!({"rateLimits": {"planType": "pro", "primary": {"usedPercent": 1}, "secondary": {"usedPercent": 2}}});
    let kinds: Vec<_> = codex_rate_limits_to_limits(&paid, CHECKED_AT)
        .windows
        .iter()
        .map(|w| w.kind)
        .collect();
    assert_eq!(
        kinds,
        vec![ProviderUsageWindowKind::Session, ProviderUsageWindowKind::Weekly]
    );

    let free = json!({"rateLimits": {"planType": "free", "primary": {"usedPercent": 1}}});
    let limits = codex_rate_limits_to_limits(&free, CHECKED_AT);
    assert_eq!(limits.windows[0].kind, ProviderUsageWindowKind::Monthly);
    assert_eq!(limits.windows[0].label, "Monthly");
}

#[test]
fn model_specific_limits_stay_out_of_the_main_rows_and_percent_is_clamped() {
    let spark = json!({"rateLimits": {"limitId": "codex_bengalfox", "primary": {"usedPercent": 10}}});
    assert!(codex_rate_limits_to_limits(&spark, CHECKED_AT).windows.is_empty());
    let over = json!({"rateLimits": {"primary": {"usedPercent": 140}, "secondary": {"usedPercent": -3}}});
    let used: Vec<_> = codex_rate_limits_to_limits(&over, CHECKED_AT)
        .windows
        .iter()
        .map(|w| w.used_percent)
        .collect();
    assert_eq!(used, vec![100.0, 0.0]);
    assert_eq!(clamp_percent(f64::NAN), 0.0);
}

#[test]
fn reads_the_real_account_rate_limits_response_shape() {
    // Captured from `codex app-server` (codex-cli 0.167.0): a pro plan with one weekly window.
    let response = json!({
        "ordinaryUsageAllowed": true,
        "rateLimits": {"limitId": "codex", "limitName": null, "normalModelSlug": null,
            "primary": {"usedPercent": 48, "windowDurationMins": 10080, "resetsAt": 1794380683},
            "secondary": null, "credits": {"hasCredits": true, "unlimited": false, "balance": "62500.0"},
            "individualLimit": null, "spendControlReached": false, "planType": "pro", "rateLimitReachedType": null},
        "rateLimitsByLimitId": {"codex": {"limitId": "codex", "primary":
            {"usedPercent": 48, "windowDurationMins": 10080, "resetsAt": 1794380683}, "secondary": null,
            "planType": "pro"}},
        "rateLimitResetCredits": {"availableCount": 2, "credits": [
            {"id": "a", "resetType": "codexRateLimits", "status": "available", "grantedAt": 1, "expiresAt": 1796164014},
            {"id": "b", "resetType": "codexRateLimits", "status": "available", "grantedAt": 2, "expiresAt": 1796068340},
            {"id": "c", "resetType": "codexRateLimits", "status": "redeemed", "grantedAt": 3, "expiresAt": 1700000000}]}
    });
    let limits = codex_rate_limits_to_limits(&response, CHECKED_AT);
    assert_eq!(limits.windows.len(), 1);
    assert_eq!(limits.windows[0].kind, ProviderUsageWindowKind::Weekly);
    assert_eq!(limits.windows[0].used_percent, 48.0);
    assert_eq!(limits.windows[0].window_duration_mins, Some(10080));
    let credits = limits.reset_credits.unwrap();
    assert_eq!(credits.available_count, 2);
    // Redeemed credits do not count toward the next expiry; the earliest available one wins.
    assert_eq!(credits.next_expires_at.as_deref(), Some("2026-11-30T19:52:20.000Z"));
}

#[test]
fn an_empty_response_yields_no_windows_and_claude_is_marked_unavailable() {
    assert!(codex_rate_limits_to_limits(&json!({}), CHECKED_AT).windows.is_empty());
    let claude = claude_limits_unavailable(CHECKED_AT);
    assert!(claude.windows.is_empty());
    assert_eq!(
        claude.unavailable.unwrap().reason,
        ProviderUsageUnavailableReason::Unsupported
    );
}
