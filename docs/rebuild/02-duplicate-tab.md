# Issue 2 — Duplicate tab: no duplicate session, commit, or mint

## Failure
Same upload/mint opened in two tabs: two sessions, two multiparts, two
commits, or two `createTrack`/mint transactions (double gas, duplicate
track/copies, mis-anchored WOTS lines). Client-only locks are not
enough; server and chain reconciliation are the backstop.

## Layers, in order
1. **Cross-tab leader lock (client).** Web Locks API:
   `navigator.locks.request("bav-upload:"+contentHash, {ifAvailable:true})`
   held for the whole upload/commit/mint flow. Leader runs; follower tab
   gets `null`, becomes read-only: shows live status (BroadcastChannel
   `bav-upload` messages + status polling), disables create/mint/commit
   buttons, offers "take over" only after leader lock releases (tab
   closed/crashed -> lock auto-releases; follower then resumes via
   Issue 3 state, it does not restart). Fallback where Web Locks is
   unavailable: localStorage lease `{tabId, fencing, heartbeatAt}` with
   5 s heartbeat / 15 s expiry and monotonic fencing token; a tab that
   loses its lease stops before its next piece/commit/tx. Fencing token
   is sent to server; server rejects session writes with a stale fencing
   token for that uploadId.
2. **Server session idempotency.** `POST /uploadSession` requires
   `Idempotency-Key = sessionIdem(wallet, role, contentHash, plainBytes)`.
   Unique constraint on (wallet, idempotencyKey): a second create — any
   tab, any retry — returns the existing session/uploadId and its state
   instead of a new multipart. If that session is COMMITTED, return
   alreadyDone result. If EXPIRED/ABORTED, create fresh only with a new
   explicit user action (new key suffix), never silently.
   Same-artist same-contentHash re-upload returning existing record
   (existing public rule) is preserved and now also covers in-flight.
3. **Commit idempotency** — Issue 1 key; second tab commit = 202 or
   alreadyDone, never a second complete/manifest/key.
4. **Mint / createTrack idempotency (chain reconciliation).** Before
   sending `createTrack` or a mint batch, and before re-sending after
   any uncertainty:
   - Check local pending-tx record (IndexedDB: `{intentKey, txHash,
     kind, contentHash/trackId, qty, expectedFirstTokenId, sentAt}`).
     If present, query receipt: mined -> adopt result; pending -> wait,
     do not resend; dropped/replaced -> reconcile by events, then decide.
   - Query server commit record (`GET /uploadStatus` / committed record
     by contentHash): if a trackId is already bound to this
     contentHash+artist, adopt it, do not createTrack again.
   - Chain query: scan `TrackCreated` (and mint) events for
     artist+contentHash over a bounded range / via indexer if available.
     UNKNOWN: registry may have no contentHash->trackId index; event
     scan bounds and RPC limits are a DECISION (indexer vs bounded scan
     vs server-side binding written after first createTrack receipt —
     recommended: server binding + event scan fallback).
   - Mint batch keeps `expectedFirstTokenId` guard (existing): a
     duplicate batch from a second tab reverts instead of mis-anchoring.
     Single mint: pending-tx record + leader lock; quote/`maxTotal`
     guards unchanged.
   - MetaMask serializes nonces per account, but that prevents nonce
     collision, not duplicate intent — the pending record is the guard.
5. **Second-tab UX.** Follower sees: "This upload is running in another
   tab" + state/pieces/commit status + link to focus/close guidance.
   It must never show a fresh "Create track / Mint" button for the same
   contentHash while leader or pending-tx exists.

## Invariants tested in sim
Two tabs race session create -> one uploadId, one multipart. Race
commit -> one complete. Race mint intent -> one tx sent, second adopts
receipt/trackId. Leader dies -> follower takeover resumes, still one
session/commit/mint.
