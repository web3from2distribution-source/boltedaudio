# Issue 6 — Node key-server parity vs Worker (Worker is canonical)

## Current state (public docs)
Worker = v2 server (upload session/chunks, R2 multipart, `.boltenc` v2).
Node `bav-key-server.mjs` = v1 only. Any artist/fan routed to Node gets
different format, caps, and failure modes. Parity means Node implements
the same canonical spec (src/shared/canonical.ts) or is explicitly
retired — DECISION: bring Node to parity (reference in
src/node/key-server-parity.mjs) vs declare Worker-only and delete Node
path. Silent divergence is the bug; either resolution fixes it.

## Parity contract (byte-identical, both servers)
- **Canonical messages:** exact strings in canonical.ts `msg.*`
  (upload-session / play / sample), lowercase wallet/contentHash,
  newline-joined, version-tagged. Golden vectors in sim.
- **Signature window:** accept if `|now - issued| <= 300 s` and
  `now <= exp`, skew allowance 60 s, same on both. Expired =
  `SIG_EXPIRED`, bad recovery = `BAD_SIG`, generic to caller.
- **Nonce retention:** single-use nonce store, TTL 420 s
  (window+skew+margin), persisted across restart (Node: file/D1/SQLite;
  Worker: D1/DO — KV TTL acceptable only if replay check is
  read-your-write safe for the same nonce; DECISION). Replay inside
  retention = `NONCE_REPLAY` on both. Nonce recorded only after sig
  verifies (else attackers burn victim nonces).
- **Sessions:** same HMAC claims `{scope,wallet,id,exp,jti}`, same TTLs
  (play/sample 600 s, upload 7200 s), same scope checks
  (`SESSION_SCOPE`), same expiry error. Session secret handling: env
  only, never logged; per-boot random = sessions die on restart, stated.
- **Commit idempotency:** same deterministic keys, same state machine
  and status codes (200 alreadyDone / 202 COMMITTING / 409 conflict),
  same heartbeat/status/abort endpoints and shapes (Issues 1–3).
- **R2 / storage rules:** sizing-1 equal parts, partLen validation
  before store (`PART_SIZE`), manifest last, wrapped key only, staging
  prefix, sweep classification (Issue 4). Node without R2: local parts
  directory with identical validation + same inventory records; Node
  with R2: S3 multipart, same rules. Storage backend may differ;
  observable behaviour may not.
- **Caps/format:** same capCheck, totalPieces, header validation,
  `.boltenc` v2 read/write, v1 read-only legacy (player refusal >256 MB
  kept), same error code set (canonical ERR), same generic failure
  surface (no oracle distinguishing which alignment check failed).
- **Alignment gate:** identical order and checks for key release:
  fresh sig + WOTS line vs anchored pattern (zero pattern hard-fails) +
  ownerOf + canPlay + URI/key binding. Standing WOTS unlock preserved;
  no rotation introduced by parity work.

## Parity tests
Golden-vector suite run against both implementations: canonical
strings, header bytes, piece sizing at boundaries, cap edges, sig
window edges (299/300/301 s, skew), nonce replay + retention expiry,
session claim/TTL/scope, commit idempotency transitions, part-size
rejection, error codes. Harness: same request fixtures -> assert same
status + error code + state transition on Worker mock and Node mock
(sim does this against reference logic; real servers need the same
fixtures wired in — INTEGRATE markers). Any intentional difference
must be listed in a divergence table or it is a bug.

## Invariants tested in sim
Every golden vector produces identical accept/reject + error code on
both reference implementations, across seeds and boundary values.
