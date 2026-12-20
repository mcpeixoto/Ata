-- Sign-in codes, reworked before 5.0. Asking again no longer kills a code already sent, the
-- daily cap is per address and requester, and wrong codes are counted over a week.
-- The old table only ever held codes that live ten minutes, so nothing of value is dropped.
DROP TABLE email_codes;

-- Live codes: at most two per address, the two newest.
CREATE TABLE email_codes (
  email_hash TEXT NOT NULL,
  code_hmac  TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  attempts   INTEGER NOT NULL DEFAULT 0,          -- wrong tries while this code was live
  created_at INTEGER NOT NULL,
  PRIMARY KEY (email_hash, code_hmac)
);
CREATE INDEX email_codes_expiry ON email_codes (expires_at);

-- Per address: codes sent in the 15-minute window, and wrong codes in the week.
CREATE TABLE email_limits (
  email_hash   TEXT PRIMARY KEY,
  sent_count   INTEGER NOT NULL DEFAULT 0,
  window_start INTEGER NOT NULL DEFAULT 0,
  failed_count INTEGER NOT NULL DEFAULT 0,
  failed_start INTEGER NOT NULL DEFAULT 0,
  locked_until INTEGER NOT NULL DEFAULT 0         -- no new codes before this
);

-- Per address and requester, so that asking for someone else's codes only uses up your own day.
CREATE TABLE email_sends (
  email_hash TEXT NOT NULL,
  ip_hash    TEXT NOT NULL,                       -- HMAC(CODE_PEPPER) of the IP, never the IP
  day_count  INTEGER NOT NULL,
  day_start  INTEGER NOT NULL,
  PRIMARY KEY (email_hash, ip_hash)
);

-- Codes the mail relay did not take, by UTC day. No address.
CREATE TABLE email_failures (
  day   TEXT PRIMARY KEY,                         -- 'YYYY-MM-DD'
  count INTEGER NOT NULL
);
