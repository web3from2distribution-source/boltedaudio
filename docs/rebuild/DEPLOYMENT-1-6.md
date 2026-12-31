# Deployment directions (owner executes later — nothing done here)
No deploy/migration/repo edit/tx was performed for this package. Order
matters: server first (backward-compatible), then app, then sweep
dry-run, then enforcement. Test on testnet/staging bucket first.

## GitHub (repo owner, browser)
1. Branch from main; add canonical constants module; port reference
   sections from src/ into app/index.html, cloudflare Worker, and
   bav-key-server.mjs at the INTEGRATE markers. Do not paste secrets.
2. Add parity golden-vector tests + sim fixtures to test/; CI must run
   Hardhat suite, key-server tests, and parity suite before merge.
3. PR description lists decisions taken (DIFF.md "new infrastructure").

## Cloudflare console (Worker/R2/D1)
1. D1: create database, apply schema for bav_sessions (unique
   (wallet,idempotency_key)), inventory, nonces. Bind as DB to Worker.
   (Alternative: Durable Objects — pick one, docs/01.)
2. R2 bucket: confirm multipart enabled; add lifecycle rule on
   `staging/` prefix: abort incomplete multipart uploads after 7 days.
   Screenshot/record the rule scope before saving.
3. R2 API token (S3 credentials) scoped to this bucket only, for
   ListMultipartUploads + CopyObject; store as Worker secrets via
   console/wrangler secret — never in repo, never in chat.
4. Worker: deploy with new endpoints (/uploadStatus, /uploadHeartbeat,
   /uploadAbort, idempotency handling) while old app still works;
   verify /server-key fingerprint unchanged (key rotation would orphan
   wrapped keys — do not rotate).
5. Cron Trigger: hourly sweep, DRY-RUN first; read reports for at
   least several runs; only then enable abort actions.
6. Logs: confirm no session tokens/keys in Worker logs.

## Browser app / MetaMask (artist-side verification)
1. Hard-refresh app; connect MetaMask, Polygon (137) enforced.
2. Upload a small test master: watch states OPEN->UPLOADING->
   COMMITTING->COMMITTED; kill network during commit, confirm polling
   + alreadyDone, no re-upload.
3. Open same upload in second tab: follower read-only message, no
   duplicate session/mint buttons.
4. Refresh mid-upload: resume prompt, re-select file, only missing
   pieces send. Refresh during commit: status recovery.
5. createTrack/mint once; second tab/refresh shows adopted trackId,
   no second MetaMask prompt for same intent. Check USDC/POL lines
   unchanged (fees untouched by this work).
6. Playback: small file Blob path; large test file (>512 MiB) SW range
   path if implemented; seek test; lock clears key/cache.

## Remix (only if contracts ever change — they do not here)
Issues 1–6 need NO contract change and NO redeploy. If a future change
does: use repo deploy/ flattened files, solc 0.8.24/cancun/viaIR/
optimizer 200, deploy registry -> campaigns -> set-once router,
read-back checks, PolygonScan verification — per repo
deploy/V1-LEGACY-DEPLOYMENT-DIRECTIONS-DO-NOT-USE.md. Do not redeploy for this package.

## Rollback
App: revert static file. Worker: previous version (sessions in D1 are
additive; old Worker ignores new tables). Sweep: disable Cron Trigger.
Lifecycle rule: remove rule. Committed objects/manifests untouched by
every step above.
