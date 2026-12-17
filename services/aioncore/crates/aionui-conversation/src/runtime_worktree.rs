use std::sync::Arc;

use super::ConversationRuntimeStateService;
use aionui_project::worktree::{WorktreeActivity, WorktreeError, WorktreeReservation};

struct Reservation {
    runtime: Arc<ConversationRuntimeStateService>,
    conversations: Vec<String>,
}

impl WorktreeReservation for Reservation {}

impl ConversationRuntimeStateService {
    /// Team deliveries wait instead of being discarded during a short reviewed
    /// integration. Quarantined work waits for explicit recovery as well.
    pub async fn wait_until_turn_available(&self, conversation: &str) {
        loop {
            let notified = self.release_notify.notified();
            let waiting = self
                .state
                .lock()
                .map(|state| {
                    !state.shutting_down
                        && !state.deleting_conversations.contains(conversation)
                        && (state.active_turns.contains_key(conversation)
                            || state.workspace_maintenance.contains(conversation)
                            || state
                                .workspace_quarantines
                                .values()
                                .any(|ids| ids.contains(conversation)))
                })
                .unwrap_or(false);
            if !waiting {
                return;
            }
            notified.await;
        }
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        if let Ok(mut state) = self.runtime.state.lock() {
            for id in &self.conversations {
                state.workspace_maintenance.remove(id);
            }
            self.runtime.release_notify.notify_waiters();
        }
    }
}

impl WorktreeActivity for ConversationRuntimeStateService {
    fn reserve(
        self: Arc<Self>,
        operation: &str,
        conversations: &[String],
    ) -> Result<Box<dyn WorktreeReservation>, WorktreeError> {
        let mut state = self.state.lock().map_err(|_| WorktreeError::IntegrationBusy)?;
        if state.shutting_down
            || conversations.iter().any(|id| {
                state.active_turns.contains_key(id)
                    || state.deleting_conversations.contains(id)
                    || state.cancelling_conversations.contains(id)
                    || state.restarting_conversations.contains(id)
                    || state.workspace_maintenance.contains(id)
                    || state
                        .workspace_quarantines
                        .iter()
                        .any(|(op, ids)| op != operation && ids.contains(id))
            })
        {
            return Err(WorktreeError::IntegrationBusy);
        }
        state.workspace_maintenance.extend(conversations.iter().cloned());
        drop(state);
        Ok(Box::new(Reservation {
            runtime: self,
            conversations: conversations.to_vec(),
        }))
    }

    fn quarantine(&self, operation: &str, conversations: &[String]) -> Result<(), WorktreeError> {
        let mut state = self.state.lock().map_err(|_| WorktreeError::IntegrationBusy)?;
        state
            .workspace_quarantines
            .insert(operation.to_owned(), conversations.iter().cloned().collect());
        Ok(())
    }

    fn release_quarantine(&self, operation: &str) -> Result<(), WorktreeError> {
        let mut state = self.state.lock().map_err(|_| WorktreeError::IntegrationBusy)?;
        state.workspace_quarantines.remove(operation);
        self.release_notify.notify_waiters();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ConversationError;

    #[test]
    fn reservation_is_atomic_and_prevents_new_turns_and_restart() {
        let state = Arc::new(ConversationRuntimeStateService::default());
        let turn = state.try_claim_turn("member", "turn").unwrap();
        let ids = vec!["leader".into(), "member".into()];
        assert!(matches!(
            state.clone().reserve("op", &ids),
            Err(WorktreeError::IntegrationBusy)
        ));
        // A rejected multi-conversation reservation leaves no partial gate.
        drop(state.try_claim_turn("leader", "allowed").unwrap());
        drop(turn);
        let guard = state.clone().reserve("op", &ids).unwrap();
        assert!(matches!(
            state.try_claim_turn("leader", "blocked"),
            Err(ConversationError::Busy { .. })
        ));
        assert!(matches!(
            state.begin_restart("leader"),
            Err(ConversationError::Busy { .. })
        ));
        state.clear_conversation("leader");
        assert!(matches!(
            state.try_claim_turn("leader", "still-blocked"),
            Err(ConversationError::Busy { .. })
        ));
        drop(guard);
        assert!(state.try_claim_turn("leader", "allowed").is_ok());
    }

    #[test]
    fn uncertain_receipt_keeps_turns_blocked_until_recovered() {
        let state = Arc::new(ConversationRuntimeStateService::default());
        let ids = vec!["leader".into()];
        state.quarantine("receipt", &ids).unwrap();
        assert!(matches!(
            state.try_claim_turn("leader", "blocked"),
            Err(ConversationError::Busy { .. })
        ));
        assert!(matches!(
            state.clone().reserve("different", &ids),
            Err(WorktreeError::IntegrationBusy)
        ));
        let recovery = state.clone().reserve("receipt", &ids).unwrap();
        state.release_quarantine("receipt").unwrap();
        assert!(matches!(
            state.try_claim_turn("leader", "still-blocked"),
            Err(ConversationError::Busy { .. })
        ));
        drop(recovery);
        assert!(state.try_claim_turn("leader", "allowed").is_ok());
    }

    #[tokio::test]
    async fn team_waiter_stays_pending_through_reservation_and_recovery() {
        use std::time::Duration;
        let state = Arc::new(ConversationRuntimeStateService::default());
        let ids = vec!["member".into()];
        let guard = state.clone().reserve("receipt", &ids).unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(20), state.wait_until_turn_available("member"))
                .await
                .is_err()
        );
        state.quarantine("receipt", &ids).unwrap();
        drop(guard);
        assert!(
            tokio::time::timeout(Duration::from_millis(20), state.wait_until_turn_available("member"))
                .await
                .is_err()
        );
        state.release_quarantine("receipt").unwrap();
        tokio::time::timeout(Duration::from_secs(1), state.wait_until_turn_available("member"))
            .await
            .unwrap();
        assert!(state.try_claim_turn("member", "after-recovery").is_ok());
    }
}
