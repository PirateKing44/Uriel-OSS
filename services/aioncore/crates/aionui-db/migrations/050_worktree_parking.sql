-- A clean worktree whose conversation is archived or deleted is parked: its
-- folder is removed while its branch and this ledger row are kept, so it can be
-- rebuilt at the same path. SQLite cannot alter a CHECK constraint in place.
ALTER TABLE worktree_records RENAME TO worktree_records_before_parking;

CREATE TABLE worktree_records (
    conversation_id TEXT NOT NULL,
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
    state TEXT NOT NULL CHECK(state IN ('allocating','ready','missing','mismatch','orphaned','error','parked')),
    head_commit TEXT,
    dirty INTEGER NOT NULL DEFAULT 0,
    conflicted INTEGER NOT NULL DEFAULT 0,
    error_code TEXT,
    checked_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY(conversation_id, repository_root),
    UNIQUE(repository_root, branch_name)
);

INSERT INTO worktree_records (
    conversation_id,user_id,project_id,repository_root,worktree_path,worktree_name,
    branch_name,base_ref,base_commit,team_id,agent_id,agent_name,agent_role,state,
    head_commit,dirty,conflicted,error_code,checked_at,created_at,updated_at
)
SELECT
    conversation_id,user_id,project_id,repository_root,worktree_path,worktree_name,
    branch_name,base_ref,base_commit,team_id,agent_id,agent_name,agent_role,state,
    head_commit,dirty,conflicted,error_code,checked_at,created_at,updated_at
FROM worktree_records_before_parking;

DROP TABLE worktree_records_before_parking;

CREATE INDEX idx_worktree_owner_project ON worktree_records(user_id, project_id);
CREATE INDEX idx_worktree_team ON worktree_records(user_id, team_id);
CREATE INDEX idx_worktree_conversation ON worktree_records(user_id, conversation_id);
