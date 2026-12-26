# Rulings 6-74

## Verbatim user messages
- Implement ruling6A registry enforces mintReady all incl creator, wiring ledger, tests/docs/proof size margin. Original github HEADf05b0fd no clone/gas/deploy/Luna.
- After6A implement Luna rulings7-12 recommendations if no break: never delete committed, one grace, cover presentation, paid play/vesting, sponsor gas hash fail, prospective price. Tests/docs/proof original no clone/gas/deploy.
- Ruling7A decided after6A never-delete reserve.
- Ruling8B grace every lapse after7A.
- After rulings scan deploy contracts, deployment prep, Luna scanning more rulings.
- Rulings13-74 resolve order after scan, list verbatim user message in docs, fix critical/high first no break.
- Start low65-74 when free, Luna critical13-18.

## Implemented 6A-12
- 6A: registry constructor takes immutable storageLedger (private for size; verify from deployment tx/constructor args); _mint, the sole internal mint path for mintCopy/bulkMint/mintWithQuote, reverts unless ledger.mintReady(contentHash). Creator mints included. No bypass.
- 7A: committed content never delete (sweepAllowed/deletionEligible false); neverDeleteReserve funded explicitly, owner-spendable only for storage.
- 8B: grace on every lapse (state machine Active->Grace->ExportOnly each paid period; sponsor revival re-enters Active, next lapse Grace again). Mint window remains the existing 30-day committed window; re-commit of same hash reverts.
- 9: SEND_COVER=20000 ($0.02); sendCoverPresentation() returns amount + earmarked=true; fundSendCover earmarks to neverDeleteReserve. UI must present it as earmarked, not general revenue.
- 10: paid play survives storage/vesting lapse; canPlay unchanged by ledger state. New mints still gated.
- 11: sponsor may top up a committed, lapsed entry; sponsorOf recorded, payer/refund rights unchanged. Unknown hash version / zero hash fail closed (mintReadyVersioned).
- 12: price locked per contentHash at first prepay; setPricing is prospective for new hashes only.
- Size: ValidationLib.requireTrackTruth is an external library (deploy+link before registry); optimizer_runs=50. Registry 24475 bytes, margin 101 (forge build --sizes, runs=50). Ledger 7626, margin 16950.

## Scan: deploy contracts / deployment prep (critical first)
- deploy/ contains only v1 Remix registry+campaigns; no v2 ledger, no ValidationLib, no storageLedger constructor arg. DO NOT deploy v2 from deploy/ as-is.
- App CONTRACT_ADDRESS/CAMPAIGNS_ADDRESS are zero-address gated; app ABI mint entry points unchanged, but app has no ledger prepay/commit flow yet.
- No CI forge workflow; proof is Codespaces forge only.

## Rulings 13-74 resolve order (scan-derived; Luna critical 13-18 first, then high, medium, low 65-74)
Status key: FIXED=done here; GATE=blocked until done, documented; DECIDE=needs Luna/user ruling, no break made.
- 13 CRITICAL deploy/ v1 flattened files do not match v2 (ledger+library+constructor). GATE: regenerate flattened v2 kit or remove; do not deploy as-is.
- 14 CRITICAL registry size margin only 101B at optimizer_runs=50. GATE: any registry change must re-prove size; consider library split before features.
- 15 CRITICAL ValidationLib external linking absent from deploy prep. GATE: deploy library first, link, verify bytecode placeholder replaced.
- 16 CRITICAL ledger attestor/owner wiring absent from deploy prep. GATE: setAttestor, verify owner=treasury, price/grace read-back.
- 17 CRITICAL app has no prepay/commit/mintReady flow; mints will revert on v2. GATE: app/worker flow before launch.
- 18 CRITICAL storageLedger is private (size); wiring not readable on-chain. GATE: record constructor args in deployment proof; DECIDE public getter if size recovered.
- 19 HIGH baseline forge fail testStorageEdges (pre-existing at f05b0fd). DECIDE/fix separately; not masked.
- 20 HIGH no CI forge workflow. GATE: add CI before deploy.
- 21 HIGH optimizer_runs 200->50 gas tradeoff unmeasured. GATE: gas snapshot comparison (no deploy).
- 22 HIGH mock mintReady ledger in legacy tests can mask wiring regressions. FIXED: dedicated real-ledger tests BavRulings6To12.
- 23 HIGH mint window 30d + no re-commit: late mints impossible even if storage paid. DECIDE Luna.
- 24 HIGH sponsor only lapsed committed entries; active sponsor top-up reverts. DECIDE if sponsor-anytime wanted.
- 25 HIGH neverDeleteReserve owner-spendable; reserve adequacy/audit not proven. GATE: reserve policy + accounting report.
- 26 HIGH send-cover earmark is opt-in fundSendCover; registry send fee does not route to reserve. DECIDE routing.
- 27 HIGH locked price never resets on expired-uncommitted takeover. DECIDE reset rule.
- 28 HIGH app zero addresses + beta banner. GATE: config at deploy only.
- 29 HIGH key-server entitlement vs ledger ExportOnly: paid play must keep key release. GATE: e2e test.
- 30 HIGH campaigns contract size/ABI after registry constructor change. FIXED: compiles/tests; deploy order registry->campaigns->router.
- 31 HIGH attestor key custody/rotation. GATE/DECIDE: resolve in order, no break.
- 32 HIGH worker deletion job must check deletionEligible/sweepAllowed. GATE/DECIDE: resolve in order, no break.
- 33 HIGH CID/contentHash binding attestation evidence. GATE/DECIDE: resolve in order, no break.
- 34 HIGH refundUnused after sponsor top-up. GATE/DECIDE: resolve in order, no break.
- 35 HIGH claimEarned vs reserve double-count. GATE/DECIDE: resolve in order, no break.
- 36 HIGH price units PRICE_SCALE presentation. GATE/DECIDE: resolve in order, no break.
- 37 HIGH graceSeconds setPricing prospective or immediate. GATE/DECIDE: resolve in order, no break.
- 38 HIGH bulkMint mintReady checked once per batch (by design). GATE/DECIDE: resolve in order, no break.
- 39 HIGH mintWithQuote stale quote vs mintReady. GATE/DECIDE: resolve in order, no break.
- 40 HIGH paused/frozen vs mintReady revert reason. GATE/DECIDE: resolve in order, no break.
- 41 MED error BadQty reused for not-mint-ready; rename if size allows. GATE/DECIDE: resolve in order, no break.
- 42 MED events for sponsor/reserve indexing. GATE/DECIDE: resolve in order, no break.
- 43 MED quotePrepayFor locked-price view for UI. GATE/DECIDE: resolve in order, no break.
- 44 MED sponsorOf overwrite on multiple sponsors. GATE/DECIDE: resolve in order, no break.
- 45 MED reserve spend event. GATE/DECIDE: resolve in order, no break.
- 46 MED deletionEligible for never-prepaid hash. GATE/DECIDE: resolve in order, no break.
- 47 MED hash version registry for re-uploads. GATE/DECIDE: resolve in order, no break.
- 48 MED cover presentation copy in app. GATE/DECIDE: resolve in order, no break.
- 49 MED grace countdown UI. GATE/DECIDE: resolve in order, no break.
- 50 MED ExportOnly export flow. GATE/DECIDE: resolve in order, no break.
- 51 MED attestor markCommitted bytesStored mismatch. GATE/DECIDE: resolve in order, no break.
- 52 MED prepay years/bytes bounds. GATE/DECIDE: resolve in order, no break.
- 53 MED ledger owner transfer. GATE/DECIDE: resolve in order, no break.
- 54 MED registry treasury/owner wiring read-back. GATE/DECIDE: resolve in order, no break.
- 55 MED campaigns router set-once verification. GATE/DECIDE: resolve in order, no break.
- 56 MED USDC address/decimals verification. GATE/DECIDE: resolve in order, no break.
- 57 MED chain id guard in app. GATE/DECIDE: resolve in order, no break.
- 58 MED metadata cover URI validation. GATE/DECIDE: resolve in order, no break.
- 59 MED sample entitlement vs storage state. GATE/DECIDE: resolve in order, no break.
- 60 MED transfer/send fee cover routing. GATE/DECIDE: resolve in order, no break.
- 61 MED pin/unpin during ExportOnly. GATE/DECIDE: resolve in order, no break.
- 62 MED anchor/revoke during ExportOnly. GATE/DECIDE: resolve in order, no break.
- 63 MED profile creation during pause. GATE/DECIDE: resolve in order, no break.
- 64 MED indexer handling SponsorRecorded. GATE/DECIDE: resolve in order, no break.
- 65 LOW docs index link RULINGS-6-74. GATE/DECIDE: resolve in order, no break.
- 66 LOW proof-log entry format. GATE/DECIDE: resolve in order, no break.
- 67 LOW README size numbers stale. GATE/DECIDE: resolve in order, no break.
- 68 LOW deploy directions version banner. GATE/DECIDE: resolve in order, no break.
- 69 LOW test naming rulings. GATE/DECIDE: resolve in order, no break.
- 70 LOW comment BadQty gate. GATE/DECIDE: resolve in order, no break.
- 71 LOW foundry optimizer comment. GATE/DECIDE: resolve in order, no break.
- 72 LOW library linking note in deploy docs. GATE/DECIDE: resolve in order, no break.
- 73 LOW verbatim user messages preserved. GATE/DECIDE: resolve in order, no break.
- 74 LOW final Luna scan sign-off. GATE/DECIDE: resolve in order, no break.
