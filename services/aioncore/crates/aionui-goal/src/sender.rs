//! [`RoundSender`] over the conversation service: a goal round is a hidden
//! user message sent through the same path as a human pressing send.

use std::sync::Arc;

use aionui_ai_agent::IWorkerTaskManager;
use aionui_api_types::SendMessageRequest;
use aionui_conversation::{ConversationError, ConversationService};
use async_trait::async_trait;

use crate::driver::{RoundSendError, RoundSender};

pub struct ConversationRoundSender {
    conversation_service: ConversationService,
    task_manager: Arc<dyn IWorkerTaskManager>,
}

impl ConversationRoundSender {
    pub fn new(conversation_service: ConversationService, task_manager: Arc<dyn IWorkerTaskManager>) -> Self {
        Self {
            conversation_service,
            task_manager,
        }
    }
}

#[async_trait]
impl RoundSender for ConversationRoundSender {
    fn turn_active(&self, conversation_id: &str) -> bool {
        self.conversation_service
            .runtime_state()
            .active_turn_id_for(conversation_id)
            .is_some()
    }

    async fn send_round(&self, user_id: &str, conversation_id: &str, prompt: String) -> Result<(), RoundSendError> {
        let request = SendMessageRequest {
            content: prompt,
            files: Vec::new(),
            sessions: Vec::new(),
            inject_skills: Vec::new(),
            // The prompt is template text; the goal bar shows the round.
            hidden: true,
        };
        match self
            .conversation_service
            .send_message(user_id, conversation_id, request, &self.task_manager)
            .await
        {
            Ok(_) => Ok(()),
            Err(error @ (ConversationError::Busy { .. } | ConversationError::RuntimeRestarting { .. })) => {
                Err(RoundSendError::Busy(error.to_string()))
            }
            Err(error) => Err(RoundSendError::Failed(error.to_string())),
        }
    }
}
