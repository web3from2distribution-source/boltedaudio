# Proof log

Each entry is tied to the exact HEAD it was measured at. Do not carry a result forward to a later HEAD without re-running it.

## 2026-12-25 — E2E canPlay13 + deploy ruling4 (GitHub web UI, main) - HEAD before: `74b57b7` (expected/verified). Original repo only; no clone, no gas, no deploy, Luna not messaged. - Provided measurement (not re-run in web UI): compile/runtime size 24,303 bytes, margin 273 bytes under the 24,576 EIP-170 limit; forge 62/63 passing. No post-fix forge/compile pass is claimed here — re-run required, no new pass count carried forward. - E2E stale token id fixed (`3553ea5`): guest `bulkMint` expectedFirst=13 (tokens 13-22), so `canPlay(3,guest)` -> `canPlay(13,guest)`. Downstream ownership unchanged: artist bulk is tokens 3-12; pin token3, gift token4 and anchored gift token5 remain artist-owned until transferred; guest collection 12 = bulk 10 + pin3 + gift5. - Deploy doc ruling4 (`6b0623e`): `BavStorageLedger(usdc, 9, 7776000)` — $0.45/GB/year exact, grace 90d. Ruling5 pending; do not deploy until ruling5/final review.  

## 2026-12-25 — stale-test alignment pass (GitHub web UI, main)

- HEAD before: `ef322ca` (expected/verified). Original repo only; no clone, no gas, no deploy, Luna not messaged.
- Provided measurement at `ef322ca` (not re-run in web UI): forge 63/64 passing, compile OK, RegistryV2 runtime size 24,382 bytes, margin 194 bytes under the 24,576 EIP-170 limit, simulated total gas approx 8.42M. No post-fix forge/app-test pass is claimed here — re-run required, no new pass count carried forward.
- Stale-test fixes: BavExodusResiduals `entryStatus` later assertions aligned to the every-creation gateway ruling — fan's anchored other-track library gives status 0/`canEnter` after entry copies are revoked, gifted, or received back unanchored, while `entryKeyToken` still clears; guest assertions unchanged. app-basic-auto needle `autoSyncLoadedKeyFile("entry")` -> `autoSyncLoadedKeyFile()` (no-arg entry call; `"play"`/`"key-file upload"` unchanged).

## 2026-12-25 — remaining forge harness pass (GitHub web UI, main)
- HEAD before: `834c087` (expected/verified). Original repo only; no clone, no gas, no deploy, Luna not messaged. Contract fee semantics NOT changed; seller=artist ruling still pending.
- Honest pre-fix measurement (provided, not re-run in web UI): contract compile OK, RegistryV2 runtime size 24,382 bytes, margin 194 bytes under the 24,576 EIP-170 limit. Full forge compile FAILED before this fix (CreatorGate called nonexistent `mintBulk`); excluding CreatorGate, forge was 54/58 passing (this supersedes the 48/64 figure in the entry below). No post-fix forge/compile result is claimed here — re-run required, no new pass count carried forward.
- Harness fixes: CreatorGate `mintBulk` -> `bulkMint(track,10,1,100000,hashes)` (qty>=10, expectedFirst=1, maxTotal=10x$0.01 artist fee); ContractGaps `testCampaignSettleSplits` expected-revert moved to buy time (`setRate(499)` itself succeeds, below-floor buy reverts, rate restored to 1000) and `testTrack4MintPlaybackProof` aligned to current seller=artist semantics (buy total/maxTotal 580,000 = $0.57+$0.01 treasury, artist leg 0, ruling pending); ExodusResiduals guest starts profile-less in setUp for entryStatus 3 then registers in-test, and router-bind calls prank CREATOR so binding checks (not owner checks) are what revert/pass.

## 2026-12-25 — proof-blocker pass (GitHub web UI, main)
- HEAD before: `76377bf` (expected/verified). No clone, no gas, no deploy, Luna not messaged. - Compile blocker fixed: duplicate `_requireAccountFor` definition (RegistryV2 line 214) deleted, one kept. Measured on deduped source (provided measurement, not re-run in web UI): compile OK, RegistryV2 runtime size 24,382 bytes, margin 194 bytes under the 24,576 EIP-170 limit. - Forge measured **before** this harness fix: 48/64 passing. Harness fixes below are therefore **unverified until forge is re-run**; no new pass count is claimed. - Harness: FixFirst proposeRouterRotation -> setCommissionRouter (second call executeRouterRotation, CREATOR-pranked, real campaigns contract as router2); Rereview pendingOwner removed; CREATOR prank for owner-only setters (setAttestor/setVerified/setVerifier identity+storage, setEntryGate/setCommissionRouter); campaign copies pinned before CreatorGate settle; CREATOR mint maxTotal = price+fee (580000); BadAttestation triage = test binding hash updated v2 -> v3 (chainid+registry), code unchanged; campaign split triage = slot flat artist+treasury legs, pin-buy seller=artist artist leg 0 — tests aligned to current code, **fee semantics seller=artist NOT changed, ruling pending**; identity guards pranked CREATOR so ghost/name guards are what revert. - Deploy docs corrected: BavStorageLedger(usdc,pricePerByteYear,graceSeconds), BavProfileIdentity(), RegistryV2(usdc,FeeSchedule{10000,10000,10000,10000,10000},450000), CampaignsV2(registry); libraries internal, no deploy/link; simulated total gas approx 8.42M; price/grace unruled placeholders, not deploy values. - Commits this pass (oldest first): 62d656a registry dedupe, 4109e2f FixFirst, 9457dba Rereview, f694557 CreatorGate, 00078c4 ContractGaps, a67b57e BavRest, 62131a1 ExodusResiduals, 1996235 E2EStaging, fd91622 deployment directions, then this proof log (its own hash cannot be recorded inside itself).  

## 2026-12-25 — BAV cross-reference pass (GitHub web UI, main)

- HEAD before: `587ce52` (expected/verified). No clone, no gas, no deploy. `REGISTRY_V2` remains `false`; V2 canonical only after deploy+verify and Mr. Redd's deploy word.
- Rulings applied: owner/treasury pinned CREATOR `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27` (no owner-transfer path in registry/storage/identity); mint $0.01/copy treasury, artist own price; send $0.02/tx 50/50; creator exempt from account gate, every creation key exits ungated; WOTS/bulk/fees atop gas, playback/storage policies unchanged.
- Fixed: shared `_requireAccount/_requireAccountFor` gates hear/pin/buy/send(non-exit)/settle-buyer, recipients never auto-profiled; swap-pop index deletes; slot-buy flat $0.02/tx artist+treasury legs regardless of seller/qty; CREATOR in constants, stray `treasury_` ctor arg removed (tests/deploy docs aligned); `_pay` balance-delta standard-USDC guard; `bindingHash` v3 (chainId+registry) lib+caller; QuoteLib single canonical hash + `validateMath`, expiry inclusive (valid at expiry, stale after); duplicate `hasEntryKey` deleted — correction: it is `_hasEntry(who) <= 1`, NOT `!= 2` as an earlier entry claimed.
- Storage/identity: vestingStart reset on prepay, balance-delta credit + `Renewed`, monotonic `attestStored`, `refundUnused` deletes entry, `ZeroAddr`/`BadAmount`/`ZeroNameHash`/`BadURI` split correctly, profile nonce in digest (replay consumed). Campaigns: `maxJoinedMinBps` ratchet removed, local `BadQty` via shared `_requireLiveQty`, affiliate zero guard, `SlotUnpinned`; `IRegistryV2` signatures match registry. App: `ensureAccount` gated on `REGISTRY_V2` (live V1 untouched), creator exempt, single mint covered, duplicate `profiles` ABI removed. Batch caps: operational 100 vs bulk `MAX_BATCH` 10000 — 10000 is a ceiling, not a gas-safe default. Router rotation remains propose/execute/cancel with timelock+expiry.
- Honest status: Foundry/Hardhat were NOT run in this pass (web UI only, no clone). Registry size was NOT re-measured; prior conflicting figures (24,631 over / 24,496 under the 24,576 limit) cannot both carry forward. Net registry change is roughly size-neutral (owner-transfer removal vs gates/`_pay` delta/helper), estimate ±200 bytes — an estimate only. Left: recompile + size check, forge/Hardhat runs, app simulation, any further rulings, deploy word.

## 2026-12-25 — review-fix pass (web UI, main)

- HEAD before this pass: `0d80ee0301e11feba74981e4bdb7345244af846d`
- HEAD after this pass: see commit list below / final report (this file's own commit is the last of the pass; its hash cannot be recorded inside itself).


## 2026-12-25 — ruling5 HIGH + collection/store (GitHub web UI, main)

- HEAD before: `8f09f5e` (expected/verified). Original repo only; no clone, no gas, no deploy, Luna not messaged, no Pages change.
- Commits: `64ea32d` storage HIGH (commit window/mintReady expiry/payer-squat takeover+release/unearned-only refund/hash tombstone/fee avoidance/attestor claim pays owner), `4362e4e` Foundry HIGH tests incl. stale commit/mint, `6e5adfb` stale BavFixFirst storage assertions, `1c6b6ac` app Collection tab owned articles + store only pinned/preview-only unpinned/no retail mint + artist bulk cap noted/no retail bulk charge, `d704195` app collection/store static test, `2341b5e` docs with rulings 6-12 remain undecided list.
- Proof status: diffs reviewed in GitHub web UI. Forge/app tests were NOT run in this task (no clone), so no pass is claimed here — re-run required at the new HEAD before deploy.


## 2026-12-25 — storage ruling5 concluded (GitHub web UI, main)
- HEAD before: `23c63da` (verified). Original repo only; no clone, no gas, no deploy, Luna not messaged.
- Ruling5: artist prepays 1yr $0.45/GB/yr at registration before commit/mint; holders no per-copy storage contract; ongoing pooled from $0.02 send fees ($0.01 treasury leg). Report: docs/rebuild/STORAGE-RULING5.md (Pages docs).
- Code b35c20d: committedAt + first-year withdraw lock (grace-abuse clawback reverts), markCommitted requires paidUntil>=now+365d, prepay received>=amount, mintReady gate view. Supersedes ruling3A withdrawal in year 1.
- Tests 3195354 + fuzz follow-up: mintReady, locked-year clawback revert, full year earned, stale prepay cannot commit, fuzz no clawback warp<365d. NOT run in web UI; no forge/compile pass claimed — re-run required, prior 62/63 at 23c63da not carried forward.
- Loopholes rulings6-12 listed in report with options/effects/recommendation, NOT decided: mintReady enforcement in registry, abandon/ExportOnly funding, grace cycling/vesting reset, send-cover adequacy/batch dilution, owned play vs storage state, bytes attestation/payer/hash reuse, price governance/minimums.
- Commits in this pass (oldest first): `4b13245` registry hasEntryKey/entryStatus unification; Foundry harness commits for BavContractGaps, BavExodusReconsidered (+receipt truth), BavExodusResiduals, BavFixFirst (+governance prank), BavRest, BavBatchCeiling, BavRereview, BavUniformKey, BavE2EStaging; `BavCreatorGate` new Foundry tests; app V2 createAccount/AccountRequired/CREATOR + restorePendingSync; deploy docs V2 order; pending-sync test; this proof log. Exact hashes: GitHub commits list for 2026-12-25.
- No gas, no deploy, no transactions were sent in this pass. `REGISTRY_V2` remains `false` in the app.

### Evidence measured at `0d80ee0301e11feba74981e4bdb7345244af846d` (prior HEAD)

- Hardhat compile: 37 files, OK.
- `BoltedAudioValueRegistryV2` runtime size: 24,496 bytes — 80 bytes under the EIP-170 limit (24,576). **Any registry change must re-measure size; headroom is tiny.**
- Hardhat test suite: 123 passing (V1 suite).
- Foundry suite: **UNRUN** — `forge` was not available in the measuring environment. No Foundry pass is claimed for this HEAD. The Foundry harness fixes in this pass are therefore unverified until `forge test` is run.
- GitHub Pages deployment #85: success — static site only; it proves nothing about contracts.

### What must be re-run before any V2 deploy

1. `forge test` (full Foundry suite, including new BavCreatorGate tests).
2. Hardhat compile + registry runtime size re-measure after the hasEntryKey change (80-byte headroom at prior HEAD).
3. Hardhat 123-test V1 suite.
4. App tests (`node --test test/app-pending-sync.test.mjs` plus existing app tests).

## 2026-12-25 — EIP-170 shrink + CreatorGate compile fix (web UI, main)

- HEAD before this pass: `b8a8bbad381fc407432eb5e8a5952fc59884f026` (verified on repo home).
- **Size blocker (review):** `BoltedAudioValueRegistryV2` runtime 24,631 B — 55 B **over** the EIP-170 limit (24,576). This supersedes the 24,496 B figure above, which was measured at an earlier HEAD.
- Shrink commits (oldest first): `f1abbf8` shrink (settle send-fee SLOADs -> `CANON_FEE`, `_page` helper, `Usdc` custom error declared, fee/min-pin constant note); `e72888d` correction + dedup (helpers corrected to real errors `TrackMissing`/`NotTokenOwner` — do not deploy `f1abbf8` alone; `_exists` at 6 sites, `_artistCheck` at setPrice/delistPrice, unreachable anchored-entry branch removed from `entryStatus`, `_pay` require-string -> `Usdc()`, `minPinPrice` reads -> `MIN_PIN_PRICE`, `grossPaid` redundant artist comparison dropped, `balanceOf` +/- unchecked, MINT emit via `_fee`); `8421908` `hasEntryKey` returns `canEnter(who)` (entryStatus 0/1, duplicate CREATOR/entry-creator/gateway logic deleted) + remaining 6 `FeeBreakdown` emits via `_fee`. No ABI/functionality change; gateway, creator pin, fees, standing WOTS, bulk intact.
- **Estimated saving ~250-450 B** (fee SLOAD sites, hasEntryKey dedup, exists/page/artist/fee helpers, USDC string removal) — **ESTIMATE ONLY. Size is NOT claimed fixed** until a recompile measures runtime size at the new HEAD; target was at least 200 B margin under 24,576.
- CreatorGate fix `5fe9b91`: `test-foundry/BavCreatorGate.t.sol` did not compile (`Vm2` undefined, `createTrack` 9 args vs 6, `expectRevert(selector)` undeclared). Now declares local `interface VmCG { prank; expectRevert(bytes4); }` like other suites' `VmX` (BavRest `Vm` has only `expectRevert()`), and all three `createTrack` calls are 6-arg with valid https `.boltenc`/`.png` URIs mirroring BavRest.
- Foundry: **UNRUN** — `forge` absent in this environment; CreatorGate fix is by inspection against BavRest patterns, not a forge run. No Foundry pass claimed.
- Hardhat: 123 passing and compile evidence above are from the prior HEAD only; not re-run in this pass (web UI, no clone).
- GitHub Pages builds: static site only; a green Pages build proves nothing about contracts. Verify the deployment for this pass's final HEAD in Actions/Pages.
- No gas, no deploy, no transactions in this pass.

### Remaining before any V2 deploy (verdict: NOT deploy-ready)

1. Recompile (Hardhat) at new HEAD and measure `BoltedAudioValueRegistryV2` runtime size; confirm under 24,576 with margin. If still over, shrink further.
2. `forge test` full Foundry suite including BavCreatorGate.
3. Hardhat 123-test V1 suite re-run at new HEAD.
4. Deployment simulation / fork simulation of the V2 deploy order; only then consider deploy.


## 2026-12-25 — entry invariant regression review + fix (web UI, main)

- HEAD before this pass: `08e693dccee2badb5827bf74219e299dd2106b0b` (verified on repo home; matches expected HEAD).
- **Regression review:** `e72888d` deleted the anchored entry-track `return 0` from `entryStatus` as "unreachable"; `8421908` then made `hasEntryKey` return `canEnter(who)`. Review flagged anchored gateway holders falling through to codes 5/4 and pinned `CREATOR` without a profile to code 3. Inspection at `08e693d`: `CREATOR` `return 1` was first and the profiled `anchoredGatewayCount != 0` `return 0` preceded the dormant/non-holder branches, so those classes still passed — the deleted branch was redundant only because every created track is a gateway track and `anchoredGatewayCount` already covered anchored entry copies. The invariant was nevertheless implicit, spread across `entryStatus`/`canEnter`/`hasEntryKey`, and one future shrink deletion away from breaking.
- **Fix `67aa1c9`:** single shared internal `_hasEntry(who)` backs `entryStatus`/`hasEntryKey`/`canEnter` — `0` = profiled holder of ANY anchored gateway copy (`anchoredGatewayCount > 0`), `1` = pinned `CREATOR` (no profile needed) or entry-track creator, `2` = no pass (internal only; `entryStatus` maps it to dormant `2` / no-profile `3` / non-holder `4` / no-anchor `5`). `hasEntryKey`/`canEnter` are `_hasEntry(who) != 2`, so they agree with `entryStatus` 0/1 by construction. Shrink helpers, gateway/fees/WOTS/bulk untouched; no ABI change.
- **Tests `1b94be6`:** `BavCreatorGate` now asserts `entryStatus == 1` for pinned `CREATOR` with no profile (before and after gate set), `entryStatus == 1` for the entry-track creator, and `entryStatus == 0` + `canEnter` + `hasEntryKey` for a profiled holder of an anchored non-entry gateway copy.
- **Size: ESTIMATE ONLY** — neutral-to-modest saving expected from one shared helper vs three entry paths; NOT measured in this pass and no size fix is claimed. Recompile must measure `BoltedAudioValueRegistryV2` runtime size and confirm at least 200 B margin under the EIP-170 limit (24,576 B).
- Foundry: **UNRUN** — `forge` absent in this environment; no Foundry pass claimed. Hardhat not re-run in this pass. No clone, no gas, no deploy, no transactions.
- GitHub Pages: static site only; verify the build for this pass's final HEAD in Actions/Pages — it proves nothing about contracts.

### Remaining before any V2 deploy (verdict: NOT deploy-ready)

1. Recompile at new HEAD and measure registry runtime size; require >= 200 B margin under 24,576 B. If short, shrink further without deleting `_hasEntry` branches.
2. `forge test` full Foundry suite including `BavCreatorGate`.
3. Hardhat compile + 123-test V1 suite re-run at new HEAD.
4. Deployment simulation / fork simulation of the V2 deploy order; only then consider deploy.


## 2026-12-25 — surgical restore from 33847ae (web UI, main)
- Present at 33847ae: profiles/registerProfile, entryCreator bypass, flat CANON_FEE send legs, shrink helpers, pending-sync/router back-pointer, WOTS/bulk. Missing: CREATOR const/pin, createAccount/AccountRequired, isGatewayTrack, anchoredGatewayCount, shared _hasEntry; slot-buy fees were per-qty.
- Restored: c8a12ca CREATOR owner/treasury pin (ctor arg ignored), createAccount + AccountRequired gate in shared _createTrack/_mint (CREATOR exempt, exits ungated), gateway + anchoredGatewayCount, shared _hasEntry for entryStatus/hasEntryKey/canEnter (CREATOR no profile=1, entry creator=1, profiled anchored gateway holder=0); 8183960 hasEntryKey; a539cfc app ensureAccount; 1cebfb4 derived isGatewayTrack view (size shrink, no mapping); 21306c4 flat $0.02 slot-buy split per tx.
- BavCreatorGate: members it references now exist; compile by inspection only. Foundry UNRUN (no forge in web UI), Hardhat UNRUN in this pass.
- Size: ESTIMATE ONLY, not measured. Prior 24,447 B claim had ~129 B headroom; restored gate/count/_hasEntry likely exceed EIP-170 despite derived-view shrink. Recompile and measure before any deploy; shrink further if over.
- Verdict: NOT deploy-ready until recompile size + forge test + Hardhat + deployment simulation pass. No clone/gas/deploy/transactions.


## 2026-12-25 — Mr Redd rulings 1, 2A, 3A (original main, github.com only)
- Base HEAD `7aa5549`; no clone, no Luna, no gas, no deploy.
- **Ruling 1 (first) `245ed1e`+`7738421`:** seller==artist buyer pays full $0.02, split 50/50 artist/treasury. One shared `_sendFees()` helper backs `quoteBuyPinned`/`quoteTransfer`/`_settleSlotBuy`; artist-seller waiver branch deleted, no per-path fee spaghetti. `_payArtistLeg` still reroutes artist leg to treasury only when payer IS artist.
- **Ruling1 tests `048d6f2`/`3dae363`/`f292415`:** CreatorGate/E2EStaging/ContractGaps aligned 580000 -> 590000 (price 570000 + 20000), artist receives price+10000; all RULING PENDING removed from those tests.
- **Ruling 2A:** paid owned play NEVER revoked (collectible standard). Pause/freeze/delist stop new commerce + sample only; `canPlayReason` ignores pause/freeze/delist, `hearSample` is notPaused+tradable so sample can stop. Named in contract + BavFixFirst `37f76fe` (canPlay true and hearSample reverts under pause, freeze, and delist).
- **Ruling 3A `b095890`+`37f76fe`:** storage vesting, unearned withdrawable any time, committed never-delete (`sweepAllowed=false` once committed), refund pre-commit only (`refundUnused` reverts once committed; pre-commit refund asserted).
- **Size risk:** prior measured runtime 24,382 B, margin 194 B (ef322ca). Ruling1 removes the waiver conditional and dedupes three fee-pair reads into one internal helper; comments add 0 B. Expected neutral-to-shrink, NOT measured here — recompile and measure before deploy; if over, shrink minimal, do not reintroduce waiver.
- **Verification honest status:** Foundry UNRUN in this web-only pass (no forge/clone per instruction); tests aligned by inspection. Pages build is static-only proof. Remaining: forge test + size measure at final HEAD.

- **Ruling 4 (corrected $0.45, not $0.25):** storage $0.45/GB/year exact in micro-USDC: `pricePerByteYear=9`, `PRICE_SCALE=20000`, `quote=ceil(bytes*9*years/20000)`; 1GB-year=450,000 micro, 10MB-year=4,500. Simulation arg `BavStorageLedger(usdc,9,7776000)` in DEPLOYMENT-DECISION-PACK. Upfront wallet prepay; each prepay/top-up is a continuous vesting addition (`_settle` then vestingAmount+=received, paidUntil extends). Ledger has NO mandate: requirement documented — wallet-level bounded cap+expiry+revocable, never unlimited approve, no custody; top-up payer-initiated until then. Tests aligned scaled price 20000 in FixFirst/Rereview/Rest/ContractGaps; FixFirst asserts exact GB quote + top-up unearned increase. Foundry UNRUN web-only.

## Rulings 6A-12 + scan 13-74 (2026-12-25)
- Base f05b0fd. Registry enforces ledger mintReady in _mint (all paths incl creator); 7A never-delete reserve; 8B grace every lapse; 9 send-cover earmark/presentation; 10 paid play survives lapse; 11 sponsor lapsed committed + hash fail-closed; 12 prospective locked price.
- Tests: BavRulings6To12 real-ledger tests pass; full forge suite result recorded below after final run. Baseline f05b0fd had 1 pre-existing fail testStorageEdges.
- Sizes (optimizer_runs=50): registry 24475 margin 101; ledger 8134 margin 16442; ValidationLib external 1087. Deploy order: ValidationLib -> BavStorageLedger -> registry(usdc,ledger,fees,minPin) -> campaigns -> setCommissionRouter; setAttestor; read-back owner/price/grace.
- Scan rulings 13-74: docs/rebuild/RULINGS-6-74.md (verbatim user messages, critical 13-18 first, low 65-74 listed). No clone/gas/deploy.
- Final forge: 83 passed, 1 failed (pre-existing testStorageEdges earned full claim, also failing at f05b0fd baseline 69/1 before new tests). Registry 24475 margin 101; ledger 8134 margin 16442; ValidationLib 1087.

## 2026-12-25 - low 65-74 pass (GitHub web UI, main)
- HEAD before: c81608d. Original repo only; no clone, no gas, no deploy. Luna critical handled separately, not signed off here (74 pending).
- Entry format (66): date, HEAD before, scope, exact command/counts if run, sizes if measured, what was NOT run.
- Changes docs/comments only: 973ca7f docs index, 8191fd4 foundry optimizer comment, 870d100 README size correction, 7bece57 deploy banner/linking conflict, 7c150fa docs link fix, 91138f3 BadQty comment. No logic change.
- NOT run: forge/compile/size re-measure in web UI - re-run required at final HEAD after Luna critical/high/medium; no new pass count claimed.

## Gaps 47-64 + held 65-74 (from 00de8e5)
- Payer-bound/versioned mint, sponsor withdraw, reserve nonReentrant/balance-delta, locked price/sponsor/grace clear, grace lock, cover https/ipfs reject data/quote/backslash, app cover copy + grace countdown + ExportOnly manifest, profile-pause test, indexer SponsorRecorded order, TERMS.md, redundant URI/no proxy, 67A V1 referenced so retained deprecated.
- Forge: BavGaps47Test 6/6; targeted withdraw/fuzz/sponsor/fee tests pass; full run before clawback fix 102 passed, 3 failed (testStorageEdges pre-existing high19, plus 2 withdraw regressions then fixed and retested pass).
- Sizes: RegistryV2 24,543 (33 B margin), BavStorageLedger 9,752, CampaignsV2 4,153. No clone/gas/deploy; no high/Luna section.


## Exodus held fixes proof + PDF summary 41-74 (2026-12-25)
- HEAD before: 85ef0cc. Scope: Exodus part only; Luna critical/high excluded/untouched. No clone/gas/deploy; original GitHub only.
- Verified in repo docs: medium 41-64 (MEDIUM-41-64.md), gaps 47-64 + held 65-74 (GAPS-47-74.md), Exodus residuals all FIXED/pushed 03b39f0 (EXODUS-RESIDUALS.md). No new contract/code fix was outstanding in this scope.
- Summary: ae68d94 docs/rebuild/SUMMARY-41-74.md; workflow 9bbfb46 .github/workflows/summary-41-74-pdf.yml; Actions run summary-41-74-pdf #1 success (14s); PDF committed by Actions 646a9b8 docs/rebuild/SUMMARY-41-74.pdf (3.83 KB, preview renders).
- NOT run: forge/compile/size (no clone per instruction); no gas/deploy. Luna high/critical remain separate.
