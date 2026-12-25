# Issue 3 — Cross-refresh resume, safely

## Failure
Refresh/crash mid-upload loses in-memory session token, track key, and
piece progress; user restarts from zero or, worse, re-encrypts with a
new key over half-uploaded pieces. Persisting raw keys to storage would
fix resume by breaking custody — not acceptable.

## What is persisted (IndexedDB, per uploadId) — and what never is
Persisted: uploadId, wallet, role, contentHash, plainBytes, totalPieces,
file fingerprint `{name,size,lastModified}`, piece bitmap (client view),
state, expiry, server-wrapped track key (already ciphertext to the
server public key — safe at rest), and two locally-wrapped secrets:
- **Session token**, AES-256-GCM encrypted under a non-extractable
  CryptoKey stored as a CryptoKey object in IndexedDB (`extractable:
  false`, usages encrypt/decrypt only), random IV per record.
- **Track key**, wrapped with AES-KW under a second non-extractable
  local KEK, unwrapped on resume with `extractable:false` so the raw
  key exists only as a usable CryptoKey in memory, never as bytes in
  storage. This is what makes mid-upload resume possible at all:
  already-uploaded pieces were encrypted under this key; a new key
  would orphan them.
Never persisted: raw track key bytes, WOTS seed/lines, wallet keys,
passphrases. Honest limit: non-extractable keys stop exfiltration of
key bytes, not same-origin script *using* them while the record lives
(XSS = use, not export). Mitigation is short expiry + deletion, below;
this is stated, not hidden.

## Resume points
- **Before piece 1:** session exists, no pieces. Resume = re-select
  file, verify fingerprint + streaming contentHash, start pieces.
- **Mid-pieces:** server status bitmap is authoritative (client bitmap
  is a hint). Re-select file (browsers cannot retain a File across
  refresh; File System Access handle may be stored where available,
  permission re-requested), verify size + full streaming SHA-256 equals
  contentHash BEFORE sending any piece — wrong file = refuse, offer
  discard. Unwrap track key (non-extractable), encrypt only missing
  pieces. Piece encryption is deterministic given key+baseIV+index
  (nonce = baseIV XOR index, AAD binds header/index/total/final), so a
  re-sent piece is byte-identical; baseIV is in the persisted header
  record, not secret.
- **During commit:** state COMMITTING persisted; on load, poll status
  (Issue 1). COMMITTED -> show result, clean record. Lease-expired ->
  re-POST commit, same idempotency key.
- **After commit, before createTrack:** committed record persisted
  (mediaURI/contentHash); resume goes straight to chain reconciliation
  (Issue 2), no re-upload.

## Expiry and cleanup
Upload session hard expiry 2 h (canonical). Resume record expiry =
min(session expiry, now+2h). On every app load: sweep IndexedDB,
delete expired records including wrapped token/key and local KEKs when
no live record references them. On commit success, abort, or discard:
delete record immediately. Server side: expired session -> EXPIRED,
multipart becomes sweep-eligible (Issue 4). Resume after expiry is a
fresh upload with fresh key — UI must say so plainly, not silently
restart. Wallet change on resume: record is wallet-bound; different
connected wallet -> record hidden/refused, not adopted.

## Invariants tested in sim
Refresh at piece 1 / mid / commit -> resume completes, exactly one
session/commit, re-sent pieces byte-identical, storage snapshot contains
no raw key/token bytes. Expired record -> cleaned, fresh-start path.
Wrong file on resume -> refused before any piece sent.
