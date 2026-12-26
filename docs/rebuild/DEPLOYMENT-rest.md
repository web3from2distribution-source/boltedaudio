# Deployment directions — owner executes later; nothing done here

> SUPERSEDED 2026-12-25 rulings: 41C no campaigns/router wiring; external libraries deploy/link first; entry any BAV NFT. Use deploy/V2-DEPLOYMENT-DIRECTIONS.md.

No deploy/migration/repo edit/post/transaction was performed for this
package. Order: decisions (DECISIONS.md) → staging → contracts → server →
app → catalog pin → verification. Testnet/staging first, always.

## 0. Preconditions (blockers)
- Rule on D-* decisions; name canonical registry/campaigns pair (D-CANONICAL)
  or explicitly declare V2 a fresh generation with migration plan.
- Confirm ABI break acceptance: mintCopy(+expectedTokenId),
  createTrack(+mediaType), hearSample returns code, pause/freeze(+reasonHash).
- Foundry available: run `forge test` on contracts/test/BavRest.t.sol and
  record output; compile alone (logs/compile.txt) is not a test pass.

## GitHub (repo owner, browser)
1. Branch from main (public HEAD stated d095112f — re-confirm HEAD first).
2. Add contracts/src/*.sol, contracts/test/, src/ TS sections at INTEGRATE
   markers; keep canonical constants single-sourced (rest-canonical.ts).
3. CI must run: Hardhat/Foundry suite, key-server tests, parity golden
   vectors, sim/sim.py + sim/sim.mjs (exact counts in logs/), solc compile
   with pinned settings. Test claims without CI output are not proof.
4. PR description lists D-* rulings taken + ABI breaks + migration impact.

## Remix + MetaMask (contract deploy, owner wallet)
1. Flatten/import BavRestLibs + registry V2 + campaigns V2 +
   BavStorageAndIdentity; compiler 0.8.24, EVM cancun, viaIR ON,
   optimizer 200 (without viaIR registry hits stack-too-deep — verified).
2. Deploy order: BavStorageLedger + BavProfileIdentity (independent) →
   BoltedAudioValueRegistryV2(usdc, treasury, fees all 10000, minPinPrice)
   → BoltedCommissionCampaignsV2(registry) → registry.setCommissionRouter
   (campaigns) [set-once, check address twice] → setBindingAttestor /
   ledger.setAttestor / identity.setVerifier if ruled.
3. Read-back before announcing: fees(), FEE_VERSION=2, minPinPrice(),
   commissionRouter(), quoteMint artist/fan vectors ($1/$26 at 100×$0.25),
   canPlayReason on a test token, pinnedCount, campaigns.isLive.
4. MetaMask: Polygon 137, quote receipt shown before prompt, exact-total
   USDC approval only, pending intent persisted, never stack prompts.
5. PolygonScan verify each contract (standard JSON input, exact settings +
   constructor args) — see CAMPAIGNS_VERIFICATION.md; record bytecode hashes.

## Cloudflare (Worker/R2/D1, console)
1. Worker: add rate/quota buckets, scrub cron (dry-run report first),
   catalog indexer with registry pin + lag gate, chargeback escrow tables
   ONLY if D-CHARGEBACK rules card rails in.
2. R2: lifecycle abort staging/ incomplete multiparts 7d; committed prefix
   has NO lifecycle delete rule (never-delete); .bak retained.
3. Secrets via console/wrangler secret only; never repo/chat. Confirm
   /server-key fingerprint unchanged (rotation orphans wrapped keys).
4. Provider contract tests in staging: unequal part (expect 10048-class
   error), missing/duplicate part, complete twice, abort after complete;
   record exact error codes into docs.

## Browser app verification (artist + fan wallets)
Quote receipt gross/back/net, creator single $0.01, bulk artist/fan,
no-signature error, sample codes 0/1/2, alignment states, wallet switch,
paused exit send, pin floor rejection, campaign direct/affiliate expiry,
gift→re-anchor→play, non-holder denied, catalog wrong-registry banner.
Full matrix: E2E_MATRIX.md. Mobile: iOS/Android MetaMask rows included.

## Rollback
App: revert static build. Worker: previous version (additive tables).
Contracts: no rollback — pause (exit rights remain), delist, migrate to a
new generation; committed media/manifests untouched by every step.
