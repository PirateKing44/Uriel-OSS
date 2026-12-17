// Runtime routes answer in the tool envelope, not `ApiError`.
#![allow(clippy::disallowed_types)]

//! Runtime (agent-facing) goal tool routes. They authenticate with the
//! conversation-scoped runtime token, the same channel the session-message
//! helper uses, and are the host half of the model-facing goal tool: a stdio
//! MCP bridge or helper-CLI command forwards `get_goal` / `create_goal` /
//! `update_goal` calls here.

use aionui_ai_agent::{RuntimeTokenScope, TEAM_RUNTIME_TOKEN_SESSION_GENERATION};
use aionui_api_types::GoalView;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use serde::{Deserialize, Serialize};

use crate::authority::ToolRejection;
use crate::state::GoalRouterState;
use crate::tool::{ToolOutcome, UpdateGoalInput};

const HEADER_USER_ID: &str = "x-aionui-user-id";
const HEADER_CONVERSATION_ID: &str = "x-aionui-conversation-id";
const HEADER_RUNTIME_TOKEN: &str = "x-aionui-runtime-token";

pub fn goal_runtime_routes(state: GoalRouterState) -> Router {
    Router::new()
        .route("/api/runtime/goal/get", post(get_goal))
        .route("/api/runtime/goal/create", post(create_goal))
        .route("/api/runtime/goal/update", post(update_goal))
        .with_state(state)
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ToolResponse {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    goal: Option<GoalView>,
    #[serde(skip_serializing_if = "Option::is_none")]
    wrapup: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    code: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CreateInput {
    objective: String,
    #[serde(default)]
    max_goal_rounds: Option<u32>,
}

fn header(headers: &HeaderMap, name: &str) -> Option<String> {
    headers
        .get(name)
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(str::to_owned)
}

/// Validate the runtime token; returns `(user_id, conversation_id)`.
fn caller(state: &GoalRouterState, headers: &HeaderMap) -> Result<(String, String), ()> {
    let user = header(headers, HEADER_USER_ID).ok_or(())?;
    let conversation = header(headers, HEADER_CONVERSATION_ID).ok_or(())?;
    let token = header(headers, HEADER_RUNTIME_TOKEN).ok_or(())?;
    state
        .runtime_token_service
        .validate(
            Some(&token),
            &user,
            &conversation,
            RuntimeTokenScope::ConversationHelper,
            TEAM_RUNTIME_TOKEN_SESSION_GENERATION,
        )
        .map_err(|_| ())?;
    Ok((user, conversation))
}

fn respond(result: Result<ToolOutcome, ToolRejection>) -> (StatusCode, Json<ToolResponse>) {
    match result {
        Ok(out) => (
            StatusCode::OK,
            Json(ToolResponse {
                ok: true,
                goal: out.goal,
                wrapup: out.wrapup,
                code: None,
                message: None,
            }),
        ),
        Err(rejection) => (
            StatusCode::OK,
            Json(ToolResponse {
                ok: false,
                goal: None,
                wrapup: None,
                code: Some(rejection.code),
                message: Some(rejection.message),
            }),
        ),
    }
}

fn unauthorized() -> (StatusCode, Json<ToolResponse>) {
    (
        StatusCode::UNAUTHORIZED,
        Json(ToolResponse {
            ok: false,
            goal: None,
            wrapup: None,
            code: Some("RUNTIME_AUTH_FAILED"),
            message: Some("runtime auth failed".to_owned()),
        }),
    )
}

async fn get_goal(State(state): State<GoalRouterState>, headers: HeaderMap) -> (StatusCode, Json<ToolResponse>) {
    let Ok((user, conversation)) = caller(&state, &headers) else {
        return unauthorized();
    };
    respond(state.tools.get(&user, &conversation).await)
}

async fn create_goal(
    State(state): State<GoalRouterState>,
    headers: HeaderMap,
    Json(input): Json<CreateInput>,
) -> (StatusCode, Json<ToolResponse>) {
    let Ok((user, conversation)) = caller(&state, &headers) else {
        return unauthorized();
    };
    respond(
        state
            .tools
            .create(&user, &conversation, &input.objective, input.max_goal_rounds)
            .await,
    )
}

async fn update_goal(
    State(state): State<GoalRouterState>,
    headers: HeaderMap,
    Json(input): Json<UpdateGoalInput>,
) -> (StatusCode, Json<ToolResponse>) {
    let Ok((user, conversation)) = caller(&state, &headers) else {
        return unauthorized();
    };
    respond(state.tools.update(&user, &conversation, input).await)
}
