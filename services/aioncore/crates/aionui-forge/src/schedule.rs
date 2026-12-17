//! Poll cadence for watched pull requests.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/experimental/forge/src/schedule.ts`.

use std::time::Duration;

use aionui_api_types::{ChangeRequestSnapshot, ChangeRequestState, ChecksRollup, ForgeFailure, Mergeability};

/// Resolved intervals that pace polling. Defaults are upstream's: 30 s, 2 min, 10 min.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PollIntervals {
    /// Delay while checks run or mergeability is unknown.
    pub active: Duration,
    /// Delay for a closed request or an open request whose checks have settled.
    pub idle: Duration,
    /// Largest delay after consecutive failures.
    pub max_backoff: Duration,
}

impl Default for PollIntervals {
    fn default() -> Self {
        Self {
            active: Duration::from_secs(30),
            idle: Duration::from_secs(120),
            max_backoff: Duration::from_secs(600),
        }
    }
}

/// Choose the delay before the next poll of one pull request. Failures back
/// off exponentially from the active interval; merged pull requests stop
/// polling, while closed ones use the idle cadence to detect reopening.
///
/// `failures` counts consecutive failures, including `result` when it is one.
/// Returns `None` after a terminal state.
pub fn next_poll_delay(
    result: &Result<ChangeRequestSnapshot, ForgeFailure>,
    failures: u32,
    intervals: &PollIntervals,
) -> Option<Duration> {
    match result {
        Err(_) => {
            // `2 ** failures` with a cap; saturate instead of overflowing.
            let factor = 1u32.checked_shl(failures).unwrap_or(u32::MAX);
            Some(intervals.max_backoff.min(intervals.active.saturating_mul(factor)))
        }
        Ok(snapshot) => match snapshot.state {
            ChangeRequestState::Merged => None,
            ChangeRequestState::Closed => Some(intervals.idle),
            ChangeRequestState::Open => Some(
                if snapshot.checks_rollup == ChecksRollup::Pending || snapshot.mergeability == Mergeability::Unknown {
                    intervals.active
                } else {
                    intervals.idle
                },
            ),
        },
    }
}

#[cfg(test)]
#[path = "schedule_test.rs"]
mod tests;
