#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct SubteamRecord {
    pub child_team_id: String,
    pub parent_team_id: String,
    pub user_id: String,
    pub project_id: String,
    pub request_id: String,
    pub name: String,
    pub brief: String,
    pub base_ref: String,
    pub base_commit: String,
    pub base_commits_json: Option<String>,
    pub state: String,
    pub created_at: i64,
    pub updated_at: i64,
}
