-- BAV key server D1 schema. Records + wrapped keys persist here (no expiry);
-- ciphertext lives chunked in Workers KV (MEDIA). Wrapped keys are useless without SERVER_KEY_JSON.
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
-- Single-use request nonces (60s freshness window; rows pruned opportunistically
-- by age in ops, replay protection does not depend on pruning).
CREATE TABLE IF NOT EXISTS nonces (
  nonce TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_nonces_expires ON nonces (expires_at);
