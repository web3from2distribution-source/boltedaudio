# Plain summary — BAV issues 1–6
1. Finishing-upload hang: commit becomes a tracked state machine.
   Retrying is safe (same idempotency key, alreadyDone answer), the
   app polls status instead of spinning, heartbeat shows live vs
   stalled, abort can never delete a committed file.
2. Duplicate tab: one leader tab works, the other watches read-only;
   server adopts duplicate session/commit instead of creating new
   ones; mint/createTrack checks pending tx + server + chain before
   ever sending twice.
3. Refresh: resume from piece 1, mid-upload, or mid-commit. Only
   wrapped secrets are stored (non-extractable local keys); no raw
   track key, token, WOTS, or wallet key in storage. Expired records
   are cleaned on load; wrong file is refused.
4. Orphan R2 parts: staging keys + inventory + 7-day lifecycle
   backstop + hourly sweep that reports first (dry-run), aborts only
   proven orphans, and triple-checks committed protection.
5. 2 GB: pinned to 2 GiB plaintext, enforced client+server+commit,
   exact overhead known (410 pieces). Heap stays piece-sized; Blob
   spool is file-sized and browser-dependent — said plainly. Large
   playback plan: Service Worker range-decrypt with seek, MP4
   faststart warning.
6. Node parity: Worker is canonical; Node implements the identical
   messages, signature window, nonce retention, sessions, commit
   idempotency, storage rules, and errors — proven by golden vectors —
   or Node is explicitly retired. No silent divergence.

Simulations actually run (logs/): JS sim seeds 1,7,42,137,2026 —
35,532 checks pass, 0 fail, x3 identical repeats. Python fuzz same
seeds — 1,600,532 checks pass, 0 fail, x3 identical. Mocks enforce R2
equal-part rule; scenarios cover commit hang (before/after), two tabs,
refresh points, orphan classes, cap boundaries/2 GiB arithmetic,
range-seek, parity vectors. Simulations prove the design logic, not
the real Worker/R2/chain — those were not touched.

## Blockers / decisions for owner
- BLOCKER (integration): reference code must be wired into real
  app/Worker/Node at INTEGRATE markers by repo holder; current
  app/Worker source behaviour beyond public docs is UNKNOWN.
- DECISION: D1 vs Durable Objects for atomic commit claim/inventory.
- DECISION: staging-key + server-side copy vs final-key complete.
- DECISION: R2 S3-API credentials for multipart listing, or
  inventory-only sweep.
- DECISION: 2 GiB vs decimal 2 GB cap (package pins GiB).
- DECISION: streaming hash policy (piece-hash manifest recommended)
  vs Blob-only with lower large-file claim; 512 MiB threshold.
- DECISION: Node to parity vs Worker-only retirement.
- DECISION: trackId reconciliation source (server binding + event
  scan recommended; indexer if volume needs it).
- UNKNOWN: canonical BAV registry / deployment state (prior package);
  unchanged by this work, no contract change needed for 1–6.
