//! E2E tests for the "Open in" and conversation export endpoints: auth, CSRF,
//! workspace restriction, owner isolation, and the Markdown / ZIP export of stored
//! messages. No test launches a real application: a successful launch is covered by
//! the unit tests' fake launcher, and every launch request here is refused before it.

mod common;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;

use aionui_db::{ConversationRowUpdate, IConversationRepository};
use common::{body_json, build_app, get_request, get_with_token, json_with_token, setup_and_login};

async fn create_conversation(app: &mut axum::Router, token: &str, csrf: &str, name: &str) -> String {
    let req = json_with_token(
        "POST",
        "/api/conversations",
        json!({ "type": "acp", "name": name, "extra": { "backend": "gemini" } }),
        token,
        csrf,
    );
    let resp = app.clone().oneshot(req).await.unwrap();
    body_json(resp).await["data"]["id"].as_str().unwrap().to_owned()
}

async fn set_extra(services: &aionui_app::AppServices, conv_id: &str, extra: Value) {
    let repo = aionui_db::SqliteConversationRepository::new(services.database.pool().clone());
    let user_id = repo.owner_user_id(conv_id).await.unwrap().unwrap();
    IConversationRepository::update(
        &repo,
        &user_id,
        conv_id,
        &ConversationRowUpdate {
            extra: Some(extra.to_string()),
            ..Default::default()
        },
    )
    .await
    .unwrap();
}

async fn insert(
    services: &aionui_app::AppServices,
    conv_id: &str,
    id: &str,
    kind: &str,
    position: &str,
    content: Value,
    created_at: i64,
) {
    let repo = aionui_db::SqliteConversationRepository::new(services.database.pool().clone());
    let user_id = repo.owner_user_id(conv_id).await.unwrap().unwrap();
    let row = aionui_db::models::MessageRow {
        id: id.into(),
        conversation_id: conv_id.into(),
        msg_id: None,
        r#type: kind.into(),
        content: content.to_string(),
        position: Some(position.into()),
        status: Some("finish".into()),
        hidden: false,
        created_at,
        backend_turn_id: None,
    };
    IConversationRepository::insert_message(&repo, &user_id, &row)
        .await
        .unwrap();
}

fn post_without_csrf(uri: &str, token: &str, body: Value) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

fn post_without_auth(uri: &str, csrf: &str, body: Value) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri(uri)
        .header("x-csrf-token", csrf)
        .header("cookie", format!("aionui-csrf-token={csrf}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

async fn body_bytes(resp: axum::response::Response) -> Vec<u8> {
    axum::body::to_bytes(resp.into_body(), usize::MAX)
        .await
        .unwrap()
        .to_vec()
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|window| window == needle)
}

// ── Open in ─────────────────────────────────────────────────────────

#[tokio::test]
async fn open_in_catalog_and_icons_require_auth() {
    let (mut app, services) = build_app().await;
    let (token, _csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;

    let resp = app.clone().oneshot(get_request("/api/open-in/apps")).await.unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);
    let resp = app
        .clone()
        .oneshot(get_request("/api/open-in/icons/finder"))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    let resp = app
        .clone()
        .oneshot(get_with_token("/api/open-in/apps", &token))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let json = body_json(resp).await;
    assert!(json["data"]["apps"].is_array());
    if cfg!(target_os = "macos") {
        let apps = json["data"]["apps"].as_array().unwrap();
        assert!(
            apps.iter().any(|app| app == "finder"),
            "Finder ships with macOS: {apps:?}"
        );
        assert!(apps.iter().any(|app| app == "terminal"));
    }

    let resp = app
        .oneshot(get_with_token("/api/open-in/icons/not-an-app", &token))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn open_in_refuses_missing_auth_missing_csrf_and_foreign_conversations() {
    let (mut app, services) = build_app().await;
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let workspace = tempfile::tempdir().unwrap();
    let conv = create_conversation(&mut app, &token, &csrf, "Open me").await;
    set_extra(
        &services,
        &conv,
        json!({ "workspace": workspace.path(), "backend": "gemini" }),
    )
    .await;
    let uri = format!("/api/conversations/{conv}/open-in");
    let body = json!({ "app": "nope" });

    let resp = app
        .clone()
        .oneshot(post_without_auth(&uri, &csrf, body.clone()))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    let resp = app
        .clone()
        .oneshot(post_without_csrf(&uri, &token, body.clone()))
        .await
        .unwrap();
    assert_eq!(
        resp.status(),
        StatusCode::FORBIDDEN,
        "state-changing request needs the CSRF token"
    );

    let (other_token, other_csrf) = setup_and_login(&mut app, &services, "other", "StrongP@ss2").await;
    let resp = app
        .oneshot(json_with_token("POST", &uri, body, &other_token, &other_csrf))
        .await
        .unwrap();
    assert_eq!(
        resp.status(),
        StatusCode::NOT_FOUND,
        "another user's conversation is invisible"
    );
}

#[tokio::test]
async fn open_in_restricts_the_path_to_the_conversation_workspace() {
    let (mut app, services) = build_app().await;
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let workspace = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::create_dir(workspace.path().join("src")).unwrap();
    std::fs::write(outside.path().join("secret.txt"), "s").unwrap();
    let conv = create_conversation(&mut app, &token, &csrf, "Workspace").await;
    set_extra(
        &services,
        &conv,
        json!({ "workspace": workspace.path(), "backend": "gemini" }),
    )
    .await;
    let uri = format!("/api/conversations/{conv}/open-in");

    let post = |app: axum::Router, body: Value| {
        let (token, csrf, uri) = (token.clone(), csrf.clone(), uri.clone());
        async move {
            let resp = app
                .oneshot(json_with_token("POST", &uri, body, &token, &csrf))
                .await
                .unwrap();
            let status = resp.status();
            (status, body_json(resp).await)
        }
    };

    for path in ["../x", "src/../../x", "/etc/passwd"] {
        let (status, json) = post(app.clone(), json!({ "app": "finder", "path": path })).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{path}: {json}");
    }
    let outside_file = outside.path().join("secret.txt");
    let (status, _) = post(app.clone(), json!({ "app": "finder", "path": outside_file })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = post(app.clone(), json!({ "app": "finder", "path": "missing.txt" })).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    // A valid workspace path with an id that is not in the catalog is refused before any launch.
    let (status, json) = post(app.clone(), json!({ "app": "not-an-app", "path": "src" })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{json}");
    let (status, _) = post(app.clone(), json!({ "app": "not-an-app" })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = post(app.clone(), json!({ "path": "src" })).await;
    assert!(status.is_client_error(), "a body without `app` is refused: {status}");

    // A conversation with no workspace has nothing to open. (A freshly created one is given a
    // default workspace, so the workspace is removed explicitly; the app id is not a real one so
    // that nothing can launch even if the check regressed.)
    let bare = create_conversation(&mut app, &token, &csrf, "Bare").await;
    set_extra(&services, &bare, json!({ "backend": "gemini" })).await;
    let resp = app
        .oneshot(json_with_token(
            "POST",
            &format!("/api/conversations/{bare}/open-in"),
            json!({ "app": "not-an-app" }),
            &token,
            &csrf,
        ))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);
    let json = body_json(resp).await;
    assert!(json["error"].as_str().unwrap().contains("no workspace"), "{json}");
}

// ── Export ──────────────────────────────────────────────────────────

async fn seed_chat(services: &aionui_app::AppServices, conv: &str, attachment: Option<&str>) {
    let user_text = match attachment {
        Some(path) => format!("Please review\n[[AION_FILES]]\n{path}"),
        None => "Please review".to_owned(),
    };
    insert(
        services,
        conv,
        "m1",
        "text",
        "right",
        json!({ "content": user_text }),
        1000,
    )
    .await;
    insert(
        services,
        conv,
        "m2",
        "text",
        "left",
        json!({ "content": "Looking." }),
        2000,
    )
    .await;
    insert(
        services,
        conv,
        "m3",
        "tool_call",
        "left",
        json!({ "call_id": "c", "name": "bash", "args": { "command": "ls" }, "output": "a.rs\n", "status": "completed" }),
        3000,
    )
    .await;
    insert(
        services,
        conv,
        "m4",
        "thinking",
        "left",
        json!({ "content": "private thoughts" }),
        3500,
    )
    .await;
    insert(
        services,
        conv,
        "m5",
        "text",
        "left",
        json!({ "content": "All good." }),
        4000,
    )
    .await;
}

#[tokio::test]
async fn export_markdown_renders_the_stored_messages_for_the_owner_only() {
    let (mut app, services) = build_app().await;
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let conv = create_conversation(&mut app, &token, &csrf, "Review run").await;
    seed_chat(&services, &conv, None).await;
    let uri = format!("/api/conversations/{conv}/export?format=markdown");

    let resp = app.clone().oneshot(get_request(&uri)).await.unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    let resp = app.clone().oneshot(get_with_token(&uri, &token)).await.unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let json = body_json(resp).await;
    assert_eq!(json["data"]["title"], "Review run");
    let markdown = json["data"]["markdown"].as_str().unwrap();
    assert_eq!(
        markdown,
        [
            "# Review run",
            "",
            "> Please review",
            "",
            "<details><summary>2 previous messages</summary>",
            "",
            "**Assistant**",
            "",
            "Looking.",
            "",
            "**Tool: `bash`**",
            "",
            "```json",
            "{",
            "  \"command\": \"ls\"",
            "}",
            "```",
            "",
            "**Result**",
            "",
            "```",
            "a.rs",
            "```",
            "",
            "</details>",
            "",
            "All good.",
            "",
        ]
        .join("\n")
    );
    assert!(!markdown.contains("private thoughts"));

    // Default format is Markdown; an unknown one is refused.
    let resp = app
        .clone()
        .oneshot(get_with_token(&format!("/api/conversations/{conv}/export"), &token))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let resp = app
        .clone()
        .oneshot(get_with_token(
            &format!("/api/conversations/{conv}/export?format=pdf"),
            &token,
        ))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);

    let (other_token, _) = setup_and_login(&mut app, &services, "other", "StrongP@ss2").await;
    for format in ["markdown", "zip"] {
        let resp = app
            .clone()
            .oneshot(get_with_token(
                &format!("/api/conversations/{conv}/export?format={format}"),
                &other_token,
            ))
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND, "{format}");
    }
}

#[tokio::test]
async fn export_zip_packs_workspace_attachments_and_team_members_but_not_outside_files() {
    let (mut app, services) = build_app().await;
    let (token, csrf) = setup_and_login(&mut app, &services, "admin", "StrongP@ss1").await;
    let workspace = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::write(workspace.path().join("notes.txt"), "NOTES-CONTENT").unwrap();
    std::fs::write(outside.path().join("secret.txt"), "OUTSIDE-SECRET").unwrap();
    let inside_path = workspace.path().canonicalize().unwrap().join("notes.txt");

    let lead = create_conversation(&mut app, &token, &csrf, "Team lead").await;
    set_extra(
        &services,
        &lead,
        json!({ "workspace": workspace.path(), "backend": "gemini", "teamId": "team-1" }),
    )
    .await;
    seed_chat(&services, &lead, Some(inside_path.to_str().unwrap())).await;
    insert(
        &services,
        &lead,
        "m6",
        "text",
        "right",
        json!({ "content": format!("and this\n[[AION_FILES]]\n{}", outside.path().join("secret.txt").display()) }),
        5000,
    )
    .await;

    let member = create_conversation(&mut app, &token, &csrf, "Reviewer").await;
    set_extra(&services, &member, json!({ "backend": "gemini", "teamId": "team-1" })).await;
    insert(
        &services,
        &member,
        "r1",
        "text",
        "left",
        json!({ "content": "MEMBER-REPLY" }),
        1000,
    )
    .await;
    let stranger = create_conversation(&mut app, &token, &csrf, "Unrelated").await;
    insert(
        &services,
        &stranger,
        "s1",
        "text",
        "left",
        json!({ "content": "STRANGER-REPLY" }),
        1000,
    )
    .await;

    let resp = app
        .clone()
        .oneshot(get_with_token(
            &format!("/api/conversations/{lead}/export?format=zip&members={member},{stranger}"),
            &token,
        ))
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(resp.headers()["content-type"], "application/zip");
    assert_eq!(
        resp.headers()["content-disposition"],
        "attachment; filename=\"team-lead.zip\""
    );
    let bytes = body_bytes(resp).await;

    assert!(bytes.starts_with(b"PK\x03\x04"));
    assert!(contains(&bytes, b"conversation.md"));
    assert!(contains(&bytes, b"attachments/001-notes.txt"));
    assert!(
        contains(&bytes, b"NOTES-CONTENT"),
        "attachments are stored uncompressed"
    );
    assert!(
        !contains(&bytes, b"OUTSIDE-SECRET"),
        "files outside the workspace are never read"
    );
    assert!(contains(&bytes, b"members/reviewer-"));
    assert!(
        !contains(&bytes, b"members/unrelated-"),
        "non-team conversations are skipped"
    );
    assert!(!contains(&bytes, b"STRANGER-REPLY"));

    // Without `members` only the conversation and its attachments are packed.
    let resp = app
        .oneshot(get_with_token(
            &format!("/api/conversations/{lead}/export?format=zip"),
            &token,
        ))
        .await
        .unwrap();
    assert!(!contains(&body_bytes(resp).await, b"members/"));
}
