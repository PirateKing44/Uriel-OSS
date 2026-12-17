-- Uriel branding: the in-process aionrs agent is shown to users as "Uriel CLI".
-- Only the display name changes; the id, agent_type and logo path stay stable.
-- A name the user has already changed is left alone.
UPDATE agent_metadata
SET name = 'Uriel CLI',
    updated_at = CAST(strftime('%s', 'now') AS INTEGER) * 1000
WHERE agent_type = 'aionrs'
  AND agent_source = 'internal'
  AND name = 'Aion CLI';
