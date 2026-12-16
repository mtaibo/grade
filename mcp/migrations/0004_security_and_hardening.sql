-- Security hardening, per-token scopes, cached allows_changes, and D1 rate limiting (2026-12-16).
ALTER TABLE channels ADD COLUMN allows_changes INTEGER;
UPDATE channels
  SET allows_changes = CASE WHEN json_extract(snapshot_json, '$.allowsChanges') = 0 THEN 0 ELSE 1 END
  WHERE snapshot_json IS NOT NULL;

ALTER TABLE oauth_codes ADD COLUMN scope TEXT NOT NULL DEFAULT 'read';
-- Keep read+write on already-issued tokens so existing clients (Brain, Claude) continue working.
ALTER TABLE oauth_tokens ADD COLUMN scope TEXT NOT NULL DEFAULT 'read write';

CREATE INDEX IF NOT EXISTS idx_operations_channel_created ON operations(channel_id, created_at DESC);

CREATE TABLE IF NOT EXISTS rate_limits (
  key TEXT PRIMARY KEY,
  count INTEGER NOT NULL,
  window_start INTEGER NOT NULL
);
