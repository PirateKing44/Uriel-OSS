-- Diagnostic snapshots must outlive their conversation/project. They are not
-- ownership claims and never authorize filesystem access or integration.
CREATE TABLE IF NOT EXISTS worktree_recovery_issues (
    user_id TEXT NOT NULL,
    conversation_id TEXT NOT NULL,
    project_id TEXT,
    agent_name TEXT,
    reported_path TEXT,
    error_code TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    checked_at INTEGER NOT NULL,
    resolved_at INTEGER,
    PRIMARY KEY (user_id, conversation_id)
);
CREATE INDEX IF NOT EXISTS idx_worktree_recovery_issues_owner
    ON worktree_recovery_issues(user_id, resolved_at);
