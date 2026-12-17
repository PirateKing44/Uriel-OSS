//! Shared fixtures for the crate's unit tests.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use aionui_api_types::{
    ChangeRequestRef, ChangeRequestSnapshot, ChangeRequestState, ChecksRollup, ForgeRepository, MergeMethod,
    Mergeability, ReviewDecision,
};
use async_trait::async_trait;

use crate::github::gh::{GhError, GhOutput, GhRunner};
use crate::github::provider::{ActionFailure, FetchResults, ForgeProvider};
use crate::references::Lookup;

pub fn demo() -> ForgeRepository {
    ForgeRepository {
        forge: "github".into(),
        host: "github.com".into(),
        owner: "octo".into(),
        name: "demo".into(),
    }
}

pub fn pull(number: u64) -> ChangeRequestRef {
    ChangeRequestRef {
        repository: demo(),
        number,
    }
}

pub fn snapshot(
    number: u64,
    state: ChangeRequestState,
    rollup: ChecksRollup,
    mergeability: Mergeability,
) -> ChangeRequestSnapshot {
    ChangeRequestSnapshot {
        reference: pull(number),
        url: format!("https://github.com/octo/demo/pull/{number}"),
        title: format!("Change {number}"),
        state,
        draft: false,
        author: Some("octo".into()),
        head_branch: format!("topic-{number}"),
        head_sha: "f".repeat(40),
        base_branch: "main".into(),
        additions: 1,
        deletions: 0,
        mergeability,
        merge_ready: false,
        merge_methods: vec![MergeMethod::Merge],
        review_decision: ReviewDecision::None,
        checks: vec![],
        checks_rollup: rollup,
        checks_truncated: false,
        unresolved_threads: 0,
        updated_at: "2026-10-09T01:02:03Z".into(),
        closed_at: None,
    }
}

pub fn output(stdout: &str, exit_code: i32, stderr: &str) -> GhOutput {
    GhOutput {
        exit_code,
        stdout: stdout.into(),
        stderr: stderr.into(),
    }
}

type Reply = Box<dyn Fn(&[String]) -> Result<GhOutput, GhError> + Send + Sync>;

/// A `gh` stand-in that records the arguments of every call.
pub struct FakeGh {
    pub calls: Mutex<Vec<Vec<String>>>,
    reply: Reply,
}

impl FakeGh {
    pub fn new(reply: impl Fn(&[String]) -> Result<GhOutput, GhError> + Send + Sync + 'static) -> Self {
        Self {
            calls: Mutex::new(Vec::new()),
            reply: Box::new(reply),
        }
    }

    pub fn calls(&self) -> Vec<Vec<String>> {
        self.calls.lock().unwrap().clone()
    }
}

#[async_trait]
impl GhRunner for FakeGh {
    async fn run(&self, args: &[String], _cwd: Option<PathBuf>) -> Result<GhOutput, GhError> {
        self.calls.lock().unwrap().push(args.to_vec());
        (self.reply)(args)
    }
}

type Script = Box<dyn Fn(usize, &[ChangeRequestRef]) -> FetchResults + Send + Sync>;

pub fn open(number: u64) -> ChangeRequestSnapshot {
    snapshot(
        number,
        ChangeRequestState::Open,
        ChecksRollup::Success,
        Mergeability::Mergeable,
    )
}

/// A provider with scripted fetch results that records what it was asked.
pub struct FakeProvider {
    script: Script,
    delay: Duration,
    calls: Mutex<Vec<Vec<u64>>>,
    pub lookups: Mutex<Vec<Lookup>>,
    pub heads: Mutex<Vec<(String, String)>>,
    pub actions: Mutex<Vec<String>>,
    pub lookup_reply: Mutex<Option<String>>,
    pub head_reply: Mutex<Vec<ChangeRequestRef>>,
    pub action_reply: Mutex<Option<ActionFailure>>,
}

impl FakeProvider {
    fn build(script: Script, delay: Duration) -> Arc<Self> {
        Arc::new(Self {
            script,
            delay,
            calls: Mutex::new(Vec::new()),
            lookups: Mutex::new(Vec::new()),
            heads: Mutex::new(Vec::new()),
            actions: Mutex::new(Vec::new()),
            lookup_reply: Mutex::new(None),
            head_reply: Mutex::new(Vec::new()),
            action_reply: Mutex::new(None),
        })
    }

    pub fn new(script: impl Fn(usize, &[ChangeRequestRef]) -> FetchResults + Send + Sync + 'static) -> Arc<Self> {
        Self::build(Box::new(script), Duration::ZERO)
    }

    /// Every fetch answers "open and settled" after `delay`.
    pub fn slow(delay: Duration) -> Arc<Self> {
        Self::build(
            Box::new(|_, refs| refs.iter().map(|r| (r.clone(), Ok(open(r.number)))).collect()),
            delay,
        )
    }

    pub fn calls(&self) -> Vec<Vec<u64>> {
        self.calls.lock().unwrap().clone()
    }
}

#[async_trait]
impl ForgeProvider for FakeProvider {
    fn repository_from_remote(&self, url: &str) -> Option<ForgeRepository> {
        crate::github::urls::parse_remote_url(url)
            .filter(|l| l.host == "github.com")
            .map(|l| ForgeRepository {
                forge: "github".into(),
                host: l.host,
                owner: l.owner,
                name: l.name,
            })
    }
    fn change_request_from_url(&self, url: &str) -> Option<ChangeRequestRef> {
        let parsed = crate::github::urls::parse_pull_request_url(url).filter(|p| p.location.host == "github.com")?;
        Some(ChangeRequestRef {
            repository: ForgeRepository {
                forge: "github".into(),
                host: parsed.location.host,
                owner: parsed.location.owner,
                name: parsed.location.name,
            },
            number: parsed.number,
        })
    }
    fn change_request_url(&self, r: &ChangeRequestRef) -> String {
        format!(
            "https://{}/{}/{}/pull/{}",
            r.repository.host, r.repository.owner, r.repository.name, r.number
        )
    }
    async fn fetch(&self, refs: &[ChangeRequestRef]) -> FetchResults {
        let index = {
            let mut calls = self.calls.lock().unwrap();
            calls.push(refs.iter().map(|r| r.number).collect());
            calls.len() - 1
        };
        if !self.delay.is_zero() {
            tokio::time::sleep(self.delay).await;
        }
        (self.script)(index, refs)
    }
    async fn find_by_head(&self, repository: &ForgeRepository, branch: &str) -> Result<Vec<ChangeRequestRef>, String> {
        self.heads
            .lock()
            .unwrap()
            .push((format!("{}/{}", repository.owner, repository.name), branch.to_owned()));
        Ok(self.head_reply.lock().unwrap().clone())
    }
    async fn lookup_url(&self, lookup: &Lookup, _cwd: Option<PathBuf>) -> Result<String, String> {
        self.lookups.lock().unwrap().push(lookup.clone());
        self.lookup_reply
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| "no reply".to_owned())
    }
    async fn mark_ready(&self, r: &ChangeRequestRef) -> Option<ActionFailure> {
        self.actions.lock().unwrap().push(format!("ready {}", r.number));
        self.action_reply.lock().unwrap().clone()
    }
    async fn merge(&self, r: &ChangeRequestRef, method: MergeMethod, head_sha: &str) -> Option<ActionFailure> {
        self.actions
            .lock()
            .unwrap()
            .push(format!("merge {} {} {}", r.number, method.as_str(), head_sha));
        self.action_reply.lock().unwrap().clone()
    }
}
