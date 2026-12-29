PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS channels (
  id TEXT PRIMARY KEY,
  write_token_hash TEXT NOT NULL UNIQUE,
  snapshot_json TEXT,
  allows_changes INTEGER,
  updated_at INTEGER,
  created_at INTEGER NOT NULL,
  -- The device applying AI changes now, and until when the others leave them to it.
  ops_device TEXT,
  ops_lease_until INTEGER
);

-- Subscribable calendars (src/calendar.ts), several per channel, each at its own address.
CREATE TABLE IF NOT EXISTS calendars (
  id TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  ics TEXT,
  updated_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_calendars_channel ON calendars(channel_id);

-- Changes AIs ask for, applied by the app (src/operations.ts).
CREATE TABLE IF NOT EXISTS operations (
  id TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  tool TEXT NOT NULL,
  args_json TEXT NOT NULL,
  summary TEXT NOT NULL,
  client_name TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'applied', 'failed')),
  message TEXT,
  created_at INTEGER NOT NULL,
  applied_at INTEGER,
  token_id TEXT
);
CREATE INDEX IF NOT EXISTS idx_operations_channel ON operations(channel_id, status);
CREATE INDEX IF NOT EXISTS idx_operations_channel_created ON operations(channel_id, created_at DESC);

CREATE TABLE IF NOT EXISTS pairing_codes (
  code_hash TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  scope TEXT
);
CREATE INDEX IF NOT EXISTS idx_pairing_codes_channel ON pairing_codes(channel_id);

CREATE TABLE IF NOT EXISTS oauth_clients (
  client_id TEXT PRIMARY KEY,
  client_name TEXT NOT NULL,
  redirect_uris TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  -- Only for clients known by a metadata document: when it was last read.
  fetched_at INTEGER
);

CREATE TABLE IF NOT EXISTS oauth_codes (
  code_hash TEXT PRIMARY KEY,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL REFERENCES oauth_clients(client_id) ON DELETE CASCADE,
  client_name TEXT NOT NULL,
  redirect_uri TEXT NOT NULL,
  code_challenge TEXT NOT NULL,
  scope TEXT NOT NULL DEFAULT 'read',
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS oauth_tokens (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
  client_id TEXT,
  name TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('oauth', 'personal')),
  scope TEXT NOT NULL DEFAULT 'read',
  created_at INTEGER NOT NULL,
  last_used_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_oauth_tokens_channel ON oauth_tokens(channel_id);

CREATE TABLE IF NOT EXISTS rate_limits (
  key TEXT PRIMARY KEY,
  count INTEGER NOT NULL,
  window_start INTEGER NOT NULL
);

-- AIs waiting for the user to approve them in the app (src/links.ts).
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
  created_at INTEGER NOT NULL,
  -- When the page first collected the approval.
  delivered_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_link_requests_expires ON link_requests(expires_at);
