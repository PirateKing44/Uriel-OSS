-- Durable creation intent survives a failed provisioner. Never cascade away
-- child identity or worktree ownership when a parent is removed.
CREATE TABLE IF NOT EXISTS subteams (
    child_team_id TEXT PRIMARY KEY NOT NULL,
    parent_team_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    project_id TEXT NOT NULL,
    request_id TEXT NOT NULL,
    name TEXT NOT NULL,
    brief TEXT NOT NULL,
    base_ref TEXT NOT NULL,
    base_commit TEXT NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('provisioning','ready','failed')),
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    UNIQUE(user_id, parent_team_id, request_id),
    CHECK(child_team_id <> parent_team_id)
);
CREATE INDEX IF NOT EXISTS idx_subteams_parent ON subteams(user_id,parent_team_id);
