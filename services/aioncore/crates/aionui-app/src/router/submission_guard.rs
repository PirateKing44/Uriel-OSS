//! Durable at-most-once guard for authenticated command submissions.
//!
//! Clients opt in with `Idempotency-Key: <uuid>`. The first request reserves a
//! SQLite receipt before the handler runs. Completed responses are replayed
//! byte-for-byte; an interrupted pending request is never executed again
//! automatically because its side effects may already have happened.

use aionui_api_types::ErrorResponse;
use aionui_auth::CurrentUser;
use aionui_db::SqlitePool;
use axum::body::{Body, Bytes, to_bytes};
use axum::extract::{Request, State};
use axum::http::{HeaderValue, Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use sha2::{Digest, Sha256};
use uuid::Uuid;

const IDEMPOTENCY_KEY: &str = "idempotency-key";
const MAX_RECEIPT_BODY_BYTES: usize = 1_048_576;

#[derive(Clone)]
pub struct SubmissionGuardState {
    pool: SqlitePool,
}

impl SubmissionGuardState {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

struct StoredReceipt {
    request_hash: String,
    state: String,
    response_status: Option<i64>,
    response_content_type: Option<String>,
    response_body: Option<Vec<u8>>,
}

enum Reservation {
    First,
    Completed(StoredReceipt),
    Pending,
    KeyReused,
}

pub async fn guard_submission(State(state): State<SubmissionGuardState>, mut request: Request, next: Next) -> Response {
    if !is_mutating(request.method()) {
        return next.run(request).await;
    }
    let Some(raw_key) = request.headers().get(IDEMPOTENCY_KEY) else {
        return next.run(request).await;
    };
    let Ok(key) = raw_key.to_str().map(str::to_owned) else {
        return error_response(
            StatusCode::BAD_REQUEST,
            "Invalid Idempotency-Key",
            "INVALID_IDEMPOTENCY_KEY",
        );
    };
    if Uuid::parse_str(&key).is_err() {
        return error_response(
            StatusCode::BAD_REQUEST,
            "Idempotency-Key must be a UUID",
            "INVALID_IDEMPOTENCY_KEY",
        );
    }
    let Some(user) = request.extensions().get::<CurrentUser>().cloned() else {
        return error_response(
            StatusCode::INTERNAL_SERVER_ERROR,
            "Submission guard requires an authenticated user",
            "SUBMISSION_GUARD_AUTH_MISSING",
        );
    };

    let (parts, body) = request.into_parts();
    let body = match to_bytes(body, MAX_RECEIPT_BODY_BYTES).await {
        Ok(body) => body,
        Err(_) => {
            return error_response(
                StatusCode::PAYLOAD_TOO_LARGE,
                "Submission is too large for reliable retry",
                "SUBMISSION_TOO_LARGE",
            );
        }
    };
    let route = parts.uri.path().to_owned();
    let request_hash = hash_request(&parts.method, &parts.uri.to_string(), &body);

    let reservation = match reserve(&state.pool, &user.id, &key, &request_hash, &route).await {
        Ok(value) => value,
        Err(error) => {
            tracing::error!(error = %error, "submission receipt reservation failed");
            return error_response(
                StatusCode::SERVICE_UNAVAILABLE,
                "Reliable submission tracking is temporarily unavailable",
                "SUBMISSION_GUARD_UNAVAILABLE",
            );
        }
    };
    match reservation {
        Reservation::Completed(receipt) => return replay(receipt),
        Reservation::Pending => {
            return error_response(
                StatusCode::CONFLICT,
                "The original submission may still have been accepted. Refresh before sending it again.",
                "SUBMISSION_OUTCOME_UNKNOWN",
            );
        }
        Reservation::KeyReused => {
            return error_response(
                StatusCode::CONFLICT,
                "This Idempotency-Key was already used for a different request",
                "IDEMPOTENCY_KEY_REUSED",
            );
        }
        Reservation::First => {}
    }

    request = Request::from_parts(parts, Body::from(body));
    let response = next.run(request).await;
    let (response_parts, response_body) = response.into_parts();
    let response_body = match to_bytes(response_body, MAX_RECEIPT_BODY_BYTES).await {
        Ok(body) => body,
        Err(_) => {
            tracing::error!(submission_key = %key, "submission response exceeded receipt limit");
            return error_response(
                StatusCode::INTERNAL_SERVER_ERROR,
                "The submission result could not be saved safely",
                "SUBMISSION_RECEIPT_TOO_LARGE",
            );
        }
    };
    let content_type = response_parts
        .headers
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .map(str::to_owned);
    if let Err(error) = complete(
        &state.pool,
        &user.id,
        &key,
        response_parts.status,
        content_type.as_deref(),
        &response_body,
    )
    .await
    {
        // Do not report the handler response when we failed to durably save it:
        // the client would otherwise retry and receive an ambiguous pending row.
        tracing::error!(error = %error, submission_key = %key, "submission receipt completion failed");
        return error_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "The submission may have been accepted, but its receipt could not be saved. Refresh before retrying.",
            "SUBMISSION_OUTCOME_UNKNOWN",
        );
    }

    Response::from_parts(response_parts, Body::from(response_body))
}

fn is_mutating(method: &Method) -> bool {
    matches!(*method, Method::POST | Method::PUT | Method::PATCH | Method::DELETE)
}

fn hash_request(method: &Method, uri: &str, body: &Bytes) -> String {
    let mut hasher = Sha256::new();
    hasher.update(method.as_str().as_bytes());
    hasher.update(b"\0");
    hasher.update(uri.as_bytes());
    hasher.update(b"\0");
    hasher.update(body);
    format!("{:x}", hasher.finalize())
}

async fn reserve(
    pool: &SqlitePool,
    user_id: &str,
    key: &str,
    request_hash: &str,
    route: &str,
) -> Result<Reservation, sqlx::Error> {
    let now = chrono::Utc::now().timestamp_millis();
    let inserted = sqlx::query(
        "INSERT OR IGNORE INTO submission_receipts
         (user_id, submission_key, request_hash, request_route, state, created_at)
         VALUES (?, ?, ?, ?, 'pending', ?)",
    )
    .bind(user_id)
    .bind(key)
    .bind(request_hash)
    .bind(route)
    .bind(now)
    .execute(pool)
    .await?;
    if inserted.rows_affected() == 1 {
        return Ok(Reservation::First);
    }

    let row = sqlx::query_as::<_, (String, String, Option<i64>, Option<String>, Option<Vec<u8>>)>(
        "SELECT request_hash, state, response_status, response_content_type, response_body
         FROM submission_receipts WHERE user_id = ? AND submission_key = ?",
    )
    .bind(user_id)
    .bind(key)
    .fetch_one(pool)
    .await?;
    let receipt = StoredReceipt {
        request_hash: row.0,
        state: row.1,
        response_status: row.2,
        response_content_type: row.3,
        response_body: row.4,
    };
    if receipt.request_hash != request_hash {
        Ok(Reservation::KeyReused)
    } else if receipt.state == "completed" {
        Ok(Reservation::Completed(receipt))
    } else {
        Ok(Reservation::Pending)
    }
}

async fn complete(
    pool: &SqlitePool,
    user_id: &str,
    key: &str,
    status: StatusCode,
    content_type: Option<&str>,
    body: &Bytes,
) -> Result<(), sqlx::Error> {
    let completed_at = chrono::Utc::now().timestamp_millis();
    sqlx::query(
        "UPDATE submission_receipts
         SET state = 'completed', response_status = ?, response_content_type = ?, response_body = ?, completed_at = ?
         WHERE user_id = ? AND submission_key = ? AND state = 'pending'",
    )
    .bind(i64::from(status.as_u16()))
    .bind(content_type)
    .bind(body.as_ref())
    .bind(completed_at)
    .bind(user_id)
    .bind(key)
    .execute(pool)
    .await?;
    Ok(())
}

fn replay(receipt: StoredReceipt) -> Response {
    let Some(status) = receipt
        .response_status
        .and_then(|value| u16::try_from(value).ok())
        .and_then(|value| StatusCode::from_u16(value).ok())
    else {
        return error_response(
            StatusCode::INTERNAL_SERVER_ERROR,
            "Saved submission receipt is incomplete",
            "INVALID_SUBMISSION_RECEIPT",
        );
    };
    let mut response = (status, receipt.response_body.unwrap_or_default()).into_response();
    if let Some(content_type) = receipt.response_content_type
        && let Ok(value) = HeaderValue::from_str(&content_type)
    {
        response.headers_mut().insert(header::CONTENT_TYPE, value);
    }
    response
}

fn error_response(status: StatusCode, message: &str, code: &str) -> Response {
    (status, axum::Json(ErrorResponse::new(message, code))).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::Router;
    use axum::middleware::from_fn_with_state;
    use axum::routing::post;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tower::ServiceExt;

    async fn test_pool() -> SqlitePool {
        let database = aionui_db::init_database_memory().await.expect("database");
        database.pool().clone()
    }

    fn user_middleware(mut request: Request, next: Next) -> impl std::future::Future<Output = Response> {
        request.extensions_mut().insert(CurrentUser::local_default());
        next.run(request)
    }

    async fn response_bytes(response: Response) -> Bytes {
        to_bytes(response.into_body(), usize::MAX).await.expect("body")
    }

    #[tokio::test]
    async fn completed_submission_replays_without_running_handler_twice() {
        let pool = test_pool().await;
        let calls = Arc::new(AtomicUsize::new(0));
        let handler_calls = calls.clone();
        let app = Router::new()
            .route(
                "/submit",
                post(move || {
                    let handler_calls = handler_calls.clone();
                    async move {
                        let call = handler_calls.fetch_add(1, Ordering::SeqCst) + 1;
                        (StatusCode::ACCEPTED, format!("accepted-{call}"))
                    }
                }),
            )
            .route_layer(from_fn_with_state(SubmissionGuardState::new(pool), guard_submission))
            .route_layer(axum::middleware::from_fn(user_middleware));
        let key = Uuid::new_v4().to_string();
        let make_request = || {
            Request::builder()
                .method(Method::POST)
                .uri("/submit")
                .header(IDEMPOTENCY_KEY, &key)
                .body(Body::from("same body"))
                .unwrap()
        };

        let first = app.clone().oneshot(make_request()).await.unwrap();
        let second = app.oneshot(make_request()).await.unwrap();

        assert_eq!(first.status(), StatusCode::ACCEPTED);
        assert_eq!(second.status(), StatusCode::ACCEPTED);
        assert_eq!(response_bytes(first).await, response_bytes(second).await);
        assert_eq!(calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn interrupted_pending_submission_is_not_run_again() {
        let pool = test_pool().await;
        let key = Uuid::new_v4().to_string();
        let hash = hash_request(&Method::POST, "/submit", &Bytes::from_static(b"same body"));
        assert!(matches!(
            reserve(&pool, "system_default_user", &key, &hash, "/submit")
                .await
                .unwrap(),
            Reservation::First
        ));
        let calls = Arc::new(AtomicUsize::new(0));
        let handler_calls = calls.clone();
        let app = Router::new()
            .route(
                "/submit",
                post(move || {
                    let handler_calls = handler_calls.clone();
                    async move {
                        handler_calls.fetch_add(1, Ordering::SeqCst);
                        StatusCode::ACCEPTED
                    }
                }),
            )
            .route_layer(from_fn_with_state(SubmissionGuardState::new(pool), guard_submission))
            .route_layer(axum::middleware::from_fn(user_middleware));
        let request = Request::builder()
            .method(Method::POST)
            .uri("/submit")
            .header(IDEMPOTENCY_KEY, key)
            .body(Body::from("same body"))
            .unwrap();

        let response = app.oneshot(request).await.unwrap();

        assert_eq!(response.status(), StatusCode::CONFLICT);
        assert!(String::from_utf8_lossy(&response_bytes(response).await).contains("SUBMISSION_OUTCOME_UNKNOWN"));
        assert_eq!(calls.load(Ordering::SeqCst), 0);
    }
}
