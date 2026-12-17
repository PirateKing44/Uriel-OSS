//! Ported from the cadence cases of DeepSeek Harness
//! `packages/experimental/forge/tests/watch.spec.ts` (MIT, © 2026 DeepSeek,
//! commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).

use aionui_api_types::{ChangeRequestState::*, ChecksRollup, ForgeFailureCode, Mergeability};

use super::*;
use crate::test_support::snapshot;

fn intervals() -> PollIntervals {
    PollIntervals {
        active: Duration::from_millis(1000),
        idle: Duration::from_millis(5000),
        max_backoff: Duration::from_millis(8000),
    }
}

fn delay(result: Result<ChangeRequestSnapshot, ForgeFailure>, failures: u32) -> Option<Duration> {
    next_poll_delay(&result, failures, &intervals())
}

fn ms(n: u64) -> Option<Duration> {
    Some(Duration::from_millis(n))
}

#[test]
fn pending_checks_and_unknown_mergeability_poll_at_the_active_interval() {
    assert_eq!(
        delay(Ok(snapshot(1, Open, ChecksRollup::Pending, Mergeability::Mergeable)), 0),
        ms(1000)
    );
    assert_eq!(
        delay(Ok(snapshot(1, Open, ChecksRollup::Success, Mergeability::Unknown)), 0),
        ms(1000)
    );
}

#[test]
fn settled_work_polls_at_the_idle_interval() {
    for rollup in [ChecksRollup::Success, ChecksRollup::Failure, ChecksRollup::None] {
        assert_eq!(
            delay(Ok(snapshot(1, Open, rollup, Mergeability::Mergeable)), 0),
            ms(5000)
        );
    }
}

#[test]
fn merged_stops_and_closed_keeps_the_idle_cadence_to_see_a_reopening() {
    assert_eq!(
        delay(Ok(snapshot(1, Merged, ChecksRollup::Pending, Mergeability::Unknown)), 0),
        None
    );
    assert_eq!(
        delay(Ok(snapshot(1, Closed, ChecksRollup::Pending, Mergeability::Unknown)), 0),
        ms(5000)
    );
}

#[test]
fn failures_back_off_exponentially_up_to_the_cap() {
    let failure = || {
        Err(ForgeFailure {
            code: ForgeFailureCode::Unavailable,
            message: "down".into(),
        })
    };
    let delays: Vec<_> = (1..=5).map(|failures| delay(failure(), failures)).collect();
    assert_eq!(delays, [ms(2000), ms(4000), ms(8000), ms(8000), ms(8000)]);
    // An absurd streak must not overflow.
    assert_eq!(delay(failure(), 500), ms(8000));
}
