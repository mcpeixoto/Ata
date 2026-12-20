-- Times are epoch milliseconds. No email address, code or token is stored in the clear.

CREATE TABLE users (
  id                TEXT PRIMARY KEY,               -- 'u_' + 22 base62; never contains ':'
  apple_sub         TEXT UNIQUE,
  email_hash        TEXT UNIQUE,                    -- hex SHA-256 of the lowercased, trimmed email
  email_hint_enc    TEXT,                           -- 'm***@example.com', AES-GCM(DATA_KEY), base64
  apple_refresh_enc TEXT,                           -- AES-GCM(DATA_KEY), base64; only used to revoke
  apple_client_id   TEXT,
  shard             INTEGER NOT NULL DEFAULT 0,
  bytes_used        INTEGER NOT NULL DEFAULT 0,
  meeting_count     INTEGER NOT NULL DEFAULT 0,
  purge_after       INTEGER,                        -- when the oldest tombstone is due to go
  created_at        INTEGER NOT NULL
);
CREATE INDEX users_purge ON users (purge_after) WHERE purge_after IS NOT NULL;

CREATE TABLE devices (
  id           TEXT PRIMARY KEY,
  user_id      TEXT NOT NULL REFERENCES users (id),
  token_hash   TEXT NOT NULL UNIQUE,                -- hex SHA-256 of the bearer token
  name         TEXT NOT NULL,
  platform     TEXT NOT NULL CHECK (platform IN ('mac', 'ios')),
  created_at   INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL
);
CREATE INDEX devices_user ON devices (user_id);
CREATE INDEX devices_last_used ON devices (last_used_at);

CREATE TABLE email_codes (
  email_hash   TEXT PRIMARY KEY,
  code_hmac    TEXT NOT NULL,
  expires_at   INTEGER NOT NULL,
  attempts     INTEGER NOT NULL DEFAULT 0,
  sent_count   INTEGER NOT NULL DEFAULT 1,          -- in the 15-minute window
  window_start INTEGER NOT NULL,
  day_count    INTEGER NOT NULL DEFAULT 1,          -- in the 24-hour window
  day_start    INTEGER NOT NULL
);

-- The browser side of connecting an AI app.
CREATE TABLE web_sessions (
  token_hash TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL REFERENCES users (id),
  expires_at INTEGER NOT NULL
);
CREATE INDEX web_sessions_user ON web_sessions (user_id);
CREATE TABLE web_flows (
  state_hash TEXT PRIMARY KEY,
  nonce      TEXT NOT NULL,
  return_to  TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);

-- An Apple identity token signs someone in once.
CREATE TABLE apple_token_uses (
  token_hash TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL
);

-- A deleted meeting keeps its row, emptied, so the person's other devices learn of it.
-- The references to users make a write that races an account deletion fail.
CREATE TABLE meetings (
  user_id        TEXT NOT NULL REFERENCES users (id),
  id             TEXT NOT NULL,
  schema_version INTEGER NOT NULL,
  title          TEXT NOT NULL,
  started_at     INTEGER NOT NULL,
  started_local  TEXT NOT NULL,
  duration_s     REAL,
  app            TEXT,
  category       TEXT,
  participants   TEXT NOT NULL,                     -- JSON array of names
  has_transcript INTEGER NOT NULL,
  has_summary    INTEGER NOT NULL,
  updated_at     INTEGER NOT NULL,                  -- client clock
  received_at    INTEGER NOT NULL,                  -- server clock, strictly increasing per user; sync cursor
  write_id       TEXT NOT NULL,                     -- new on every write; ties a batch together
  bytes          INTEGER NOT NULL,
  deleted_at     INTEGER,                           -- client clock
  PRIMARY KEY (user_id, id)
);
CREATE INDEX meetings_user_started ON meetings (user_id, started_at DESC);
CREATE INDEX meetings_user_received ON meetings (user_id, received_at, id);

-- The text and its searchable copy are apart because a D1 row holds at most 2 MB.
CREATE TABLE meeting_text (
  user_id    TEXT NOT NULL REFERENCES users (id),
  id         TEXT NOT NULL,
  summary    TEXT NOT NULL,
  notes      TEXT NOT NULL,
  moments    TEXT NOT NULL,                         -- JSON array
  transcript TEXT NOT NULL,                         -- JSON array
  PRIMARY KEY (user_id, id)
);
CREATE TABLE meeting_search (
  user_id TEXT NOT NULL REFERENCES users (id),
  id      TEXT NOT NULL,
  folded  TEXT NOT NULL,                            -- src/fold.ts
  PRIMARY KEY (user_id, id)
);

CREATE TABLE people (
  user_id         TEXT NOT NULL REFERENCES users (id),
  position        INTEGER NOT NULL,
  name            TEXT NOT NULL,
  meetings        INTEGER NOT NULL,
  last_seen_local TEXT NOT NULL,
  PRIMARY KEY (user_id, position)
);
