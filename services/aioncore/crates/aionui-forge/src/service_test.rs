//! Service behaviour against an in-memory database and a scripted provider.

use std::sync::Mutex;
use std::time::Duration;

use aionui_api_types::{ChangeRequestState, ChecksRollup, MergeMethod, Mergeability, WebSocketMessage};
use aionui_db::models::{ConversationRow, MessageRow};
use aionui_db::{IConversationRepository, SqliteConversationRepository, SqlitePullRequestStore, init_database_memory};
use serde_json::{Value, json};

use super::*;
use crate::test_support::{FakeProvider, open, pull, snapshot};

const USER: &str = "system_default_user";

#[derive(Default)]
struct Capture(Mutex<Vec<WebSocketMessage<Value>>>);

impl EventBroadcaster for Capture {
    fn broadcast(&self, event: WebSocketMessage<Value>) {
        self.0.lock().unwrap().push(event);
    }
}

impl Capture {
    fn changes(&self) -> Vec<Value> {
        self.0
            .lock()
            .unwrap()
            .iter()
            .filter(|e| e.name == PULL_REQUEST_CHANGED_EVENT)
            .map(|e| e.data.clone())
            .collect()
    }
}

struct Fixture {
    service: Arc<PullRequestService>,
    provider: Arc<FakeProvider>,
    events: Arc<Capture>,
    repo: Arc<SqliteConversationRepository>,
    _db: aionui_db::Database,
}

async fn fixture(provider: Arc<FakeProvider>, observe: bool) -> Fixture {
    let db = init_database_memory().await.unwrap();
    let store: Arc<dyn IPullRequestStore> = Arc::new(SqlitePullRequestStore::new(db.pool().clone()));
    let events = Arc::new(Capture::default());
    let service = PullRequestService::new(store, provider.clone(), events.clone(), ForgeConfig::default());
    let mut repo = SqliteConversationRepository::new(db.pool().clone());
    if observe {
        repo = repo.with_message_observer(Arc::new(ToolMessageLinker(service.clone())));
    }
    let repo = Arc::new(repo);
    let now = now_ms();
    repo.create(&ConversationRow {
        id: "conv-1".into(),
        user_id: USER.into(),
        name: "chat".into(),
        r#type: "acp".into(),
        extra: json!({ "workspace": "/tmp/work" }).to_string(),
        model: None,
        status: Some("running".into()),
        source: Some("aionui".into()),
        channel_chat_id: None,
        pinned: false,
        pinned_at: None,
        created_at: now,
        updated_at: now,
        project_id: None,
        folder_id: None,
        name_source: None,
    })
    .await
    .unwrap();
    Fixture {
        service,
        provider,
        events,
        repo,
        _db: db,
    }
}

fn settled_provider() -> Arc<FakeProvider> {
    FakeProvider::new(|_, refs| refs.iter().map(|r| (r.clone(), Ok(open(r.number)))).collect())
}

async fn write_tool_call(fx: &Fixture, id: &str, tool: &str, status: &str, command: &str, output: &str) {
    let content = json!({ "call_id": id, "name": tool, "status": if status == "finish" { "completed" } else { "running" },
        "input": { "command": command }, "output": output });
    fx.repo
        .upsert_message(
            USER,
            &MessageRow {
                id: id.into(),
                conversation_id: "conv-1".into(),
                msg_id: Some(id.into()),
                r#type: "tool_call".into(),
                content: content.to_string(),
                position: Some("left".into()),
                status: Some(status.into()),
                hidden: false,
                created_at: now_ms(),
                backend_turn_id: None,
            },
        )
        .await
        .unwrap();
}

async fn eventually<T>(mut probe: impl AsyncFnMut() -> Option<T>) -> T {
    for _ in 0..200 {
        if let Some(value) = probe().await {
            return value;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("condition not reached");
}

async fn links(fx: &Fixture) -> Vec<PullRequestLink> {
    fx.service.list(USER, "conv-1").await.unwrap()
}

async fn settle(fx: &Fixture) {
    // Wait until the linked pull request has its first polled snapshot.
    eventually(async || links(fx).await.first().filter(|l| l.snapshot.is_some()).map(|_| ())).await;
}

#[tokio::test]
async fn a_finished_gh_pr_create_links_the_printed_url_and_starts_polling() {
    let fx = fixture(settled_provider(), false).await;
    let url = "https://github.com/octo/demo/pull/12";
    write_tool_call(
        &fx,
        "t1",
        "Bash",
        "finish",
        "gh pr create --fill",
        &format!("Creating...\n{url}\n"),
    )
    .await;
    fx.service.link_from_tool_message("conv-1", "t1").await;
    settle(&fx).await;
    let found = links(&fx).await;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].url, url);
    assert_eq!(found[0].origin, PullRequestOrigin::Created);
    assert_eq!(found[0].snapshot.as_ref().unwrap().state, ChangeRequestState::Open);
    // One event for the new link, one when its first status arrived.
    let events = fx.events.changes();
    assert!(events.len() >= 2, "{events:?}");
    assert_eq!(events[0]["conversationId"], "conv-1");
    assert_eq!(events[0]["pullRequest"]["url"], url);
}

#[tokio::test]
async fn running_failed_and_repeated_calls_do_not_link_twice_or_at_all() {
    let fx = fixture(settled_provider(), false).await;
    let url = "https://github.com/octo/demo/pull/12";
    write_tool_call(&fx, "run", "Bash", "work", "gh pr create --fill", url).await;
    fx.service.link_from_tool_message("conv-1", "run").await;
    assert!(links(&fx).await.is_empty(), "a call still running binds nothing");

    write_tool_call(&fx, "t1", "Bash", "finish", "gh pr create --fill", url).await;
    fx.service.link_from_tool_message("conv-1", "t1").await;
    fx.service.link_from_tool_message("conv-1", "t1").await;
    assert_eq!(links(&fx).await.len(), 1);

    write_tool_call(&fx, "t2", "Bash", "finish", "gh pr create --fill", url).await;
    fx.service.link_from_tool_message("conv-1", "t2").await;
    assert_eq!(links(&fx).await.len(), 1, "the same pull request is never linked twice");
}

#[tokio::test]
async fn the_database_hook_links_without_being_called_by_hand() {
    let fx = fixture(settled_provider(), true).await;
    let output = "To github.com:octo/demo.git\n * [new branch]      feat -> feat\n";
    *fx.provider.head_reply.lock().unwrap() = vec![pull(9)];
    // A Codex-style wrapped command, written through the repository only.
    write_tool_call(
        &fx,
        "t1",
        "commandExecution",
        "finish",
        "/bin/zsh -lc 'git push -u origin feat'",
        output,
    )
    .await;
    let found = eventually(async || Some(links(&fx).await).filter(|l| !l.is_empty())).await;
    assert_eq!(found[0].origin, PullRequestOrigin::Discovered);
    assert_eq!(found[0].reference, pull(9));
    assert_eq!(
        *fx.provider.heads.lock().unwrap(),
        [("octo/demo".to_owned(), "feat".to_owned())]
    );
}

#[tokio::test]
async fn a_view_by_number_is_resolved_through_gh_in_the_chat_folder() {
    let fx = fixture(settled_provider(), false).await;
    *fx.provider.lookup_reply.lock().unwrap() = Some("https://github.com/octo/demo/pull/5".into());
    write_tool_call(
        &fx,
        "t1",
        "Bash",
        "finish",
        "gh pr view 5 --repo octo/demo --json number",
        "{\"number\":5}",
    )
    .await;
    fx.service.link_from_tool_message("conv-1", "t1").await;
    let found = links(&fx).await;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].origin, PullRequestOrigin::Referenced);
    assert_eq!(fx.provider.lookups.lock().unwrap()[0].repo, "octo/demo");
}

#[tokio::test]
async fn unrelated_commands_and_other_users_bind_nothing() {
    let fx = fixture(settled_provider(), false).await;
    write_tool_call(
        &fx,
        "t1",
        "Bash",
        "finish",
        "ls -la",
        "https://github.com/octo/demo/pull/12",
    )
    .await;
    fx.service.link_from_tool_message("conv-1", "t1").await;
    assert!(links(&fx).await.is_empty());
    assert!(matches!(
        fx.service.list("someone-else", "conv-1").await,
        Err(ForgeError::NotFound(_))
    ));
    assert!(matches!(
        fx.service
            .track("someone-else", "conv-1", "https://github.com/octo/demo/pull/1")
            .await,
        Err(ForgeError::NotFound(_))
    ));
}

#[tokio::test]
async fn tracking_by_url_restores_a_dismissed_link_and_rejects_foreign_hosts() {
    let fx = fixture(settled_provider(), false).await;
    let link = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/3/files")
        .await
        .unwrap();
    assert_eq!(link.origin, PullRequestOrigin::Tracked);
    fx.service.dismiss(USER, "conv-1", &link.id).await.unwrap();
    assert!(links(&fx).await[0].dismissed);
    let again = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/3")
        .await
        .unwrap();
    assert_eq!(again.id, link.id);
    assert!(!again.dismissed);
    assert!(matches!(
        fx.service
            .track(USER, "conv-1", "https://gitlab.example/octo/demo/pull/3")
            .await,
        Err(ForgeError::BadRequest(_))
    ));
}

fn ready_snapshot(number: u64, draft: bool) -> ChangeRequestSnapshot {
    let mut snapshot = snapshot(
        number,
        ChangeRequestState::Open,
        ChecksRollup::Success,
        Mergeability::Mergeable,
    );
    snapshot.draft = draft;
    snapshot.merge_ready = !draft;
    snapshot.merge_methods = vec![MergeMethod::Squash, MergeMethod::Merge];
    snapshot
}

async fn linked_with(fx: &Fixture) -> PullRequestLink {
    let link = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/7")
        .await
        .unwrap();
    settle(fx).await;
    links(fx).await.into_iter().find(|l| l.id == link.id).unwrap()
}

#[tokio::test]
async fn nothing_merges_or_marks_ready_without_a_user_call() {
    let provider = FakeProvider::new(|_, refs| {
        refs.iter()
            .map(|r| (r.clone(), Ok(ready_snapshot(r.number, false))))
            .collect()
    });
    let fx = fixture(provider, true).await;
    let link = linked_with(&fx).await;
    assert!(
        link.snapshot.unwrap().merge_ready,
        "everything an automatic merge could want is present"
    );
    // Linking, polling and a further tool call all happen; no action may follow.
    write_tool_call(
        &fx,
        "t1",
        "Bash",
        "finish",
        "gh pr view https://github.com/octo/demo/pull/7",
        "",
    )
    .await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert!(fx.provider.actions.lock().unwrap().is_empty());
}

#[tokio::test]
async fn merge_runs_on_a_click_for_the_head_the_user_saw_and_refuses_a_moved_head() {
    let provider = FakeProvider::new(|_, refs| {
        refs.iter()
            .map(|r| (r.clone(), Ok(ready_snapshot(r.number, false))))
            .collect()
    });
    let fx = fixture(provider, false).await;
    let link = linked_with(&fx).await;
    let head = link.snapshot.as_ref().unwrap().head_sha.clone();

    let moved = MergePullRequestRequest {
        method: MergeMethod::Squash,
        head_sha: "a".repeat(40),
    };
    let refused = fx.service.merge(USER, "conv-1", &link.id, moved).await;
    assert!(
        matches!(
            refused,
            Err(ForgeError::Refused {
                code: "forge_stale",
                ..
            })
        ),
        "{refused:?}"
    );
    assert!(
        fx.provider.actions.lock().unwrap().is_empty(),
        "a moved head must not reach GitHub"
    );

    let rebase = MergePullRequestRequest {
        method: MergeMethod::Rebase,
        head_sha: head.clone(),
    };
    assert!(matches!(
        fx.service.merge(USER, "conv-1", &link.id, rebase).await,
        Err(ForgeError::BadRequest(_))
    ));

    let click = MergePullRequestRequest {
        method: MergeMethod::Squash,
        head_sha: head.clone(),
    };
    fx.service.merge(USER, "conv-1", &link.id, click).await.unwrap();
    assert_eq!(*fx.provider.actions.lock().unwrap(), [format!("merge 7 squash {head}")]);
}

#[tokio::test]
async fn a_refused_merge_is_reported_and_the_status_is_read_again() {
    let provider = FakeProvider::new(|_, refs| {
        refs.iter()
            .map(|r| (r.clone(), Ok(ready_snapshot(r.number, false))))
            .collect()
    });
    let fx = fixture(provider.clone(), false).await;
    let link = linked_with(&fx).await;
    *fx.provider.action_reply.lock().unwrap() = Some(ActionFailure {
        code: ActionFailureCode::Failed,
        message: "Pull Request is not mergeable".into(),
    });
    let before = fx.provider.calls().len();
    let head = link.snapshot.unwrap().head_sha;
    let result = fx
        .service
        .merge(
            USER,
            "conv-1",
            &link.id,
            MergePullRequestRequest {
                method: MergeMethod::Merge,
                head_sha: head,
            },
        )
        .await;
    assert!(
        matches!(result, Err(ForgeError::Refused { code: "forge_action_failed", ref message }) if message == "Pull Request is not mergeable")
    );
    eventually(async || (fx.provider.calls().len() > before).then_some(())).await;
}

#[tokio::test]
async fn ready_applies_only_to_an_open_draft() {
    let provider = FakeProvider::new(|_, refs| {
        refs.iter()
            .map(|r| (r.clone(), Ok(ready_snapshot(r.number, r.number == 8))))
            .collect()
    });
    let fx = fixture(provider, false).await;
    let draft = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/8")
        .await
        .unwrap();
    let live = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/9")
        .await
        .unwrap();
    eventually(async || {
        Some(links(&fx).await)
            .filter(|l| l.iter().all(|l| l.snapshot.is_some()))
            .map(|_| ())
    })
    .await;
    assert!(matches!(
        fx.service.mark_ready(USER, "conv-1", &live.id).await,
        Err(ForgeError::BadRequest(_))
    ));
    assert!(fx.provider.actions.lock().unwrap().is_empty());
    fx.service.mark_ready(USER, "conv-1", &draft.id).await.unwrap();
    assert_eq!(*fx.provider.actions.lock().unwrap(), ["ready 8"]);
}

#[tokio::test]
async fn an_unchanged_poll_does_not_repeat_the_event_and_a_merge_stops_polling() {
    let provider = FakeProvider::new(|call, refs| {
        let mut result = open(refs[0].number);
        if call >= 2 {
            result.state = ChangeRequestState::Merged;
        }
        vec![(refs[0].clone(), Ok(result))]
    });
    let fx = fixture(provider, false).await;
    let link = fx
        .service
        .track(USER, "conv-1", "https://github.com/octo/demo/pull/4")
        .await
        .unwrap();
    settle(&fx).await;
    let after_first = fx.events.changes().len();
    // Same status again: stored, but no new event.
    fx.service.refresh(USER, "conv-1", &link.id).await.unwrap();
    eventually(async || (fx.provider.calls().len() >= 2).then_some(())).await;
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(fx.events.changes().len(), after_first);
    // The merge arrives as a change, once.
    fx.service.refresh(USER, "conv-1", &link.id).await.unwrap();
    eventually(async || (fx.events.changes().len() > after_first).then_some(())).await;
    let merged = links(&fx).await.remove(0);
    assert_eq!(merged.snapshot.unwrap().state, ChangeRequestState::Merged);
}
