# Diff vs prior design
Prior = public boltedaudio docs at commit d095112 (README +
docs/encryption-format.md, read 2026-12-24) + prior rebuild package
(MASTER/TRACE: standing WOTS, fee schedule, contract map). Only
issues 1–6 changed; everything else explicitly unchanged.

## Unchanged (preserved)
- BAV standing WOTS unlock, separate from Stork spend WOTS; per-NFT
  pattern, cleared on transfer, re-anchored by new owner.
- `.boltenc` v2 container, sizing 1 equal parts, 5 MiB pieces, header/
  AAD/nonce rules, wrap v2 (ML-KEM-768+X25519), manifest last, wrapped
  key only, server never sees plaintext, alignment gate for key release,
  session-bound keys in memory only, v1 readable / player refuses >256 MB.
- Contracts, fees, campaigns, quotes, maxTotal, expectedFirstTokenId.
- Same-artist same-contentHash re-upload returns existing record, no
  key rotation (now also covers in-flight session adoption).

## Changed / added
1. Commit: single `POST /upload` -> state machine with deterministic
   idempotency key, atomic claim+lease, 200 alreadyDone / 202 / 409,
   client 30 s timeout + status polling, heartbeat, status + abort
   endpoints with defined semantics. (Prior docs: commit described,
   hang/retry/status behaviour unspecified — UNKNOWN in code.)
2. Duplicate tab: unspecified -> Web Locks leader + lease fallback with
   fencing, server session idempotency unique constraint, pending-tx
   record + server/chain reconciliation before createTrack/mint.
3. Refresh: unspecified -> IndexedDB resume record, wrapped-only
   secrets (non-extractable local keys), server bitmap authoritative,
   file re-verify before pieces, expiry sweep on load.
4. Orphans: unspecified -> staging keys, inventory records, 7-day R2
   lifecycle backstop, hourly sweep with classification + dry-run +
   report, triple committed-protection.
5. Cap/playback: "2 GB / 100 MB" -> pinned 2 GiB / 100 MiB plaintext,
   triple enforcement, exact overhead (410 pieces, 6,624 B), honest
   Blob-spool bounds, SW range-decrypt plan >512 MiB, MP4 faststart
   warning, hash-before-play spec conflict named with options.
6. Node parity: v1-only Node vs v2 Worker -> canonical shared spec,
   identical messages/window/nonce retention/sessions/commit/R2 rules/
   errors, golden-vector parity tests; or explicitly retire Node.

## New infrastructure implied (decisions, not done)
D1 (or Durable Objects) for atomic claims/inventory/nonces; R2 S3-API
credentials for multipart listing + server-side copy; Worker Cron
Trigger for sweep; Service Worker for large-file playback. None
deployed or configured by this package.
