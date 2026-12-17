//! Pull requests linked to conversations: linking from tool calls, polling,
//! and the two user-confirmed actions.
//!
//! Rule: nothing here merges or marks ready by itself. [`PullRequestService::mark_ready`]
//! and [`PullRequestService::merge`] are reachable only from their HTTP routes,
//! each of which is one explicit user click.

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use aionui_api_types::{
    ChangeRequestRef, ChangeRequestSnapshot, ChangeRequestState, ForgeFailure, ForgeRepository,
    MergePullRequestRequest, PULL_REQUEST_CHANGED_EVENT, PullRequestChangedEvent, PullRequestLink, PullRequestOrigin,
    WebSocketMessage,
};
use aionui_common::{generate_prefixed_id, now_ms};
use aionui_db::{IPullRequestStore, MessageObserver, PullRequestLinkRow};
use aionui_realtime::EventBroadcaster;
use async_trait::async_trait;
use tracing::{debug, info, warn};

use crate::commands::{command_evidence, own_change_request_urls, unwrap_shell_wrapper};
use crate::error::ForgeError;
use crate::github::provider::{ActionFailure, ActionFailureCode, ForgeProvider};
use crate::linking::bindings;
use crate::poller::{PollSink, PollUpdate, Poller};
use crate::references::gh_references;
use crate::schedule::PollIntervals;
use crate::tool_calls::shell_result;

/// Polling and host configuration.
#[derive(Debug, Clone)]
pub struct ForgeConfig {
    pub intervals: PollIntervals,
    pub fetch_timeout: Duration,
}

impl Default for ForgeConfig {
    fn default() -> Self {
        Self {
            intervals: PollIntervals::default(),
            fetch_timeout: Duration::from_secs(30),
        }
    }
}

/// Bound on remembered finished calls; cleared when reached (a repeat is harmless, it only re-reads).
const SEEN_LIMIT: usize = 4096;

pub struct PullRequestService {
    store: Arc<dyn IPullRequestStore>,
    provider: Arc<dyn ForgeProvider>,
    broadcaster: Arc<dyn EventBroadcaster>,
    poller: OnceLock<Poller>,
    seen: Mutex<HashSet<String>>,
}

impl PullRequestService {
    /// Build the service and start its poller. Must run inside a tokio runtime.
    pub fn new(
        store: Arc<dyn IPullRequestStore>,
        provider: Arc<dyn ForgeProvider>,
        broadcaster: Arc<dyn EventBroadcaster>,
        config: ForgeConfig,
    ) -> Arc<Self> {
        let service = Arc::new(Self {
            store,
            provider: provider.clone(),
            broadcaster,
            poller: OnceLock::new(),
            seen: Mutex::new(HashSet::new()),
        });
        let sink: Arc<dyn PollSink> = service.clone();
        let _ = service
            .poller
            .set(Poller::spawn(provider, sink, config.intervals, config.fetch_timeout));
        service
    }

    fn poller(&self) -> &Poller {
        self.poller.get().expect("poller is set in new")
    }

    /// Resume polling every linked pull request that is not merged or dismissed.
    pub async fn resume(&self) {
        match self.store.active_links().await {
            Ok(rows) => {
                info!(count = rows.len(), "forge: resuming pull request polling");
                for row in rows {
                    if let Some(reference) = reference_of(&row) {
                        self.poller()
                            .watch(&row.id, reference, u32::try_from(row.failures).unwrap_or(0));
                    }
                }
            }
            Err(error) => warn!(error = %aionui_common::ErrorChain(&error), "forge: cannot list linked pull requests"),
        }
    }

    // ---- reads --------------------------------------------------------------------------------

    pub async fn list(&self, user_id: &str, conversation_id: &str) -> Result<Vec<PullRequestLink>, ForgeError> {
        self.owned_conversation(user_id, conversation_id).await?;
        Ok(self
            .store
            .list_links(user_id, conversation_id)
            .await?
            .iter()
            .filter_map(link_of)
            .collect())
    }

    // ---- linking ------------------------------------------------------------------------------

    /// Add a pull request by URL, restoring it if the user had dismissed it.
    pub async fn track(&self, user_id: &str, conversation_id: &str, url: &str) -> Result<PullRequestLink, ForgeError> {
        self.owned_conversation(user_id, conversation_id).await?;
        let reference = self
            .provider
            .change_request_from_url(url)
            .ok_or_else(|| ForgeError::BadRequest("not a pull request URL on a configured GitHub host".into()))?;
        let row = self
            .add_link(user_id, conversation_id, &reference, PullRequestOrigin::Tracked)
            .await?;
        if row.dismissed {
            self.store.set_dismissed(user_id, &row.id, false, now_ms()).await?;
            self.poller().watch(&row.id, reference, 0);
        }
        let row = self
            .store
            .get_link(user_id, &row.id)
            .await?
            .ok_or(ForgeError::Internal)?;
        link_of(&row).ok_or(ForgeError::Internal)
    }

    pub async fn dismiss(&self, user_id: &str, conversation_id: &str, id: &str) -> Result<(), ForgeError> {
        let row = self.owned_link(user_id, conversation_id, id).await?;
        self.store.set_dismissed(user_id, id, true, now_ms()).await?;
        self.poller().unwatch(id);
        self.broadcast_row(&row.id).await;
        Ok(())
    }

    /// Fetch the pull request now.
    pub async fn refresh(&self, user_id: &str, conversation_id: &str, id: &str) -> Result<(), ForgeError> {
        let row = self.owned_link(user_id, conversation_id, id).await?;
        match reference_of(&row) {
            Some(reference) if !row.dismissed => {
                // `watch` is idempotent and also resumes a link that stopped at a terminal state.
                self.poller().watch(id, reference, 0);
            }
            _ => {}
        }
        Ok(())
    }

    /// Look at one persisted tool-call message and link what it shows.
    pub async fn link_from_tool_message(&self, conversation_id: &str, message_id: &str) {
        if let Err(error) = self.try_link(conversation_id, message_id).await {
            warn!(conversation_id, error = %error, "forge: linking pull requests from a tool call failed");
        }
    }

    async fn try_link(&self, conversation_id: &str, message_id: &str) -> Result<(), ForgeError> {
        let Some(row) = self.store.tool_message(conversation_id, message_id).await? else {
            return Ok(());
        };
        let Some(result) = shell_result(&row) else {
            return Ok(());
        };
        let Some(evidence) = command_evidence(&result.command) else {
            return Ok(());
        };
        {
            let mut seen = self.seen.lock().unwrap_or_else(|e| e.into_inner());
            if seen.len() >= SEEN_LIMIT {
                seen.clear();
            }
            if !seen.insert(format!("{conversation_id}/{message_id}")) {
                return Ok(());
            }
        }
        let Some(context) = self.store.conversation_context(conversation_id).await? else {
            return Ok(());
        };
        let found = bindings(&evidence, &result.output);
        for (url, origin) in &found.urls {
            if let Some(reference) = self.provider.change_request_from_url(url) {
                self.add_link(&context.user_id, conversation_id, &reference, *origin)
                    .await?;
            }
        }
        // `gh pr view 12 --repo octo/demo` names no host: ask `gh`, from the chat's own folder.
        if evidence.urls.is_some() && own_change_request_urls(&result.output).is_empty() {
            for lookup in gh_references(&unwrap_shell_wrapper(&result.command))
                .into_iter()
                .filter_map(|r| r.lookup)
            {
                let cwd = context.workspace.clone().map(PathBuf::from);
                match self.provider.lookup_url(&lookup, cwd).await {
                    Ok(url) => {
                        if let Some(reference) = self.provider.change_request_from_url(&url) {
                            self.add_link(
                                &context.user_id,
                                conversation_id,
                                &reference,
                                PullRequestOrigin::Referenced,
                            )
                            .await?;
                        }
                    }
                    Err(message) => debug!(conversation_id, message, "forge: pull request reference lookup failed"),
                }
            }
        }
        // A push names a branch, not a pull request: ask GitHub which open ones it heads.
        for pushed in &found.pushes {
            let Some(repository) = self.provider.repository_from_remote(&pushed.remote) else {
                continue;
            };
            match self.provider.find_by_head(&repository, &pushed.branch).await {
                Ok(refs) => {
                    for reference in refs {
                        self.add_link(
                            &context.user_id,
                            conversation_id,
                            &reference,
                            PullRequestOrigin::Discovered,
                        )
                        .await?;
                    }
                }
                Err(message) => debug!(conversation_id, message, "forge: head branch lookup failed"),
            }
        }
        Ok(())
    }

    async fn add_link(
        &self,
        user_id: &str,
        conversation_id: &str,
        reference: &ChangeRequestRef,
        origin: PullRequestOrigin,
    ) -> Result<PullRequestLinkRow, ForgeError> {
        let now = now_ms();
        let repository = &reference.repository;
        let row = PullRequestLinkRow {
            id: generate_prefixed_id("pr"),
            user_id: user_id.to_owned(),
            conversation_id: conversation_id.to_owned(),
            url: self.provider.change_request_url(reference),
            host: repository.host.clone(),
            owner: repository.owner.clone(),
            name: repository.name.clone(),
            number: i64::try_from(reference.number).map_err(|_| ForgeError::Internal)?,
            origin: origin.as_str().to_owned(),
            dismissed: false,
            snapshot_json: None,
            failure_json: None,
            fetched_at: None,
            failures: 0,
            terminal: false,
            created_at: now,
            updated_at: now,
        };
        let (stored, created) = self.store.upsert_link(&row).await?;
        if created {
            info!(conversation_id, link_id = %stored.id, origin = origin.as_str(), "forge: linked pull request");
            self.poller().watch(&stored.id, reference.clone(), 0);
            self.broadcast_row(&stored.id).await;
        }
        Ok(stored)
    }

    // ---- user-confirmed actions ---------------------------------------------------------------

    /// Mark a draft ready for review. Runs only because the user clicked the button.
    pub async fn mark_ready(
        &self,
        user_id: &str,
        conversation_id: &str,
        id: &str,
    ) -> Result<PullRequestLink, ForgeError> {
        let row = self.owned_link(user_id, conversation_id, id).await?;
        let reference = reference_of(&row).ok_or(ForgeError::Internal)?;
        let snapshot =
            snapshot_of(&row).ok_or_else(|| ForgeError::BadRequest("pull request status is not loaded yet".into()))?;
        if snapshot.state != ChangeRequestState::Open || !snapshot.draft {
            return Err(ForgeError::BadRequest("the pull request is not an open draft".into()));
        }
        let failure = self.provider.mark_ready(&reference).await;
        // Whatever happened, read the pull request again.
        self.poller().watch(id, reference, 0);
        if let Some(failure) = failure {
            return Err(action_error(failure));
        }
        info!(
            conversation_id,
            link_id = id,
            "forge: pull request marked ready by user"
        );
        link_of(&row).ok_or(ForgeError::Internal)
    }

    /// Merge the head commit the user saw. Runs only because the user clicked the button.
    pub async fn merge(
        &self,
        user_id: &str,
        conversation_id: &str,
        id: &str,
        request: MergePullRequestRequest,
    ) -> Result<PullRequestLink, ForgeError> {
        let row = self.owned_link(user_id, conversation_id, id).await?;
        let reference = reference_of(&row).ok_or(ForgeError::Internal)?;
        let snapshot =
            snapshot_of(&row).ok_or_else(|| ForgeError::BadRequest("pull request status is not loaded yet".into()))?;
        if snapshot.state != ChangeRequestState::Open || snapshot.draft {
            return Err(ForgeError::BadRequest(
                "the pull request is not open and ready for review".into(),
            ));
        }
        if snapshot.head_sha != request.head_sha {
            return Err(ForgeError::Refused {
                code: "forge_stale",
                message: "the pull request changed after you reviewed it; check the new commit".into(),
            });
        }
        if !snapshot.merge_ready {
            return Err(ForgeError::BadRequest(
                "GitHub would not merge this pull request right now".into(),
            ));
        }
        if !snapshot.merge_methods.contains(&request.method) {
            return Err(ForgeError::BadRequest(
                "the repository does not allow that merge method".into(),
            ));
        }
        let failure = self.provider.merge(&reference, request.method, &request.head_sha).await;
        self.poller().watch(id, reference, 0);
        if let Some(failure) = failure {
            return Err(action_error(failure));
        }
        info!(
            conversation_id,
            link_id = id,
            method = request.method.as_str(),
            "forge: pull request merged by user"
        );
        link_of(&row).ok_or(ForgeError::Internal)
    }

    // ---- helpers ------------------------------------------------------------------------------

    async fn owned_conversation(&self, user_id: &str, conversation_id: &str) -> Result<(), ForgeError> {
        match self.store.conversation_context(conversation_id).await? {
            Some(context) if context.user_id == user_id => Ok(()),
            _ => Err(ForgeError::NotFound("conversation not found".into())),
        }
    }

    async fn owned_link(
        &self,
        user_id: &str,
        conversation_id: &str,
        id: &str,
    ) -> Result<PullRequestLinkRow, ForgeError> {
        match self.store.get_link(user_id, id).await? {
            Some(row) if row.conversation_id == conversation_id => Ok(row),
            _ => Err(ForgeError::NotFound("pull request not found".into())),
        }
    }

    async fn broadcast_row(&self, id: &str) {
        if let Ok(Some(row)) = self.store.get_link_by_id(id).await
            && let Some(link) = link_of(&row)
        {
            let event = PullRequestChangedEvent {
                conversation_id: row.conversation_id.clone(),
                pull_request: link,
            };
            if let Ok(data) = serde_json::to_value(&event) {
                self.broadcaster
                    .broadcast(WebSocketMessage::new(PULL_REQUEST_CHANGED_EVENT, data));
            }
        }
    }
}

#[async_trait]
impl PollSink for PullRequestService {
    async fn publish(&self, update: PollUpdate) {
        let previous = match self.store.get_link_by_id(&update.id).await {
            Ok(Some(row)) => row,
            Ok(None) => {
                // The conversation (and its links) is gone.
                self.poller().unwatch(&update.id);
                return;
            }
            Err(error) => {
                warn!(error = %aionui_common::ErrorChain(&error), "forge: cannot read link for poll result");
                return;
            }
        };
        if previous.dismissed {
            self.poller().unwatch(&update.id);
            return;
        }
        let (snapshot_json, failure_json) = match &update.result {
            Ok(snapshot) => (serde_json::to_string(snapshot).ok(), None),
            Err(failure) => (None, serde_json::to_string(failure).ok()),
        };
        if let Err(error) = self
            .store
            .record_poll(
                &update.id,
                snapshot_json.as_deref(),
                failure_json.as_deref(),
                now_ms(),
                i64::from(update.failures),
                update.terminal,
            )
            .await
        {
            warn!(error = %aionui_common::ErrorChain(&error), "forge: cannot record poll result");
            return;
        }
        let changed = snapshot_json
            .as_ref()
            .is_some_and(|new| previous.snapshot_json.as_ref() != Some(new))
            || failure_json != previous.failure_json;
        if changed {
            self.broadcast_row(&update.id).await;
        }
    }
}

/// Wraps the service so the database layer can notify it without a reference cycle.
pub struct ToolMessageLinker(pub Arc<PullRequestService>);

impl MessageObserver for ToolMessageLinker {
    fn tool_message_written(&self, conversation_id: &str, message_id: &str) {
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let service = self.0.clone();
        let (conversation_id, message_id) = (conversation_id.to_owned(), message_id.to_owned());
        handle.spawn(async move { service.link_from_tool_message(&conversation_id, &message_id).await });
    }
}

fn reference_of(row: &PullRequestLinkRow) -> Option<ChangeRequestRef> {
    Some(ChangeRequestRef {
        repository: ForgeRepository {
            forge: "github".into(),
            host: row.host.clone(),
            owner: row.owner.clone(),
            name: row.name.clone(),
        },
        number: u64::try_from(row.number).ok()?,
    })
}

fn snapshot_of(row: &PullRequestLinkRow) -> Option<ChangeRequestSnapshot> {
    serde_json::from_str(row.snapshot_json.as_deref()?).ok()
}

/// The wire shape of one stored link.
pub fn link_of(row: &PullRequestLinkRow) -> Option<PullRequestLink> {
    Some(PullRequestLink {
        id: row.id.clone(),
        conversation_id: row.conversation_id.clone(),
        url: row.url.clone(),
        origin: PullRequestOrigin::parse(&row.origin)?,
        dismissed: row.dismissed,
        reference: reference_of(row)?,
        snapshot: snapshot_of(row),
        failure: row
            .failure_json
            .as_deref()
            .and_then(|json| serde_json::from_str::<ForgeFailure>(json).ok()),
        fetched_at: row.fetched_at,
        created_at: row.created_at,
    })
}

fn action_error(failure: ActionFailure) -> ForgeError {
    let code = match failure.code {
        ActionFailureCode::Unauthenticated => "forge_unauthenticated",
        ActionFailureCode::Stale => "forge_stale",
        ActionFailureCode::Failed => "forge_action_failed",
    };
    ForgeError::Refused {
        code,
        message: failure.message,
    }
}

#[cfg(test)]
#[path = "service_test.rs"]
mod tests;
