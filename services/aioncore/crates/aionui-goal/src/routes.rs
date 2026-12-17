// `ApiError` is the HTTP-boundary error type, and this IS the boundary.
#![allow(clippy::disallowed_types)]

//! Routes: request/response transformation only. Business logic lives in
//! `service.rs` and `command.rs`.

use aionui_api_types::{
    ApiResponse, CreateGoalRequest, EditGoalRequest, GoalCommandRequest, GoalCommandResponse, GoalRefRequest,
    GoalResponse,
};
use aionui_auth::CurrentUser;
use aionui_common::ApiError;
use axum::extract::{Path, State};
use axum::routing::{get, post};
use axum::{Extension, Json, Router};

use crate::command::execute_goal_command;
use crate::domain::GoalError;
use crate::state::GoalRouterState;

pub fn goal_routes(state: GoalRouterState) -> Router {
    Router::new()
        .route("/api/conversations/{id}/goal", get(get_goal).post(create_goal))
        .route("/api/conversations/{id}/goal/edit", post(edit_goal))
        .route("/api/conversations/{id}/goal/pause", post(pause_goal))
        .route("/api/conversations/{id}/goal/resume", post(resume_goal))
        .route("/api/conversations/{id}/goal/clear", post(clear_goal))
        .route("/api/conversations/{id}/goal/command", post(goal_command))
        .with_state(state)
}

/// Map a domain error to its HTTP status, keeping the stable `GOAL_*` code in the message.
pub fn to_api_error(error: GoalError) -> ApiError {
    let message = format!("{}: {error}", error.code());
    match error {
        GoalError::NotFound | GoalError::ConversationNotFound => ApiError::NotFound(message),
        GoalError::AlreadyExists { .. } | GoalError::StaleRevision { .. } | GoalError::InvalidTransition(_) => {
            ApiError::Conflict(message)
        }
        GoalError::InvalidObjective
        | GoalError::InvalidMaxRounds(_)
        | GoalError::InvalidBlockReason
        | GoalError::InvalidEdit => ApiError::BadRequest(message),
        GoalError::Storage(_) => ApiError::Internal(message),
    }
}

type ApiResult<T> = Result<Json<ApiResponse<T>>, ApiError>;

async fn get_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
) -> ApiResult<GoalResponse> {
    let goal = state.service.get(&user.id, &id).await.map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal })))
}

async fn create_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<CreateGoalRequest>,
) -> ApiResult<GoalResponse> {
    let goal = state
        .service
        .create(&user.id, &id, &request.objective, request.max_goal_rounds)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal: Some(goal) })))
}

async fn edit_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<EditGoalRequest>,
) -> ApiResult<GoalResponse> {
    let goal = state
        .service
        .edit(
            &user.id,
            &id,
            &request.goal_ref,
            request.objective.as_deref(),
            request.max_goal_rounds,
        )
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal: Some(goal) })))
}

async fn pause_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<GoalRefRequest>,
) -> ApiResult<GoalResponse> {
    let goal = state
        .service
        .pause(&user.id, &id, &request.goal_ref)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal: Some(goal) })))
}

async fn resume_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<GoalRefRequest>,
) -> ApiResult<GoalResponse> {
    let goal = state
        .service
        .resume(&user.id, &id, &request.goal_ref)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal: Some(goal) })))
}

async fn clear_goal(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<GoalRefRequest>,
) -> ApiResult<GoalResponse> {
    state
        .service
        .clear(&user.id, &id, &request.goal_ref)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(GoalResponse { goal: None })))
}

async fn goal_command(
    State(state): State<GoalRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(id): Path<String>,
    Json(request): Json<GoalCommandRequest>,
) -> ApiResult<GoalCommandResponse> {
    let response = execute_goal_command(&state.service, &user.id, &id, &request.input)
        .await
        .map_err(to_api_error)?;
    Ok(Json(ApiResponse::ok(response)))
}
