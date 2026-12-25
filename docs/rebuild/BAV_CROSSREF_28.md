# BAV cross-reference — newer code vs layout points 1–28

Date basis: 2026-12-24. Public material only. No deploy, migration, repo edit, post, submission, transaction, keys, or secrets.

## Sources compared

- **Live/public prior:** `https://github.com/web3from2distribution-source/boltedaudio`, main commit `d095112f3f63b6a5068ce219448e578d7a4819d6`, 79 commits, read 2026-12-24. README says test beta v3, 123/123 Hardhat + 37/37 key-server stated, not yet deployed to Polygon mainnet, app contract/campaign addresses zero-address placeholders, minting not publicly live, release 2027-01-15, unaudited. That conflicts with prior explorer evidence of deployed registry/campaign contracts; canonical registry remains unproven.
- **Newer contract package:** `rebuild-package/bav/src/BoltedAudioValueRegistry.sol` (295 lines), `BoltedCommissionCampaigns.sol` (85), `rebuild-package/bav/test/BoltedRebuild.t.sol`, `rebuild-package/docs/TRACE.md`, fee/EVM logs.
- **Newer app/server package:** `bav-1-6/src/**`, `bav-1-6/docs/01..06`, sims/logs. Reference sections with `// INTEGRATE:` markers; not drop-in, not run against real Worker/R2/chain.
- **Prior patches/audit evidence:** 40-audit/Bolted reconciliation, v2 review, 21-step ledger: bulk quote identity break, four registry generations, campaigns address `0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63`, best-evidenced registry `0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd` exact-match spot-check only, canonical not proven.

Verdict meaning: **COMPLIANT** = newer code satisfies point as written; **PARTIAL** = material part present, integration/live/test gap; **NONCOMPLIANT** = newer code absent/contrary; **UNKNOWN** = public evidence does not settle it. A design/sim pass is never called live.

## Counts

- COMPLIANT: 2 (points 2, 9)
- PARTIAL: 20 (1, 3, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16, 17, 18, 21, 23, 24, 25, 26, 28)
- NONCOMPLIANT: 4 (5, 19, 20, 22)
- UNKNOWN: 2 (4, 27)
- Total: 28.

## Point-by-point

### 1. Creator single mint, $0.01 gross and net — PARTIAL
Evidence: rebuild registry `quoteMint` lines 83–90 sets artist amount 0 when minter=artist and treasury=`mintFee*qty`; `mintCopy` lines 139–143; public README mint 1 at $0.25 fan = $0.26, creating copies $0.01/copy. Gap: fee schedule is constructor-parameterized lines 27–34, 76–80, so $0.01 is not hard-coded/proven for a deployment; “gross and net” receipt does not show creator pays $0.01, receives $0, net -$0.01 plus gas. Correction: pin constructor fee schedule in deployment pack or hard-bound mintFee; receipt/UI line gross paid, amount returned, net, gas separate. Test: creator qty1 exact balances/event, zero-price creator mint, wrong-fee deployment rejected/warned.

### 2. Bulk mint breaking, artist and fan quote identity — COMPLIANT
Evidence: `quoteMint` lines 83–90 minter-identity aware; `bulkMint` 134–138, `_mint` 144–167; test lines 33–45; paired 100×$0.25 artist `[0,1000000,1000000]`=$1.00+gas, fan `[25000000,1000000,26000000]`=$26.00+gas. Live/prior deployed quote break remains historical; fan bulk success was quote-only in v2 EVM, artist bulk executed. Correction: none in quote logic; deploy only this generation. Test: fan bulkMint100 success, price-change/maxTotal, zero price, qty 9/10/100/101.

### 3. Quote binding: minter, track, quantity, fees, receipt — PARTIAL
Evidence: quote binds minter/track/qty in view lines 83–104; execution recomputes quote and enforces `maxTotal` lines 153–155, `FeeBreakdown` lines 55–56, 166. Gap: no signed/expiring quote receipt binding fee-schedule version, price, split, chain, registry, deadline; price/fee interpretation can change between quote and execution, maxTotal protects total not split identity. Correction: quote hash/receipt with registry, chainId, minter, track, qty, price, each fee, total, expiry, fee version; execution verifies or UI labels quote non-binding. Test: price change, fee-version change, stale quote, split substitution same total.

### 4. Chargeback after unlock rules — UNKNOWN
Evidence: no chargeback/refund-after-unlock code in newer registry/campaigns/app package; public README payments are USDC transfers and key release alignment, no chargeback rule found. Gap: card/off-chain payment, unlock-then-chargeback, key/session revocation, artist/treasury clawback, buyer remedy all undefined. Correction: decide payment rails; if chargeback possible, escrow/holdback, unlock delay or revocable session/anchor, loss allocation. Test: unlock then chargeback, partial chargeback, repeat download/play, artist already paid.

### 5. Storage prepaid, refund, grace, never-delete — NONCOMPLIANT
Evidence: no storage price/prepay/refund/grace/never-delete in rebuild contracts; bav-1-6 protects committed objects from orphan sweep `src/worker/sweep.ts:6-10`, lifecycle abort staging only. Gap: who pays storage, term, renewal, refund, grace, deletion prohibition, provider exit, committed-media retention proof absent. Correction: storage ledger/escrow or explicit included-forever promise with funding, grace state, never-delete committed manifest/media, export/migration. Test: expiry/grace, refund, sweep cannot delete committed, provider loss/repair.

### 6. Mint no-signature silent failure — PARTIAL
Evidence: mint requires nonzero WOTS hashes lines 150–160, so empty anchor fails loudly; public app presents key file for buy/sell/transfer and alignment states. Gap: rebuild mint/buy/send do not verify a WOTS signature line, only store supplied pkHash; `hearSample` lines 168–179 silently returns for artist/repeat with no event/reason, a silent no-op pattern. Correction: explicit result/error/event for no-signature, wrong line, repeat sample; verify line where layout requires presentation, never silent success. Test: missing/zero/wrong signature, repeat sample, UI error surface.

### 7. Key-file state and wallet mismatch visibility — PARTIAL
Evidence: public README alignment shows matched/missing/extra/pattern-mismatched and Sync/reprint; bav-1-6 resume refuses wrong wallet/expired `src/browser/resume-store.ts:37-42`. Gap: newer package has no key-file manager/state UI; wallet switch during upload/play, stale file, extra lines not implemented/tested there. Correction: persistent alignment panel bound to connected wallet, mismatch reason per token, block actions until sync. Test: switch wallet, stale/extra/missing lines, wrong passphrase, locked file.

### 8. Predicted tokenId WOTS anchor race — PARTIAL
Evidence: bulk `expectedFirstTokenId` lines 134–155 reverts front-run batch; public README same guard. Gap: `mintCopy` lines 139–143 uses current `nextTokenId` with no expected-id parameter, so a front-running mint can make the supplied per-token pattern belong to a different tokenId; slot buy anchors are zeroed, not predicted. Correction: add expectedTokenId to single mint and any anchored buy, or derive anchor after mint in same tx from actual id. Test: front-run single/bulk/slot, anchor pattern verifies for actual token only.

### 9. Standing WOTS versus per-token pattern and re-anchor — COMPLIANT
Evidence: registry header lines 4–8 standing unlock separate from Stork rotation; `tokenWotsPkHash` line 45, transfer zeroes lines 232–236, owner re-anchor lines 240–243, `canPlay` 244–249; public README one pattern/line per NFT, never rotates, cleared on transfer. Gap: no batch re-anchor in rebuild, key-server verification not in package. Correction: add batch anchor for parity; keep standing semantics. Test: play repeatedly same line, transfer old line fails, new owner re-anchor, batch 100.

### 10. Key-file loss, reprint, revocation, recovery — PARTIAL
Evidence: public README sync/reprint, encrypted-at-rest file, revocation by pattern clearing+ownership; rebuild owner can overwrite anchor lines 240–243. Gap: newer code has no reprint, seed recovery, revocation ceremony, lost-passphrase path; if content seed lost, re-anchor needs a new pattern/seed and old copies/lines coordination undefined. Correction: documented recovery: prove wallet ownership, generate new seed/patterns, batch re-anchor, revoke old, reprint; warn unrecoverable cases. Test: lost file/passphrase, stolen file, reprint after transfer, old line after recovery.

### 11. Entry gate, masterkeys, gift, non-holder, creator bypass — PARTIAL
Evidence: profile free lines 115–119, sample once/artist free 168–179, gift/send owner decision 209–231, canPlay owner+profile+anchor 244–249; public README no player NFT/profile fee, golden rule. Gap: no entry gate/masterkey model in newer code; creator bypass scope beyond sample/mint/send not defined; non-holder sample vs master boundary relies on key server absent here. Correction: authority matrix entry/masterkey/gift/non-holder/creator, default-deny key release. Test: non-holder play/sample, gifted copy, creator own/other track, masterkey misuse.

### 12. Commit hang timeout, heartbeat, state — PARTIAL
Evidence: canonical timeout/lease/heartbeat `bav-1-6/src/shared/canonical.ts:11-14`; client abort/poll `upload-client.ts:32-61`; worker claim/status/abort `worker.ts:28-76`; sims 35,532 JS + 1,600,532 Python checks, 3 repeats. Gap: reference sections, INTEGRATE markers, real Worker/R2/D1 not run; completeAndPublish/manifest helpers declared external worker line 82. Correction: integrate, staging fault injection. Test: hang before/after complete, slow, retry alreadyDone, abort committed.

### 13. Duplicate tab, create and mint idempotency — PARTIAL
Evidence: Web Locks/lease `upload-client.ts:5-29`, deterministic keys canonical lines 51–59, server unique session worker lines 6–20, reconcile before send lines 64–76. Gap: pending-tx store, chain findTrack, committedRecord are integration interfaces; no real two-tab browser/chain test. Correction: wire IndexedDB pending tx + event/index reconciliation. Test: two tabs same file/wallet, one stuck/one completes, refresh during pending tx, duplicate mint click.

### 14. Cross-refresh resume, wrapped session — PARTIAL
Evidence: resume store wrapped token/track key, non-extractable local keys, expiry/wrong-wallet delete, file hash verify `resume-store.ts:18-61`; server bitmap/status worker lines 60–65. Gap: reference code; bitmap update/resume orchestration and real IndexedDB/browser test absent. Correction: integrate save points piece1/mid/commit, authoritative server bitmap. Test: refresh each stage, wrong file, expired session, storage eviction.

### 15. Provider-rule mocks exact — PARTIAL
Evidence: partLen equal non-trailing parts canonical lines 30–36, worker exact part size lines 21–27, sim logs seeds 1,7,42,137,2026 pass counts above. Gap: mocks prove design logic, not Cloudflare R2/Worker exact errors, multipart limits, copy/listing behavior. Correction: provider contract tests in staging with recorded error codes. Test: unequal part 10048, missing/duplicate part, complete twice, abort after complete.

### 16. Stale signature, nonce, session parity — PARTIAL
Evidence: canonical messages/window/nonce/session canonical lines 6–10, 42–50; Node window/nonce/HMAC `key-server-parity.mjs:10-45`; Worker canonical decision docs/06. Gap: Worker reference does not implement signature/nonce verification; Node storage/integration and golden vectors not run against both real servers. Correction: shared vectors executed Worker+Node, persisted nonce store. Test: stale/future/replay/cross-scope/cross-wallet, session expiry, parity byte-identical messages.

### 17. 2 GB cap, Blob spool, streaming playback — PARTIAL
Evidence: cap 2 GiB/sample 100 MiB canonical lines 2–4, capCheck 37–41, worker pre-piece cap lines 7–9; player plan blob ≤512 MiB, SW range above, heap bounds `player-stream.ts:3-10`, range mapping 12–23. Gap: 2 GiB vs decimal 2 GB decision, SW decryptor is integration comment lines 24–30, hash-before-play policy unresolved, no large MP4/browser memory test. Correction: decide cap/hash/threshold, implement SW. Test: cap-1/cap/cap+1, 2 GiB MP4 seek, memory/disk, corrupt piece.

### 18. Manifest-last, scrub, repair, corrupt piece — PARTIAL
Evidence: worker commit manifest-last integration comment lines 43–53, sweep protects manifest/committed sweep lines 6–10; public docs manifest last, hash verify before play. Gap: no scrubber, repair from .bak, corrupt-piece detection/replacement, manifest schema/version in newer code. Correction: periodic scrub, piece hashes, repair workflow, quarantine corrupt. Test: corrupt/missing piece, bad manifest, .bak repair, hash mismatch no key/play.

### 19. URI, hash, and media-type truth — NONCOMPLIANT
Evidence: rebuild `createTrack` lines 121–127 accepts any price/hash/media/sample/cover strings; no cover required, MP3/MP4/WAV check, .boltenc URI check, hash nonzero, URI/hash binding. Public app requires cover, refuses plain master URI, media types MP3/MP4/WAV. Gap: direct contract call bypasses app truth rules; key server binding absent in rebuild. Correction: contract/app/server validation, media-type enum, cover required, ciphertext URI format, contentHash nonzero and server-issued binding. Test: plain URI, wrong hash/type, empty cover, direct-call bypass.

### 20. Rate limiting, abuse, storage attestation — NONCOMPLIANT
Evidence: only batch bounds, pause/freeze, reentrancy, allowance/balance preflight in registry; no rate limit, upload quota, abuse controls, storage attestation in bav-1-6 reference. Gap: spam tracks/samples/uploads, storage cost abuse, Sybil, attestation that ciphertext remains stored. Correction: per-wallet/IP/session quotas, fees/deposits where decided, storage proof/attestation and alerts. Test: burst upload/mint/sample, quota reset, false attestation, storage disappearance.

### 21. Catalog app-level versus chain-public truth — PARTIAL
Evidence: tracks/pins/profiles/owners public mappings registry lines 41–50; public README catalog slots, tracks() exposes URIs, encryption is lock. Gap: newer package has no catalog/indexer; app catalog can diverge from chain, canonical registry unknown, zero-address live app conflict. Correction: chain-derived catalog with registry address/version pinned, stale-index detection. Test: reorg/index lag, delisted/frozen track, wrong registry, slot count after sale.

### 22. Artist identity, profile spoofing, contract labels — NONCOMPLIANT
Evidence: rebuild profile is bool only lines 41, 115–119; track artist is address lines 29–31; no display name, avatar, verification, label, anti-spoof. Public app storefront by wallet. Gap: impersonation, misleading names/covers, contract label trust. Correction: signed profile metadata, verified-artist policy, address-first UI, label registry. Test: spoof name/cover, profile update by non-owner, unverified badge.

### 23. Tracklist after purchase and leakage — PARTIAL
Evidence: track/media/sample/cover URIs and contentHash public in registry lines 29–31; public README metadata cover only, media URI not in token metadata, masters encrypted. Gap: track existence/titles/descriptions/sample/cover and ownership remain public; no private tracklist or post-purchase reveal design in newer code. Correction: minimize on-chain metadata, encrypted/private tracklist where promised, leakage disclosure. Test: non-holder enumerates tracks/owners/URIs, metadata scrape, sample leakage.

### 24. Pin floor, resale, campaign commission — PARTIAL
Evidence: pin/unpin/buy registry lines 181–208; campaigns rate ≤50%, minBps floor, pin-required, direct zero commission campaigns lines 40–85; settle commission floor rounding registry lines 259–288. Gap: no minimum pin/resale price floor, pin price can be zero; campaign creation does not prove seller owns pinned copies/track; expiry direct-buy check differs affiliate path. Correction: decide pin floor, validate campaign seller/inventory, unify expiry. Test: zero/1-wei pin, rate cut below floor, expired direct/affiliate, commission rounding.

### 25. Frozen, paused, delist, refund, remedy — PARTIAL
Evidence: pause/freeze lines 290–294, unpin free 190–193, renounce reverts; public README freeze blocks mint/pin/sale/sample/play, transfer/unpin exit. Gap: rebuild sendCopy/sendBatch are notPaused lines 209–231, so paused transfer exit is blocked contrary to exit principle; no delist distinct from unpin/freeze, no refund/remedy/notice/appeal. Correction: allow exit transfers/unpin while paused/frozen, define delist/refund/remedy. Test: pause/freeze each action, buyer/seller remedy, owner recovery.

### 26. Mobile wallet and MetaMask prompts — PARTIAL
Evidence: public README mobile-usable, MetaMask/injected, Polygon switch prompt; bav-1-6 browser locks/IndexedDB/streaming reference. Gap: newer package no wallet connection/prompt sequencing, mobile browser lock/storage/SW behavior untested. Correction: mobile wallet matrix, deep-link/return, prompt minimization, fallback locks. Test: iOS/Android MetaMask, wallet switch, background tab, storage eviction, large playback.

### 27. Campaigns PolygonScan verification — UNKNOWN
Evidence: campaigns address `0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63` from prior explorer evidence, Blockscout verified reported; public repo says not deployed/zero placeholders; rebuild campaigns 85 lines vs public deployed size 10,578 bytes, clearly simplified. Gap: PolygonScan source status, canonical campaigns/registry pair, compiler/settings/constructor/router wiring not pinned. Correction: explorer verification pack for exact deployed pair, read-back registry/router. Test: PolygonScan exact match, bytecode hash vs repo build, router getter/event.

### 28. Video, sample, locked, gifted, and non-holder tests — PARTIAL
Evidence: sample once/artist free test lines 70+, send/gift code, canPlay gate, sims cover upload/stream/parity; public README MP4 player, sample, locked alignment, gift. Gap: Foundry suite unrun, no E2E video/sample/locked/gifted/non-holder matrix in newer package; fan bulk and several BAV motions untested in v2 EVM. Correction: E2E matrix with real browser/server/chain staging. Test: MP4 faststart/non-faststart, sample paid/free, locked/misaligned, gift then play/re-anchor, non-holder denied.

## Cross-cutting blockers and decisions

- Canonical BAV registry/campaigns pair and deployed commit/settings/constructor args unproven; four registry generations not collapsed.
- Newer contracts are simplified vs public repo scale: registry 295 lines vs public deployed 22,366 bytes; campaigns 85 lines vs 10,578 bytes. ABI/function parity is not established.
- BAV 1–6 is reference/integration code; real app/Worker/Node/R2/chain behavior unknown where INTEGRATE markers remain.
- Decisions: storage funding/never-delete, chargeback, quote receipt, cap GiB/GB + streaming hash, D1 vs Durable Objects, Node parity vs retire, pin floor, profile identity, refund/remedy, tracklist privacy.
- Simulations: JS 35,532 pass/0 fail and Python 1,600,532 pass/0 fail, seeds 1,7,42,137,2026, three identical repeats. They prove design logic only.
- Foundry BAV tests remain unrun; do not call them passed.

## Bottom line

Newer code fixes bulk-quote identity and preserves standing per-token WOTS, and BAV 1–6 design/sim coverage is strong for commit/tab/resume/orphan/cap/parity. It is not yet layout-compliant as a live product: storage, URI/media truth, rate/abuse/attestation, and artist identity are absent in newer code; chargeback and campaigns PolygonScan verification are unknown; most other points are partial pending integration, canonical deployment evidence, and E2E tests.
