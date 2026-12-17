//! Cases from DeepSeek Harness `packages/experimental/forge/tests/watch.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159):
//! fetch at once, batching, active/idle cadence, terminal stop, backoff and
//! reset, refresh coalescing, and the fetch deadline. Time is paused, so the
//! intervals below are exact.

use std::sync::Mutex;

use aionui_api_types::{ChangeRequestState, ChecksRollup, Mergeability};

use super::*;
use crate::test_support::{FakeProvider, open, pull, snapshot};

#[derive(Default)]
struct Collect(Mutex<Vec<PollUpdate>>);

#[async_trait]
impl PollSink for Collect {
    async fn publish(&self, update: PollUpdate) {
        self.0.lock().unwrap().push(update);
    }
}

impl Collect {
    fn updates(&self) -> Vec<PollUpdate> {
        self.0.lock().unwrap().clone()
    }
}

fn pending(number: u64) -> ChangeRequestSnapshot {
    snapshot(
        number,
        ChangeRequestState::Open,
        ChecksRollup::Pending,
        Mergeability::Mergeable,
    )
}

fn merged(number: u64) -> ChangeRequestSnapshot {
    snapshot(
        number,
        ChangeRequestState::Merged,
        ChecksRollup::Success,
        Mergeability::Mergeable,
    )
}

fn down() -> Result<ChangeRequestSnapshot, ForgeFailure> {
    Err(ForgeFailure {
        code: ForgeFailureCode::Unavailable,
        message: "down".into(),
    })
}

fn intervals() -> PollIntervals {
    PollIntervals {
        active: Duration::from_millis(1000),
        idle: Duration::from_millis(5000),
        max_backoff: Duration::from_millis(8000),
    }
}

fn start(provider: &Arc<FakeProvider>, timeout_ms: u64) -> (Poller, Arc<Collect>) {
    let sink = Arc::new(Collect::default());
    let poller = Poller::spawn(
        provider.clone(),
        sink.clone(),
        intervals(),
        Duration::from_millis(timeout_ms),
    );
    (poller, sink)
}

async fn advance(ms: u64) {
    tokio::time::sleep(Duration::from_millis(ms)).await;
}

#[tokio::test(start_paused = true)]
async fn fetches_a_new_watch_at_once_and_reports_the_result() {
    let provider = FakeProvider::new(|_, refs| refs.iter().map(|r| (r.clone(), Ok(open(r.number)))).collect());
    let (poller, sink) = start(&provider, 30_000);
    poller.watch("a", pull(1), 0);
    advance(1).await;
    let updates = sink.updates();
    assert_eq!(updates.len(), 1);
    assert_eq!(updates[0].id, "a");
    assert!(updates[0].result.is_ok());
    assert_eq!(updates[0].failures, 0);
}

#[tokio::test(start_paused = true)]
async fn batches_due_pull_requests_into_one_fetch() {
    let provider = FakeProvider::new(|_, refs| refs.iter().map(|r| (r.clone(), Ok(open(r.number)))).collect());
    let (poller, _sink) = start(&provider, 30_000);
    for (id, number) in [("a", 1), ("b", 2), ("c", 3)] {
        poller.watch(id, pull(number), 0);
    }
    advance(1).await;
    let calls = provider.calls();
    assert_eq!(calls.len(), 1);
    let mut numbers = calls[0].clone();
    numbers.sort_unstable();
    assert_eq!(numbers, [1, 2, 3]);
}

#[tokio::test(start_paused = true)]
async fn polls_pending_work_actively_settled_work_idly_and_stops_at_merge() {
    // pending (1s) -> pending (1s) -> settled (5s) -> merged (stop)
    let provider = FakeProvider::new(|call, refs| {
        let number = refs[0].number;
        let result = match call {
            0 | 1 => pending(number),
            2 => open(number),
            _ => merged(number),
        };
        vec![(refs[0].clone(), Ok(result))]
    });
    let (poller, sink) = start(&provider, 30_000);
    poller.watch("a", pull(1), 0);
    advance(10).await; // call 0 at t=0
    assert_eq!(provider.calls().len(), 1);
    advance(1000).await; // call 1 at t=1000
    assert_eq!(provider.calls().len(), 2);
    advance(1000).await; // call 2 at t=2000 -> settled, next in 5000
    assert_eq!(provider.calls().len(), 3);
    advance(4900).await;
    assert_eq!(provider.calls().len(), 3);
    advance(200).await; // call 3 at t=7000 -> merged
    assert_eq!(provider.calls().len(), 4);
    advance(60_000).await;
    assert_eq!(provider.calls().len(), 4, "a merged pull request is not polled again");
    let last = sink.updates().pop().unwrap();
    assert!(last.terminal);
}

#[tokio::test(start_paused = true)]
async fn backs_off_after_consecutive_failures_up_to_the_cap_and_resets_after_success() {
    let provider = FakeProvider::new(|call, refs| {
        let result = if call < 5 { down() } else { Ok(pending(refs[0].number)) };
        vec![(refs[0].clone(), result)]
    });
    let (poller, sink) = start(&provider, 30_000);
    poller.watch("a", pull(1), 0);
    // Failures 1..=5 wait 2s, 4s, 8s, 8s, 8s (cap), measured from each fetch.
    let mut elapsed = 0;
    for wait in [0, 2000, 4000, 8000, 8000] {
        advance(wait + 10).await;
        elapsed += wait + 10;
    }
    assert_eq!(provider.calls().len(), 5, "after {elapsed}ms");
    advance(8000).await;
    assert_eq!(provider.calls().len(), 6);
    let updates = sink.updates();
    assert_eq!(
        updates.iter().map(|u| u.failures).collect::<Vec<_>>(),
        [1, 2, 3, 4, 5, 0]
    );
    // After the success the cadence is the active interval again.
    advance(1010).await;
    assert_eq!(provider.calls().len(), 7);
}

#[tokio::test(start_paused = true)]
async fn refreshes_a_terminal_watch_and_coalesces_refreshes_during_a_fetch() {
    let provider = FakeProvider::slow(Duration::from_millis(100));
    let (poller, _sink) = start(&provider, 30_000);
    poller.watch("a", pull(1), 0);
    advance(150).await;
    assert_eq!(provider.calls().len(), 1);
    // Three refreshes while the next fetch is running become one extra fetch.
    poller.refresh("a");
    advance(10).await;
    poller.refresh("a");
    poller.refresh("a");
    advance(500).await;
    assert_eq!(provider.calls().len(), 3);
}

#[tokio::test(start_paused = true)]
async fn reports_unavailable_when_a_fetch_outlives_its_deadline() {
    let provider = FakeProvider::slow(Duration::from_secs(60));
    let (poller, sink) = start(&provider, 500);
    poller.watch("a", pull(1), 0);
    advance(600).await;
    let updates = sink.updates();
    assert_eq!(updates.len(), 1);
    let failure = updates[0].result.as_ref().unwrap_err();
    assert_eq!(failure.code, ForgeFailureCode::Unavailable);
    assert_eq!(failure.message, "fetch timed out after 500ms");
}

#[tokio::test(start_paused = true)]
async fn stops_polling_an_unwatched_pull_request() {
    let provider = FakeProvider::new(|_, refs| refs.iter().map(|r| (r.clone(), Ok(pending(r.number)))).collect());
    let (poller, _sink) = start(&provider, 30_000);
    poller.watch("a", pull(1), 0);
    advance(10).await;
    poller.unwatch("a");
    advance(10_000).await;
    assert_eq!(provider.calls().len(), 1);
}
