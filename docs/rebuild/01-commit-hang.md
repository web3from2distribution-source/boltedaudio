# Issue 1 — Finishing-upload commit hang

## Failure
All pieces uploaded; UI sits on "finishing upload". Causes that fit:
commit request (`POST /upload`) hangs or its response is lost after the
server completed the multipart; client has no timeout, no status query,
no safe retry — retrying risks a second commit/key rotation, not
retrying strands a finished upload. UNKNOWN from public docs: whether
current client/server already have any of this.

## Design: commit is a state machine, never a single request
Session states (server record, one per uploadId):
`OPEN -> UPLOADING -> COMMITTING -> COMMITTED`
side exits: `FAILED_RETRYABLE`, `ABORTED`, `EXPIRED`.
`COMMITTED` and `ABORTED` are terminal. Manifest written last (existing
rule kept) and only inside the COMMITTING claim.

1. **Idempotent commit.** Client sends `Idempotency-Key =
   commitIdem(wallet, role, contentHash, ciphertextHash, totalPieces)`
   (shared/canonical.ts) — deterministic, so every retry/tab/refresh
   presents the same key. Server stores it on the session record.
   - state COMMITTED + same key -> `200 {alreadyDone:true, mediaURI,
     sampleURI, contentHash}` — the exact original result, no re-complete,
     no key rotation (preserves existing same-artist re-upload rule).
   - state COMMITTING + same key -> `202 {state:"COMMITTING"}`.
   - state COMMITTING + different key -> `409 COMMITTING` (someone else's
     commit of different bytes; never merge).
   - state OPEN/UPLOADING, all parts present -> claim: conditional
     transition to COMMITTING with `commitLeaseUntil = now+120s`, then
     complete primary multipart, complete `.bak`, verify size+header,
     write wrapped key, write manifest last, transition COMMITTED.
   - Claim must be atomic: Durable Object per uploadId or D1
     `UPDATE ... WHERE state IN ('OPEN','UPLOADING')` rowcount check.
     KV alone is eventually consistent and is NOT a lock — do not claim
     via KV read-then-write. DECISION NEEDED: DO vs D1 (D1 simpler,
     DO stronger per-upload serialization).
2. **Timeout != failure.** Client commit fetch uses AbortController,
   30 s. On timeout/network error the client does NOT re-upload pieces
   and does NOT start a new session: it polls status (below) with
   backoff 2 s -> 15 s + jitter, up to session expiry. Only if status
   says FAILED_RETRYABLE, or COMMITTING lease expired with no manifest,
   does it re-POST commit with the same idempotency key.
3. **Stale-claim takeover.** If COMMITTING and `now > commitLeaseUntil`:
   server first checks reality — manifest exists? object head size ==
   containerBytes? If yes, finish bookkeeping -> COMMITTED (the hang was
   after completion). If no manifest and multipart still open, re-run
   complete under a fresh lease. If multipart already completed but no
   manifest, verify header/size from object head + first range read,
   then write manifest. Never abort a multipart in COMMITTING.
4. **Heartbeat.** Client `POST /uploadHeartbeat` every 15 s while
   uploading/committing (session token auth). Server sets `lastSeenAt`.
   Purpose: distinguish live-but-slow from abandoned (Issue 4 sweep uses
   it), and let status report `stalled:true` when now-lastSeen > 60 s.
   Heartbeat never extends session expiry beyond its hard cap.
5. **Status endpoint.** `GET /uploadStatus?uploadId=` (session token,
   scope-checked): `{state, piecesReceived, totalPieces, missing:[...]
   (capped list / bitmap b64), lastSeenAt, stalled, committed?{mediaURI,
   contentHash, alreadyDone}}`. This is the single recovery query used
   by timeout path, second tab (Issue 2), and refresh resume (Issue 3).
6. **Abort.** `POST /uploadAbort` (session token): if COMMITTED ->
   `200 {alreadyDone:true}` and deletes nothing. If COMMITTING within
   lease -> `409 COMMITTING` (wait/poll; aborting mid-complete is how
   orphans and half-objects happen). Else mark ABORTED, abort primary +
   `.bak` multiparts, delete staging pieces. Abort is idempotent.
7. **Retry budget.** Client: commit attempts unbounded while status is
   COMMITTING/FAILED_RETRYABLE and session unexpired, but spaced by
   backoff; piece uploads retry per-piece (idempotent part PUT, same
   part number + same bytes; server verifies partLen before storing).
   UI copy must say which state it is in: "finishing — server is
   completing the file, safe to wait / refresh", never a bare spinner.

## Invariants tested in sim
Response lost after server commit -> poll -> alreadyDone, exactly one
multipart-complete, one manifest, key unchanged. Hang before complete
-> lease expiry -> takeover -> one commit. Abort racing commit ->
either COMMITTED (abort no-op) or ABORTED (commit rejected), never both,
never a deleted committed object.
