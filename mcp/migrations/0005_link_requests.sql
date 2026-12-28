-- Linking an AI by approving it in the app, permission chosen with the pairing code, and changes
-- that know which connection asked for them (2026-12-23).
ALTER TABLE pairing_codes ADD COLUMN scope TEXT;
ALTER TABLE operations ADD COLUMN token_id TEXT;
ALTER TABLE oauth_clients ADD COLUMN fetched_at INTEGER;

CREATE TABLE IF NOT EXISTS link_requests (
  id_hash TEXT PRIMARY KEY,
  poll_hash TEXT NOT NULL,
  client_id TEXT NOT NULL REFERENCES oauth_clients(client_id) ON DELETE CASCADE,
  client_name TEXT NOT NULL,
  redirect_uri TEXT NOT NULL,
  code_challenge TEXT NOT NULL,
  state TEXT NOT NULL,
  number INTEGER NOT NULL,
  choices TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'denied')),
  channel_id TEXT REFERENCES channels(id) ON DELETE CASCADE,
  scope TEXT,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_link_requests_expires ON link_requests(expires_at);
