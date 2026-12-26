# BAV key server — Cloudflare Worker

Worker adaptation of `../bav-key-server.mjs`. Same endpoints and shapes the
app calls (`GET /server-key`, `POST /upload|/play|/sample|/stream|/session`,
`GET /media/<hash>[.sample].boltenc`, `GET /cover/<sha256>.<ext>`). D1 holds
track records, wrapped keys, nonces, rate/reservation state, sample
history (54) and watermark traces (70, 1-year, operator-only).
Ciphertext lives in R2 (`MEDIA_R2`, multipart + `.bak`), legacy KV
`MEDIA` fallback, served public through `/media/*` with per-IP egress
cap (52). ML-KEM-768+X25519 wrap, WOTS alignment gate, generic
refusal, artist-side encryption — all preserved; zero added user steps.
The app only needs `KEY_SERVER_URL` set to the Worker origin and
`EXPECTED_SERVER_KEY_FINGERPRINT` pinned.

KV over Pinata/R2: no second account, JWT, subscription or card;
mediaURI is an https URL on the Worker origin (path-bound exactly as the
Node server bound it). Ciphertext is useless without the key. Trade-offs
vs R2: 1 GB total free storage (not 10 GB), 25 MiB value cap (hence
chunking), daily read/write quotas, and eventual consistency (a fresh
upload can take up to ~60s to read back everywhere; reads fail closed).

## Files
- `worker.mjs` — source (imports @noble/*; wrangler bundles it)
- `worker.bundled.mjs` — pre-bundled single file for dashboard paste
- `schema.sql` — D1 schema
- `wrangler.toml` — bindings/vars (registry `0x1Fe1…9dfd` pre-filled)
- `keygen.mjs` — offline server-key generation (run once)
- `test/worker.test.mjs` — full suite, in-memory D1/KV/R2 + mock chain,
  cross-compatibility proven against the Node server both directions

## Deploy — Luna drives the browser console (Mr. Redd only signs in)
1. Mr. Redd signs in at dash.cloudflare.com (Google/GitHub). No card needed
   for Workers/D1/KV free tiers. Do NOT enable R2 (subscription prompt).
2. Upload `cloudflare/` to the boltedaudio GitHub repo (file list below),
   then Workers & Pages → `bav-key-server` → Settings → Build → connect
   the repo (Workers Git integration / Workers Builds): root directory
   `cloudflare`, build command `npm install`, deploy command
   `npx wrangler deploy`. Dashboard paste of the ~197 KB bundle is not
   the path; Git integration bundles `worker.mjs` from source.
   (`worker.bundled.mjs` remains as a fallback artifact.)
3. Storage & Databases → D1 → database `bav-key-server` (already created,
   id in wrangler.toml) → Console → paste `schema.sql` → Execute (done).
4. Storage & Databases → KV → Create namespace `bav-media`; paste its id
   into `wrangler.toml` (`REPLACE_WITH_KV_NAMESPACE_ID`) and commit, or
   attach manually in step 5.
5. Worker → Settings → Bindings: D1 binding `DB` → `bav-key-server`;
   KV binding `MEDIA` → `bav-media` namespace.
6. Worker → Settings → Variables and Secrets:
   - Plaintext vars: `RPC_URL`, `BAV_ADDRESS`, `ENTRY_TRACK_ID`,
     `ENTRY_CREATOR_WALLET` (values in wrangler.toml). Entry gate:
     `ENTRY_TRACK_ID="0"` = not yet activated; after the 45-minute entry
     work ($0.45/copy) is registered and first key copies minted from the
     creator wallet, set it to that track ID and redeploy. Member
     play/upload then require owning a key copy + aligned WOTS line,
     checked fresh every request; creator wallet is the sole bypass;
     samples/storefront stay open; dbprecept.us is never gated.
   - Secrets: `SERVER_KEY_JSON` (from keygen, below), `SESSION_SECRET`
     (random 32+ bytes hex).
7. Visit `https://bav-key-server.<account>.workers.dev/server-key` — must
   return the ML-KEM algorithm, 1216-byte public key, fingerprint matching
   keygen output. Any 400 here = missing secret/binding; fail-closed by
   design.
8. Wire the app: set `KEY_SERVER_URL` to the Worker origin and pin
   `EXPECTED_SERVER_KEY_FINGERPRINT`; re-upload app; full review first.

## Deploy — wrangler alternative (terminal)
```
cd cloudflare && npm install
npx wrangler d1 create bav-key-server      # paste database_id into wrangler.toml
npx wrangler d1 execute bav-key-server --remote --file schema.sql
npx wrangler kv namespace create bav-media  # paste id into wrangler.toml
npm run keygen > server-key.json           # fingerprint prints to stderr
npx wrangler secret put SERVER_KEY_JSON < server-key.json
npx wrangler secret put SESSION_SECRET
npx wrangler deploy
```

## Server key custody
Generate once, offline. Back `SERVER_KEY_JSON` up offline like money:
losing it orphans every wrapped key; rotating it does the same. The Worker
never generates a key and fails closed without the secret. Cloudflare is
the infrastructure landlord — wrapped keys (D1), ciphertext (R2, legacy KV fallback) and server
key (secrets) are separated so no single store decrypts anything, but the
operator account controls all three. Strong password + 2FA on Cloudflare
and GitHub. Own box before other artists' masters; migration = same key,
records export from D1, ciphertext objects copy from R2/KV (verify by
manifest sha256, re-store anywhere — mediaURI path is unchanged).

## Restart drill (throwaway track, before any real track)
Workers have no restart to drill; the drill proves persistence across
deploys, which is the Render failure this design replaces:
1. Upload a throwaway track through the app; register it; mint one copy;
   pin; buy from a second wallet; play aligned. Confirm decrypt + hash.
2. Redeploy the Worker (dashboard Deploy again, or `wrangler deploy`).
3. Play again from the buyer wallet — must succeed with no re-upload.
   This proves D1 record + wrapped key and R2/KV ciphertext survived.
4. Negative checks: play without key file (generic refusal), play from
   non-owner wallet (generic refusal), replay the same signed request
   (replayed refusal).
5. Delete the throwaway record/objects only if desired; never delete real
   records — a deleted wrapped key makes sold copies unplayable forever.

## Limits and risks
- Streaming v2 upload: one signed `POST /uploadSession`, then binary
  5 MiB pieces under an HMAC session token (6 h) into R2 multipart
  objects (primary + `.bak` double-back). Master cap 2 GB
  (`MAX_UPLOAD_BYTES=2000000000`), sample cap 100 MB, cover cap 5 MB
  stored (20 MB pick limit, downscaled in app). No per-piece signatures.
- Playback (ruling 13): `/play`/`/sample` issue bound stream
  sessions only — never the raw track key. `POST /stream` decrypts
  piece by piece server-side, verifies the plaintext hash before
  emitting, embeds the per-session watermark, and streams segments.
  `GET /media/*` serves public ciphertext (52: useless without the
  server-held key, per-IP egress cap, immutable cache). Sample locks
  at registration (54); watermark trace 1-year operator-only (70).
  Legacy v1/KV ciphertext stays readable through the same stream
  route (server v1 cap 256 MB).
- R2 bucket `bav-media-r2` (binding `MEDIA_R2`); KV `MEDIA` stays
  attached as legacy fallback — do not detach it, existing ciphertext
  and covers live there. R2 free tier 10 GB-month Standard; a 1.55 GB
  video double-backed is ~3.1 GB. No storage limit and no storage-payment gate (rulings 27-revised/39B);
  per-wallet rate limits remain, storage_ledger is bookkeeping only.
- Free Workers: 100k requests/day. A 296-piece upload is ~300 requests.
- Public RPC (`polygon-bor-rpc.publicnode.com`) is rate-limited; swap
  `RPC_URL` if throttled. Chain reads fail closed (generic refusal).
- D1 free: 5 GB, generous row reads/writes for this workload; records are
  ~2–4 KB/track.
- Expired nonces/rate events are pruned opportunistically in-Worker.
- Per-wallet rate limits are enforced in-Worker (RATE_* vars); WAF rules
  remain optional defense-in-depth before public launch.

## GitHub upload file list (for Workers Git integration)
Upload these paths into `web3from2distribution-source/boltedaudio`,
preserving the `cloudflare/` prefix:
- `cloudflare/worker.mjs` (source; wrangler bundles @noble deps)
- `cloudflare/worker.bundled.mjs` (fallback artifact, not required by Git build)
- `cloudflare/wrangler.toml` (KV namespace id filled in before deploy)
- `cloudflare/package.json`
- `cloudflare/schema.sql`
- `cloudflare/keygen.mjs`
- `cloudflare/README.md`
- `cloudflare/test/worker.test.mjs`
Never upload: `server-key.json`, `.env*`, `.wrangler/`, `node_modules/`.
Worker secrets (`SERVER_KEY_JSON`, `SESSION_SECRET`) are set in the
Cloudflare dashboard / wrangler secret only — never in Git.
