#![allow(clippy::disallowed_types)]
use aionui_api_types::{
    ApiResponse, ApproveIntegrationRequest, IntegrationPreviewResponse, IntegrationReceiptResponse,
    ReviewWorktreeRequest, WorktreeChangesResponse, WorktreeRecoveryIntegrationResponse, WorktreeRecoveryIssueResponse,
    WorktreeRecoveryResponse, WorktreeStatusResponse,
};
use aionui_auth::CurrentUser;
use aionui_common::ApiError;
use aionui_db::{WorktreeIntegration, WorktreeRecord};
use axum::{
    Extension, Json, Router,
    extract::Query,
    extract::rejection::JsonRejection,
    extract::{Path, State},
    http::StatusCode,
    routing::{get, post},
};
use serde::{Deserialize, Serialize};

use crate::{ProjectRouterState, WorktreeError, worktree::repository_id};

pub(crate) fn routes() -> Router<ProjectRouterState> {
    Router::new()
        .route("/api/worktrees/recovery", get(recovery))
        .route("/api/worktrees/repository-status", post(repository_status))
        .route("/api/worktrees/initialize-repository", post(initialize_repository))
        .route("/api/projects/{project_id}/worktrees", get(list))
        .route(
            "/api/projects/{project_id}/worktrees/{conversation_id}/changes",
            get(changes),
        )
        .route("/api/projects/{project_id}/integrations", get(history))
        .route("/api/projects/{project_id}/integrations/review", post(review))
        .route(
            "/api/projects/{project_id}/integrations/{integration_id}/approve",
            post(approve),
        )
}

async fn recovery(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
) -> Result<Json<ApiResponse<WorktreeRecoveryResponse>>, ApiError> {
    let result = state.project.worktree_recovery(&user.id).await.map_err(api_error)?;
    let mut worktrees = Vec::new();
    for row in result.worktrees {
        worktrees.push(status_with_parent(&state, &user.id, row).await?);
    }
    Ok(Json(ApiResponse::ok(WorktreeRecoveryResponse {
        worktrees,
        issues: result
            .issues
            .into_iter()
            .map(|r| WorktreeRecoveryIssueResponse {
                conversation_id: r.conversation_id,
                project_id: r.project_id,
                agent_name: r.agent_name,
                reported_path: r.reported_path,
                error_code: r.error_code,
                created_at: r.created_at,
                checked_at: r.checked_at,
                resolved_at: r.resolved_at,
            })
            .collect(),
        integrations: result
            .integrations
            .into_iter()
            .map(|r| WorktreeRecoveryIntegrationResponse {
                project_id: r.project_id.clone(),
                receipt: receipt(r),
            })
            .collect(),
        unavailable_projects: result.unavailable_projects,
    })))
}

#[derive(Debug, Deserialize)]
struct WorkspacePathRequest {
    path: String,
}

#[derive(Debug, Serialize)]
struct RepositoryStatusResponse {
    has_repository: bool,
}

#[derive(Debug, Serialize)]
struct InitializeRepositoryResponse {
    initialized: bool,
}

async fn repository_status(
    State(state): State<ProjectRouterState>,
    Extension(_user): Extension<CurrentUser>,
    body: Result<Json<WorkspacePathRequest>, JsonRejection>,
) -> Result<Json<ApiResponse<RepositoryStatusResponse>>, ApiError> {
    let path = workspace_path(body)?;
    let has_repository = state.project.workspace_has_repository(path).await.map_err(api_error)?;
    Ok(Json(ApiResponse::ok(RepositoryStatusResponse { has_repository })))
}

async fn initialize_repository(
    State(state): State<ProjectRouterState>,
    Extension(_user): Extension<CurrentUser>,
    body: Result<Json<WorkspacePathRequest>, JsonRejection>,
) -> Result<Json<ApiResponse<InitializeRepositoryResponse>>, ApiError> {
    let path = workspace_path(body)?;
    let initialized = state
        .project
        .initialize_workspace_repository(path)
        .await
        .map_err(api_error)?;
    Ok(Json(ApiResponse::ok(InitializeRepositoryResponse { initialized })))
}

fn workspace_path(body: Result<Json<WorkspacePathRequest>, JsonRejection>) -> Result<std::path::PathBuf, ApiError> {
    let Json(request) = body.map_err(ApiError::from)?;
    let path = std::path::PathBuf::from(request.path.trim());
    if !path.is_absolute() {
        return Err(ApiError::BadRequest("path must be absolute".into()));
    }
    Ok(path)
}

async fn changes(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((project, conversation)): Path<(String, String)>,
    Query(query): Query<WorktreeChangesQuery>,
) -> Result<Json<ApiResponse<WorktreeChangesResponse>>, ApiError> {
    let result = state
        .project
        .worktree_changes(&user.id, &project, &conversation, query.repository_id.as_deref())
        .await
        .map_err(api_error)?;
    Ok(Json(ApiResponse::ok(WorktreeChangesResponse {
        head_commit: result.head_commit,
        base_commit: result.base_commit,
        dirty: result.dirty,
        conflicted: result.conflicted,
        files: result.files,
        patch: result.patch,
        patch_truncated: result.patch_truncated,
    })))
}

#[derive(Debug, Deserialize)]
struct WorktreeChangesQuery {
    repository_id: Option<String>,
}

async fn list(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(project): Path<String>,
) -> Result<Json<ApiResponse<Vec<WorktreeStatusResponse>>>, ApiError> {
    let rows = state
        .project
        .recorded_worktrees(&user.id, &project)
        .await
        .map_err(api_error)?;
    let mut result = Vec::new();
    for row in rows {
        result.push(status_with_parent(&state, &user.id, row).await?);
    }
    Ok(Json(ApiResponse::ok(result)))
}

async fn status_with_parent(
    state: &ProjectRouterState,
    user: &str,
    row: WorktreeRecord,
) -> Result<WorktreeStatusResponse, ApiError> {
    let parent = state
        .project
        .worktree_parent_team(user, row.team_id.as_deref())
        .await
        .map_err(api_error)?;
    let mut status = worktree_status(row);
    status.parent_team_id = parent;
    Ok(status)
}

fn worktree_status(r: WorktreeRecord) -> WorktreeStatusResponse {
    let repository_root = std::path::Path::new(&r.repository_root);
    WorktreeStatusResponse {
        parent_team_id: None,
        conversation_id: r.conversation_id,
        project_id: r.project_id,
        team_id: r.team_id,
        agent_name: r.agent_name,
        agent_role: r.agent_role,
        repository_id: repository_id(repository_root),
        repository_name: repository_root
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("repository")
            .to_owned(),
        worktree_path: r.worktree_path,
        branch_name: r.branch_name,
        base_ref: r.base_ref,
        base_commit: r.base_commit,
        head_commit: r.head_commit,
        state: r.state,
        dirty: r.dirty,
        conflicted: r.conflicted,
        error_code: r.error_code,
        checked_at: r.checked_at,
    }
}

async fn history(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(project): Path<String>,
) -> Result<Json<ApiResponse<Vec<IntegrationReceiptResponse>>>, ApiError> {
    let rows = state
        .project
        .worktree_integration_history(&user.id, &project)
        .await
        .map_err(api_error)?;
    Ok(Json(ApiResponse::ok(rows.into_iter().map(receipt).collect())))
}

async fn review(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path(project): Path<String>,
    body: Result<Json<ReviewWorktreeRequest>, JsonRejection>,
) -> Result<Json<ApiResponse<IntegrationPreviewResponse>>, ApiError> {
    let Json(request) = body.map_err(ApiError::from)?;
    let result = state
        .project
        .review_worktree_integration(
            &user.id,
            &project,
            &request.source_conversation_id,
            request.target_conversation_id.as_deref(),
            request.repository_id.as_deref(),
        )
        .await
        .map_err(api_error)?;
    Ok(Json(ApiResponse::ok(IntegrationPreviewResponse {
        receipt: receipt(result.receipt),
        files: result.review.files,
        patch: result.review.patch,
        patch_truncated: result.review.patch_truncated,
        conflicts: result.review.conflicts,
        already_integrated: result.review.already_integrated,
    })))
}

async fn approve(
    State(state): State<ProjectRouterState>,
    Extension(user): Extension<CurrentUser>,
    Path((project, id)): Path<(String, String)>,
    body: Result<Json<ApproveIntegrationRequest>, JsonRejection>,
) -> Result<Json<ApiResponse<IntegrationReceiptResponse>>, ApiError> {
    let Json(request) = body.map_err(ApiError::from)?;
    let result = state
        .project
        .approve_worktree_integration(&user.id, &project, &id, request.approved)
        .await
        .map_err(api_error)?;
    Ok(Json(ApiResponse::ok(receipt(result))))
}

fn receipt(r: WorktreeIntegration) -> IntegrationReceiptResponse {
    let repository_id = repository_id(std::path::Path::new(&r.repository_root));
    IntegrationReceiptResponse {
        integration_id: r.integration_id,
        source_conversation_id: r.source_conversation_id,
        target_conversation_id: r.target_conversation_id,
        repository_id,
        target_branch_ref: r.target_branch_ref,
        source_head: r.source_head,
        target_head: r.target_head,
        result_head: r.result_head,
        state: r.state,
        error_code: r.error_code,
        approved_at: r.approved_at,
        created_at: r.created_at,
    }
}

fn api_error(error: WorktreeError) -> ApiError {
    let (status, code, message) = match error {
        WorktreeError::OwnershipMismatch => (
            StatusCode::NOT_FOUND,
            "worktree_unavailable",
            "Worktree ownership or identity requires review",
        ),
        WorktreeError::StaleReview => (
            StatusCode::CONFLICT,
            "stale_review",
            "Changes have advanced; refresh the review",
        ),
        WorktreeError::IntegrationConflict => (
            StatusCode::CONFLICT,
            "integration_conflict",
            "Resolve conflicting changes before integrating",
        ),
        WorktreeError::UncommittedChanges => (
            StatusCode::CONFLICT,
            "uncommitted_changes",
            "Commit or preserve uncommitted changes before integrating",
        ),
        WorktreeError::IntegrationBusy => (
            StatusCode::CONFLICT,
            "integration_busy",
            "An agent or Git operation is active; try again when idle",
        ),
        WorktreeError::ApprovalRequired => (
            StatusCode::BAD_REQUEST,
            "approval_required",
            "Explicit approval is required",
        ),
        WorktreeError::RepositoryUnavailable { .. } => (
            StatusCode::BAD_REQUEST,
            "repository_unavailable",
            "The folder does not exist or is not a directory",
        ),
        WorktreeError::InsideRepository { .. } => (
            StatusCode::CONFLICT,
            "inside_repository",
            "The folder is inside an existing Git repository",
        ),
        WorktreeError::RecoveryRequired => (
            StatusCode::CONFLICT,
            "integration_recovery_required",
            "Integration was interrupted; work is preserved for recovery",
        ),
        _ => (
            StatusCode::INTERNAL_SERVER_ERROR,
            "worktree_operation_failed",
            "Worktree operation failed; no automatic cleanup was performed",
        ),
    };
    ApiError::coded(status, code, message, None)
}
