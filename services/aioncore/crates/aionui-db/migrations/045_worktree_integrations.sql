-- Receipts survive conversation/project deletion; they are an audit/recovery
-- journal, never authorization to access a deleted or foreign project.
CREATE TABLE IF NOT EXISTS worktree_integrations (
    integration_id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    project_id TEXT NOT NULL,
    source_conversation_id TEXT NOT NULL,
    target_conversation_id TEXT,
    repository_root TEXT NOT NULL,
    target_path TEXT NOT NULL,
    target_branch_ref TEXT NOT NULL,
    source_head TEXT NOT NULL,
    target_head TEXT NOT NULL,
    result_head TEXT,
    state TEXT NOT NULL CHECK (state IN ('reviewed','prepared','applied','needs_recovery','rejected')),
    error_code TEXT,
    approved_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_worktree_integrations_owner_project
    ON worktree_integrations(user_id,project_id,created_at);
CREATE UNIQUE INDEX IF NOT EXISTS idx_worktree_integration_pending_target
    ON worktree_integrations(repository_root,target_branch_ref)
    WHERE state IN ('prepared','needs_recovery');
