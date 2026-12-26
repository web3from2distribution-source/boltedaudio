-- BAV key server D1 schema. Records + wrapped keys persist here (no expiry);
-- ciphertext lives chunked in Workers KV (MEDIA). Wrapped keys are useless without SERVER_KEY_JSON.
-- Wallet auth is EIP-712 only (ruling 26A): domain BoltedAudio/2/137/
-- registry, BAVAction{wallet,action,id,payloadHash,timestamp,nonce};
-- legacy plain BAV/BAV2 messages are rejected. Every upload chunk and
-- commit carries a fresh signature (28A). The Worker also creates these
-- tables IF NOT EXISTS at runtime, so this file is the reference copy.
CREATE TABLE IF NOT EXISTS records (
  content_hash TEXT PRIMARY KEY,
  artist TEXT NOT NULL,
  media_uri TEXT NOT NULL,
  ciphertext_hash TEXT NOT NULL,
  key_hash TEXT NOT NULL,
  wrapped_key TEXT NOT NULL,
  sample_uri TEXT,
  sample_hash TEXT,
  sample_ciphertext_hash TEXT,
  sample_key_hash TEXT,
  sample_wrapped_key TEXT,
  created_at TEXT NOT NULL
);
-- Single-use request nonces, namespaced wallet:action:nonce (5-minute
-- freshness window; sponsor-gas one-time tokens also land here as
-- sponsor:<jti>). Rows pruned opportunistically by age in ops, replay
-- protection does not depend on pruning.
CREATE TABLE IF NOT EXISTS nonces (
  nonce TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_nonces_expires ON nonces (expires_at);

-- Storage bookkeeping only (rulings 27-revised/39B: no storage limit,
-- no storage-payment gate; per-wallet rate limits remain). bytes_stored
-- is logical ciphertext bytes; credit_usdc is legacy bookkeeping.
CREATE TABLE IF NOT EXISTS storage_ledger (
  wallet TEXT PRIMARY KEY, bytes_stored INTEGER NOT NULL DEFAULT 0,
  credit_usdc INTEGER NOT NULL DEFAULT 0, last_charged INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS storage_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT, wallet TEXT NOT NULL, kind TEXT NOT NULL,
  bytes INTEGER NOT NULL DEFAULT 0, usdc INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);

-- Per-wallet rate caps (signed / upload-session / chunk / commit /
-- cover / sponsor events, 1-hour sliding window).
CREATE TABLE IF NOT EXISTS bav_rate_events (
  token TEXT PRIMARY KEY, wallet TEXT NOT NULL, kind TEXT NOT NULL,
  created_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_bav_rate
  ON bav_rate_events (wallet, kind, created_at);

-- First-writer contentHash reservation, bound to one wallet.
-- state: reserved -> committing (one commit claim) -> row deleted on
-- commit; expiry lets a dead reservation be taken over.
CREATE TABLE IF NOT EXISTS bav_reservations (
  content_hash TEXT NOT NULL, role TEXT NOT NULL,
  wallet TEXT NOT NULL, plain_bytes INTEGER NOT NULL DEFAULT 0,
  sample_hash TEXT, state TEXT NOT NULL DEFAULT 'reserved',
  commit_token TEXT, expires_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (content_hash, role));

-- 54: pre-registration sample fixes (sample locks at registration).
CREATE TABLE IF NOT EXISTS bav_sample_history (
  id INTEGER PRIMARY KEY AUTOINCREMENT, content_hash TEXT NOT NULL,
  old_sample_hash TEXT, new_sample_hash TEXT NOT NULL,
  artist TEXT NOT NULL, created_at INTEGER NOT NULL);
-- 70: watermark trace only, 1-year retention, operator query only.
CREATE TABLE IF NOT EXISTS bav_watermark_traces (
  watermark_id TEXT PRIMARY KEY, wallet TEXT NOT NULL,
  content_hash TEXT NOT NULL, sample INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_bav_wm_expires
  ON bav_watermark_traces (expires_at);
