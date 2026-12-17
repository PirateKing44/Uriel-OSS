/// One pull request linked to a conversation (`conversation_pull_requests`).
#[derive(Debug, Clone, PartialEq, sqlx::FromRow)]
pub struct PullRequestLinkRow {
    pub id: String,
    pub user_id: String,
    pub conversation_id: String,
    pub url: String,
    pub host: String,
    pub owner: String,
    pub name: String,
    pub number: i64,
    pub origin: String,
    pub dismissed: bool,
    pub snapshot_json: Option<String>,
    pub failure_json: Option<String>,
    pub fetched_at: Option<i64>,
    pub failures: i64,
    pub terminal: bool,
    pub created_at: i64,
    pub updated_at: i64,
}

/// A tool-call message as stored (merged across streaming frames).
#[derive(Debug, Clone, PartialEq, sqlx::FromRow)]
pub struct ToolMessageRow {
    pub id: String,
    pub r#type: String,
    pub content: String,
    pub status: Option<String>,
}
