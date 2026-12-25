# Proof log

Each entry is tied to the exact HEAD it was measured at. Do not carry a result forward to a later HEAD without re-running it.

## 2026-12-25 — review-fix pass (web UI, main)

- HEAD before this pass: `0d80ee0301e11feba74981e4bdb7345244af846d`
- HEAD after this pass: see commit list below / final report (this file's own commit is the last of the pass; its hash cannot be recorded inside itself).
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
