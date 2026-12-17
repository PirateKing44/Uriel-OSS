use crate::{DbError, SqlitePool, SubteamRecord};

pub(crate) async fn get(pool: &SqlitePool, user: &str, child: &str) -> Result<Option<SubteamRecord>, DbError> {
    Ok(
        sqlx::query_as("SELECT * FROM subteams WHERE user_id=? AND child_team_id=?")
            .bind(user)
            .bind(child)
            .fetch_optional(pool)
            .await?,
    )
}

pub(crate) async fn list(pool: &SqlitePool, user: &str, parent: &str) -> Result<Vec<SubteamRecord>, DbError> {
    Ok(
        sqlx::query_as("SELECT * FROM subteams WHERE user_id=? AND parent_team_id=? ORDER BY created_at,child_team_id")
            .bind(user)
            .bind(parent)
            .fetch_all(pool)
            .await?,
    )
}

pub(crate) async fn claim(pool: &SqlitePool, row: &SubteamRecord) -> Result<(), DbError> {
    // One SQLite statement serializes both the ownership/depth checks and the
    // small first-release family limit, including simultaneous requests.
    let result = sqlx::query("INSERT INTO subteams (child_team_id,parent_team_id,user_id,project_id,request_id,name,brief,base_ref,base_commit,base_commits_json,state,created_at,updated_at) SELECT ?,?,?,?,?,?,?,?,?,?,'provisioning',?,? WHERE EXISTS (SELECT 1 FROM teams WHERE id=? AND user_id=? AND project_id=? AND workspace_mode='isolated' AND archived_at IS NULL) AND NOT EXISTS (SELECT 1 FROM subteams WHERE child_team_id=?) AND (SELECT count(*) FROM subteams s LEFT JOIN teams t ON t.id=s.child_team_id WHERE s.user_id=? AND s.parent_team_id=? AND (t.id IS NULL OR t.archived_at IS NULL)) < 3")
        .bind(&row.child_team_id).bind(&row.parent_team_id).bind(&row.user_id).bind(&row.project_id)
        .bind(&row.request_id).bind(&row.name).bind(&row.brief).bind(&row.base_ref).bind(&row.base_commit)
        .bind(&row.base_commits_json)
        .bind(row.created_at).bind(row.updated_at)
        .bind(&row.parent_team_id).bind(&row.user_id).bind(&row.project_id).bind(&row.parent_team_id)
        .bind(&row.user_id).bind(&row.parent_team_id).execute(pool).await?;
    if result.rows_affected() != 1 {
        return Err(DbError::Conflict(
            "Subteam parent unavailable, nested subteams unsupported, or family limit reached".into(),
        ));
    }
    Ok(())
}

pub(crate) async fn retry(pool: &SqlitePool, user: &str, child: &str) -> Result<(), DbError> {
    // A request may be replayed only when the durable intent is the sole
    // artifact. Once any team, conversation, or worktree exists, automatic
    // replay could allocate a second identity and must remain a manual repair.
    let changed = sqlx::query(
        "UPDATE subteams SET state='provisioning',updated_at=? \
         WHERE user_id=? AND child_team_id=? AND state IN ('provisioning','failed') \
         AND NOT EXISTS (SELECT 1 FROM teams WHERE user_id=? AND id=?) \
         AND NOT EXISTS (SELECT 1 FROM worktree_records WHERE user_id=? AND team_id=?) \
         AND NOT EXISTS (SELECT 1 FROM conversations WHERE user_id=? AND json_valid(extra) \
             AND COALESCE(NULLIF(json_extract(extra, '$.team_id'), ''), NULLIF(json_extract(extra, '$.teamId'), ''))=?)",
    )
    .bind(aionui_common::now_ms())
    .bind(user)
    .bind(child)
    .bind(user)
    .bind(child)
    .bind(user)
    .bind(child)
    .bind(user)
    .bind(child)
    .execute(pool)
    .await?;
    if changed.rows_affected() != 1 {
        return Err(DbError::Conflict(
            "Subteam provisioning artifacts require manual recovery".into(),
        ));
    }
    Ok(())
}

pub(crate) async fn finish(pool: &SqlitePool, user: &str, child: &str, state: &str) -> Result<(), DbError> {
    if !matches!(state, "ready" | "failed") {
        return Err(DbError::Conflict("Invalid subteam transition".into()));
    }
    let changed = sqlx::query(
        "UPDATE subteams SET state=?,updated_at=? WHERE user_id=? AND child_team_id=? AND state='provisioning'",
    )
    .bind(state)
    .bind(aionui_common::now_ms())
    .bind(user)
    .bind(child)
    .execute(pool)
    .await?;
    if changed.rows_affected() != 1 {
        return Err(DbError::Conflict("Subteam creation is not pending".into()));
    }
    Ok(())
}
