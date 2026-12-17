use sqlx::SqlitePool;

use crate::error::DbError;
use crate::models::{SkillImportRecordRow, SkillRow};
use crate::repository::skill::{
    CreateSkillImportRecordParams, ISkillRepository, UpsertLinkedSkillParams, UpsertSkillParams,
};

const DEFAULT_USER_ID: &str = "system_default_user";

/// SQLite-backed implementation of [`ISkillRepository`].
#[derive(Clone, Debug)]
pub struct SqliteSkillRepository {
    pool: SqlitePool,
}

impl SqliteSkillRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

#[async_trait::async_trait]
impl ISkillRepository for SqliteSkillRepository {
    async fn list(&self) -> Result<Vec<SkillRow>, DbError> {
        self.list_for_user(DEFAULT_USER_ID).await
    }

    async fn list_for_user(&self, user_id: &str) -> Result<Vec<SkillRow>, DbError> {
        let rows = sqlx::query_as::<_, SkillRow>(
            "SELECT * FROM skills \
             WHERE (user_id IS NULL OR user_id = ?) AND deleted_at IS NULL AND enabled = 1 \
             ORDER BY updated_at DESC, name ASC",
        )
        .bind(user_id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }

    async fn find_by_name(&self, name: &str) -> Result<Option<SkillRow>, DbError> {
        self.find_by_name_for_user(DEFAULT_USER_ID, name).await
    }

    async fn find_by_name_for_user(&self, user_id: &str, name: &str) -> Result<Option<SkillRow>, DbError> {
        let row = sqlx::query_as::<_, SkillRow>(
            "SELECT * FROM skills \
             WHERE (user_id IS NULL OR user_id = ?) AND name = ? AND deleted_at IS NULL AND enabled = 1 \
             ORDER BY user_id IS NULL ASC \
             LIMIT 1",
        )
        .bind(user_id)
        .bind(name)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row)
    }

    async fn find_by_name_any(&self, name: &str) -> Result<Option<SkillRow>, DbError> {
        self.find_by_name_any_for_user(DEFAULT_USER_ID, name).await
    }

    async fn find_by_name_any_for_user(&self, user_id: &str, name: &str) -> Result<Option<SkillRow>, DbError> {
        let row = sqlx::query_as::<_, SkillRow>(
            "SELECT * FROM skills \
             WHERE (user_id IS NULL OR user_id = ?) AND name = ? \
             ORDER BY user_id IS NULL ASC \
             LIMIT 1",
        )
        .bind(user_id)
        .bind(name)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row)
    }

    async fn upsert(&self, params: UpsertSkillParams<'_>) -> Result<SkillRow, DbError> {
        self.upsert_for_user(DEFAULT_USER_ID, params).await
    }

    async fn upsert_for_user(&self, user_id: &str, params: UpsertSkillParams<'_>) -> Result<SkillRow, DbError> {
        let now = aionui_common::now_ms();
        let existing = sqlx::query_as::<_, SkillRow>("SELECT * FROM skills WHERE user_id = ? AND name = ?")
            .bind(user_id)
            .bind(params.name)
            .fetch_optional(&self.pool)
            .await?;
        let id = existing
            .as_ref()
            .map(|row| row.id.clone())
            .unwrap_or_else(|| aionui_common::generate_prefixed_id("skill"));
        let created_at = existing.as_ref().map(|row| row.created_at).unwrap_or(now);

        sqlx::query(
            "INSERT INTO skills \
                (id, user_id, name, description, path, source, enabled, deleted_at, created_at, updated_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?) \
             ON CONFLICT(user_id, name) WHERE user_id IS NOT NULL DO UPDATE SET \
                description = excluded.description, \
                path = excluded.path, \
                source = excluded.source, \
                enabled = excluded.enabled, \
                link_source_tool = NULL, \
                link_sources = NULL, \
                content_hash = NULL, \
                deleted_at = NULL, \
                updated_at = excluded.updated_at",
        )
        .bind(&id)
        .bind(user_id)
        .bind(params.name)
        .bind(params.description)
        .bind(params.path)
        .bind(params.source)
        .bind(params.enabled)
        .bind(created_at)
        .bind(now)
        .execute(&self.pool)
        .await?;

        self.find_by_name_any_for_user(user_id, params.name)
            .await?
            .ok_or_else(|| DbError::NotFound(format!("skill '{}' was not found after upsert", params.name)))
    }

    async fn upsert_global(&self, params: UpsertSkillParams<'_>) -> Result<SkillRow, DbError> {
        let now = aionui_common::now_ms();
        let existing = sqlx::query_as::<_, SkillRow>("SELECT * FROM skills WHERE user_id IS NULL AND name = ?")
            .bind(params.name)
            .fetch_optional(&self.pool)
            .await?;
        let id = existing
            .as_ref()
            .map(|row| row.id.clone())
            .unwrap_or_else(|| aionui_common::generate_prefixed_id("skill"));
        let created_at = existing.as_ref().map(|row| row.created_at).unwrap_or(now);

        sqlx::query(
            "INSERT INTO skills \
                (id, user_id, name, description, path, source, enabled, deleted_at, created_at, updated_at) \
             VALUES (?, NULL, ?, ?, ?, ?, ?, NULL, ?, ?) \
             ON CONFLICT(name) WHERE user_id IS NULL DO UPDATE SET \
                description = excluded.description, \
                path = excluded.path, \
                source = excluded.source, \
                enabled = excluded.enabled, \
                deleted_at = NULL, \
                updated_at = excluded.updated_at",
        )
        .bind(&id)
        .bind(params.name)
        .bind(params.description)
        .bind(params.path)
        .bind(params.source)
        .bind(params.enabled)
        .bind(created_at)
        .bind(now)
        .execute(&self.pool)
        .await?;

        sqlx::query_as::<_, SkillRow>("SELECT * FROM skills WHERE user_id IS NULL AND name = ?")
            .bind(params.name)
            .fetch_optional(&self.pool)
            .await?
            .ok_or_else(|| DbError::NotFound(format!("global skill '{}' was not found after upsert", params.name)))
    }

    async fn upsert_linked_for_user(
        &self,
        user_id: &str,
        params: UpsertLinkedSkillParams<'_>,
    ) -> Result<SkillRow, DbError> {
        let now = aionui_common::now_ms();
        let existing = sqlx::query_as::<_, SkillRow>("SELECT * FROM skills WHERE user_id = ? AND name = ?")
            .bind(user_id)
            .bind(params.name)
            .fetch_optional(&self.pool)
            .await?;
        let id = existing
            .as_ref()
            .map(|row| row.id.clone())
            .unwrap_or_else(|| aionui_common::generate_prefixed_id("skill"));
        let created_at = existing.as_ref().map(|row| row.created_at).unwrap_or(now);

        sqlx::query(
            "INSERT INTO skills \
                (id, user_id, name, description, path, source, enabled, deleted_at, created_at, updated_at, \
                 link_source_tool, link_sources, content_hash, enabled_for_all) \
             VALUES (?, ?, ?, ?, ?, 'user', 1, NULL, ?, ?, ?, ?, ?, ?) \
             ON CONFLICT(user_id, name) WHERE user_id IS NOT NULL DO UPDATE SET \
                description = excluded.description, \
                path = excluded.path, \
                source = excluded.source, \
                enabled = 1, \
                link_source_tool = excluded.link_source_tool, \
                link_sources = excluded.link_sources, \
                content_hash = excluded.content_hash, \
                enabled_for_all = excluded.enabled_for_all, \
                deleted_at = NULL, \
                updated_at = excluded.updated_at",
        )
        .bind(&id)
        .bind(user_id)
        .bind(params.name)
        .bind(params.description)
        .bind(params.path)
        .bind(created_at)
        .bind(now)
        .bind(params.link_source_tool)
        .bind(params.link_sources)
        .bind(params.content_hash)
        .bind(params.enabled_for_all)
        .execute(&self.pool)
        .await?;

        self.find_by_name_any_for_user(user_id, params.name)
            .await?
            .ok_or_else(|| DbError::NotFound(format!("skill '{}' was not found after upsert", params.name)))
    }

    async fn set_enabled_for_all_for_user(
        &self,
        user_id: &str,
        name: &str,
        enabled: bool,
    ) -> Result<SkillRow, DbError> {
        let now = aionui_common::now_ms();
        let result = sqlx::query(
            "UPDATE skills SET enabled_for_all = ?, updated_at = ? \
             WHERE user_id = ? AND name = ? AND deleted_at IS NULL",
        )
        .bind(enabled)
        .bind(now)
        .bind(user_id)
        .bind(name)
        .execute(&self.pool)
        .await?;
        if result.rows_affected() == 0 {
            return Err(DbError::NotFound(format!("skill '{name}'")));
        }
        self.find_by_name_any_for_user(user_id, name)
            .await?
            .ok_or_else(|| DbError::NotFound(format!("skill '{name}'")))
    }

    async fn list_enabled_for_all_for_user(&self, user_id: &str) -> Result<Vec<SkillRow>, DbError> {
        let rows = sqlx::query_as::<_, SkillRow>(
            "SELECT * FROM skills \
             WHERE user_id = ? AND deleted_at IS NULL AND enabled = 1 AND enabled_for_all = 1 \
             ORDER BY name ASC",
        )
        .bind(user_id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }

    async fn delete_by_name(&self, name: &str) -> Result<SkillRow, DbError> {
        self.delete_by_name_for_user(DEFAULT_USER_ID, name).await
    }

    async fn delete_by_name_for_user(&self, user_id: &str, name: &str) -> Result<SkillRow, DbError> {
        let now = aionui_common::now_ms();
        let result = sqlx::query(
            "UPDATE skills SET enabled = 0, deleted_at = ?, updated_at = ? \
             WHERE user_id = ? AND name = ? AND deleted_at IS NULL",
        )
        .bind(now)
        .bind(now)
        .bind(user_id)
        .bind(name)
        .execute(&self.pool)
        .await?;

        if result.rows_affected() == 0 {
            return Err(DbError::NotFound(format!("skill '{name}'")));
        }

        self.find_by_name_any_for_user(user_id, name)
            .await?
            .ok_or_else(|| DbError::NotFound(format!("skill '{name}'")))
    }

    async fn create_import_record(
        &self,
        params: CreateSkillImportRecordParams<'_>,
    ) -> Result<SkillImportRecordRow, DbError> {
        self.create_import_record_for_user(DEFAULT_USER_ID, params).await
    }

    async fn create_import_record_for_user(
        &self,
        user_id: &str,
        params: CreateSkillImportRecordParams<'_>,
    ) -> Result<SkillImportRecordRow, DbError> {
        let id = aionui_common::generate_prefixed_id("skill_import");
        let now = aionui_common::now_ms();

        sqlx::query(
            "INSERT INTO skill_import_records \
                (id, operation_id, source_label, source_path, source_name, skill_id, skill_name, \
                 status, error_code, error_path, actual_bytes, limit_bytes, line, column, created_at, user_id) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(&id)
        .bind(params.operation_id)
        .bind(params.source_label)
        .bind(params.source_path)
        .bind(params.source_name)
        .bind(params.skill_id)
        .bind(params.skill_name)
        .bind(params.status)
        .bind(params.error_code)
        .bind(params.error_path)
        .bind(params.actual_bytes)
        .bind(params.limit_bytes)
        .bind(params.line)
        .bind(params.column)
        .bind(now)
        .bind(user_id)
        .execute(&self.pool)
        .await?;

        let row = sqlx::query_as::<_, SkillImportRecordRow>("SELECT * FROM skill_import_records WHERE id = ?")
            .bind(&id)
            .fetch_one(&self.pool)
            .await?;
        Ok(row)
    }

    async fn list_import_records(&self, limit: i64) -> Result<Vec<SkillImportRecordRow>, DbError> {
        self.list_import_records_for_user(DEFAULT_USER_ID, limit).await
    }

    async fn list_import_records_for_user(
        &self,
        user_id: &str,
        limit: i64,
    ) -> Result<Vec<SkillImportRecordRow>, DbError> {
        let rows = sqlx::query_as::<_, SkillImportRecordRow>(
            "SELECT * FROM skill_import_records WHERE user_id = ? ORDER BY created_at DESC, id DESC LIMIT ?",
        )
        .bind(user_id)
        .bind(limit.max(0))
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::init_database_memory;

    const USER_A: &str = "system_default_user";
    const USER_B: &str = "user_b";

    async fn setup() -> (SqliteSkillRepository, crate::Database) {
        let db = init_database_memory().await.unwrap();
        let repo = SqliteSkillRepository::new(db.pool().clone());
        ensure_user(&db, USER_B).await;
        (repo, db)
    }

    async fn ensure_user(db: &crate::Database, user_id: &str) {
        sqlx::query(
            "INSERT INTO users (id, user_type, username, password_hash, status, session_generation, created_at, updated_at) \
             VALUES (?, 'local', ?, 'hash', 'active', 0, 1, 1)",
        )
        .bind(user_id)
        .bind(user_id)
        .execute(db.pool())
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn linked_skill_round_trips_and_enabled_for_all_is_per_user() {
        let (repo, _db) = setup().await;
        let row = repo
            .upsert_linked_for_user(
                USER_A,
                UpsertLinkedSkillParams {
                    name: "pdf",
                    description: Some("PDFs"),
                    path: "/home/u/.hermes/skills/productivity/pdf",
                    link_source_tool: "hermes",
                    link_sources: r#"[{"sourceTool":"hermes","path":"/home/u/.hermes/skills/productivity/pdf"}]"#,
                    content_hash: Some("abc"),
                    enabled_for_all: true,
                },
            )
            .await
            .unwrap();
        assert_eq!(row.link_source_tool.as_deref(), Some("hermes"));
        assert_eq!(row.content_hash.as_deref(), Some("abc"));
        assert!(row.enabled_for_all);
        assert_eq!(repo.list_enabled_for_all_for_user(USER_A).await.unwrap().len(), 1);
        assert!(repo.list_enabled_for_all_for_user(USER_B).await.unwrap().is_empty());

        let off = repo.set_enabled_for_all_for_user(USER_A, "pdf", false).await.unwrap();
        assert!(!off.enabled_for_all);
        assert!(repo.list_enabled_for_all_for_user(USER_A).await.unwrap().is_empty());
        assert!(repo.set_enabled_for_all_for_user(USER_B, "pdf", true).await.is_err());

        // A copy import over the same name drops the link.
        let copied = repo
            .upsert_for_user(
                USER_A,
                UpsertSkillParams {
                    name: "pdf",
                    description: None,
                    path: "/data/skills/pdf",
                    source: "user",
                    enabled: true,
                },
            )
            .await
            .unwrap();
        assert!(copied.link_source_tool.is_none());
        assert!(copied.link_sources.is_none());
    }

    #[tokio::test]
    async fn upsert_restores_soft_deleted_skill() {
        let (repo, _db) = setup().await;

        let created = repo
            .upsert(UpsertSkillParams {
                name: "sample",
                description: Some("Old"),
                path: "/tmp/old",
                source: "user",
                enabled: true,
            })
            .await
            .unwrap();
        repo.delete_by_name("sample").await.unwrap();

        let restored = repo
            .upsert(UpsertSkillParams {
                name: "sample",
                description: Some("New"),
                path: "/tmp/new",
                source: "user",
                enabled: true,
            })
            .await
            .unwrap();

        assert_eq!(restored.id, created.id);
        assert_eq!(restored.description.as_deref(), Some("New"));
        assert_eq!(restored.path, "/tmp/new");
        assert_eq!(restored.deleted_at, None);
        assert!(repo.find_by_name("sample").await.unwrap().is_some());
    }

    #[tokio::test]
    async fn list_filters_soft_deleted_skills() {
        let (repo, _db) = setup().await;

        repo.upsert(UpsertSkillParams {
            name: "active",
            description: None,
            path: "/tmp/active",
            source: "user",
            enabled: true,
        })
        .await
        .unwrap();
        repo.upsert(UpsertSkillParams {
            name: "deleted",
            description: None,
            path: "/tmp/deleted",
            source: "user",
            enabled: true,
        })
        .await
        .unwrap();
        repo.delete_by_name("deleted").await.unwrap();

        let names: Vec<_> = repo.list().await.unwrap().into_iter().map(|row| row.name).collect();
        assert_eq!(names, vec!["active"]);
        assert!(repo.find_by_name_any("deleted").await.unwrap().is_some());
    }

    #[tokio::test]
    async fn import_records_keep_structured_error_details() {
        let (repo, _db) = setup().await;

        let row = repo
            .create_import_record(CreateSkillImportRecordParams {
                operation_id: "import_1",
                source_label: "parent-pack",
                source_path: Some("/tmp/parent-pack"),
                source_name: "beta-skill",
                skill_id: None,
                skill_name: None,
                status: "failed",
                error_code: Some("SKILL_IMPORT_FILE_TOO_LARGE"),
                error_path: Some("assets/movie.mp4"),
                actual_bytes: Some(73_400_320),
                limit_bytes: Some(10_485_760),
                line: None,
                column: None,
            })
            .await
            .unwrap();

        assert_eq!(row.operation_id, "import_1");
        assert_eq!(row.error_path.as_deref(), Some("assets/movie.mp4"));
        assert_eq!(row.actual_bytes, Some(73_400_320));
        assert_eq!(row.limit_bytes, Some(10_485_760));
        let records = repo.list_import_records(10).await.unwrap();
        assert_eq!(records.len(), 1);
    }

    #[tokio::test]
    async fn skill_operations_are_scoped_by_user() {
        let (repo, _db) = setup().await;

        let first = repo
            .upsert_for_user(
                USER_A,
                UpsertSkillParams {
                    name: "shared",
                    description: Some("A"),
                    path: "/tmp/a",
                    source: "user",
                    enabled: true,
                },
            )
            .await
            .unwrap();
        let second = repo
            .upsert_for_user(
                USER_B,
                UpsertSkillParams {
                    name: "shared",
                    description: Some("B"),
                    path: "/tmp/b",
                    source: "user",
                    enabled: true,
                },
            )
            .await
            .unwrap();

        assert_ne!(first.id, second.id);
        assert_eq!(
            repo.find_by_name_for_user(USER_A, "shared")
                .await
                .unwrap()
                .unwrap()
                .path,
            "/tmp/a"
        );
        assert_eq!(
            repo.find_by_name_for_user(USER_B, "shared")
                .await
                .unwrap()
                .unwrap()
                .path,
            "/tmp/b"
        );

        repo.delete_by_name_for_user(USER_A, "shared").await.unwrap();

        assert!(repo.find_by_name_for_user(USER_A, "shared").await.unwrap().is_none());
        assert!(repo.find_by_name_for_user(USER_B, "shared").await.unwrap().is_some());
    }

    #[tokio::test]
    async fn global_builtin_skill_is_visible_to_all_users_and_user_skill_overrides_it() {
        let (repo, _db) = setup().await;

        repo.upsert_global(UpsertSkillParams {
            name: "shared",
            description: Some("Global"),
            path: "/tmp/global",
            source: "builtin",
            enabled: true,
        })
        .await
        .unwrap();

        assert_eq!(
            repo.find_by_name_for_user(USER_B, "shared")
                .await
                .unwrap()
                .unwrap()
                .path,
            "/tmp/global"
        );

        repo.upsert_for_user(
            USER_B,
            UpsertSkillParams {
                name: "shared",
                description: Some("B"),
                path: "/tmp/b",
                source: "user",
                enabled: true,
            },
        )
        .await
        .unwrap();

        assert_eq!(
            repo.find_by_name_for_user(USER_B, "shared")
                .await
                .unwrap()
                .unwrap()
                .path,
            "/tmp/b"
        );
        assert_eq!(
            repo.find_by_name_for_user(USER_A, "shared")
                .await
                .unwrap()
                .unwrap()
                .path,
            "/tmp/global"
        );
    }

    #[tokio::test]
    async fn import_records_are_scoped_by_user() {
        let (repo, _db) = setup().await;

        for user_id in [USER_A, USER_B] {
            repo.create_import_record_for_user(
                user_id,
                CreateSkillImportRecordParams {
                    operation_id: user_id,
                    source_label: "pack",
                    source_path: None,
                    source_name: "skill",
                    skill_id: None,
                    skill_name: None,
                    status: "imported",
                    error_code: None,
                    error_path: None,
                    actual_bytes: None,
                    limit_bytes: None,
                    line: None,
                    column: None,
                },
            )
            .await
            .unwrap();
        }

        let a_records = repo.list_import_records_for_user(USER_A, 10).await.unwrap();
        let b_records = repo.list_import_records_for_user(USER_B, 10).await.unwrap();
        assert_eq!(a_records.len(), 1);
        assert_eq!(a_records[0].operation_id, USER_A);
        assert_eq!(b_records.len(), 1);
        assert_eq!(b_records[0].operation_id, USER_B);
    }
}
