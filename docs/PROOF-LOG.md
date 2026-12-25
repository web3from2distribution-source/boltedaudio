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
