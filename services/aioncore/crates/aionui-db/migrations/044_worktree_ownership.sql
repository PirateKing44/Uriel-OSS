-- No cascading foreign keys: an orphaned conversation/project must not erase
-- the only ownership record of valuable, potentially unmerged Git work.
CREATE TABLE IF NOT EXISTS worktree_records (
    conversation_id TEXT PRIMARY KEY NOT NULL,
    user_id TEXT NOT NULL,
    project_id TEXT NOT NULL,
    repository_root TEXT NOT NULL,
    worktree_path TEXT NOT NULL UNIQUE,
    worktree_name TEXT NOT NULL,
    branch_name TEXT NOT NULL,
    base_ref TEXT NOT NULL,
    base_commit TEXT NOT NULL,
    team_id TEXT,
    agent_id TEXT,
    agent_name TEXT,
    agent_role TEXT,
    state TEXT NOT NULL CHECK(state IN ('allocating','ready','missing','mismatch','orphaned','error')),
    head_commit TEXT,
    dirty INTEGER NOT NULL DEFAULT 0,
    conflicted INTEGER NOT NULL DEFAULT 0,
    error_code TEXT,
    checked_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    UNIQUE(repository_root, branch_name)
);
CREATE INDEX IF NOT EXISTS idx_worktree_owner_project ON worktree_records(user_id, project_id);
CREATE INDEX IF NOT EXISTS idx_worktree_team ON worktree_records(user_id, team_id);
