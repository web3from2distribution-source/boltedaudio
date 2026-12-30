# BAV contracts — shrink pass, 2026-12-29

Nothing deployed. Original repo untouched; this package is the changed
source (3 of 4 files changed; campaigns unchanged), the full diff, and
compiled artifacts, for review / manual copy.

Compiler unchanged: Solidity 0.8.24, optimizer ON 200 runs, viaIR ON,
EVM cancun. Baseline = local commit `41d1f30` sizes.

## Sizes (runtime bytes, before -> after)

| Contract | Before | After | Change | EIP-170 margin after |
|---|---:|---:|---:|---:|
| QuoteLib | 1,151 | 1,151 | 0 | 23,425 |
| ValidationLib | 2,762 | 2,674 | -88 | 21,902 |
| BavMoveLib | 4,590 | 4,570 | -20 | 20,006 |
| BavCoreLib | 23,741 | 22,671 | **-1,070** | 1,905 |
| BavTradeLib | 19,546 | 18,531 | **-1,015** | 6,045 |
| BoltedAudioValueRegistryV2 | 24,023 | 23,985 | -38 | 591 |
| BavStorageLedger | 8,113 | 7,730 | -383 | 16,846 |
| BavProfileIdentity | 2,140 | 2,140 | 0 | 22,436 |
| BoltedCommissionCampaignsV2 (dormant) | 5,447 | 5,447 | 0 | 19,129 |
| **Deploy set total (8, excl. campaigns)** | **86,066** | **83,452** | **-2,614 (-3.0%)** | |

## What changed (behavior/rulings preserved)

1. **Dead library code removed.** `BavCoreLib.keyStatus` and
   `BavCoreLib.anchorTokenWots` (registry has its own; no callers
   anywhere) and the duplicate `BavTradeLib.priceFloor` (CoreLib serves
   the registry). Registry ABI unchanged.
2. **Internal-only library functions lost their external dispatcher**
   (`public` -> `internal`): CoreLib `verifyRightsAttestation`,
   `recordV1Genesis`, `validateRouter`; TradeLib `profile`, `quoteMint`,
   `quoteBuyPinned`, `quoteStorage`, `verifyUpdateAttestation`. Each was
   called only inside its own library.
3. **One attestation-consume copy.** The single-use digest check
   (used? recover? mark used) was repeated in 5 attested paths
   (genesis, rights, part, V1-genesis, sample/tracklist update). Now one
   `BavMoveLib.consumeAttestation`; every caller keeps its own
   attestor/expiry pre-checks and digest construction, so each ruling's
   binding is byte-identical. Error selector unchanged
   (`BadAttestation()`).
4. **ValidationLib scheme check shared** (`_requireScheme` for
   ciphertext + tracklist URIs; same checks, same order, same errors).
5. **BavMoveLib swap-pop shared** (`_swapPop` for owner/anchored/pin
   index removal; same state writes).
6. **StorageLedger prepay/auto-renew credit shared** (`_credit`: settle
   vesting, extend window + own tranche (20A), grace, state, exact
   pull). Events unchanged and in the same order. The removed
   `vestingStart == 0` line was dead: `_settle` always sets it first.
7. **Registry:** `usdc` typed `IBavUsdc` directly (15 casts removed,
   unused `IERC20` interface deleted); `minPinPrice()` returns the
   locked `MIN_PIN_PRICE` constant instead of an immutable copy
   (constructor still rejects any other value; selector and value
   unchanged, mutability view->pure); single-use `_createTrack` inlined.

## Tried and reverted (measured worse)

- Moving duplicated Core/Trade helpers (`_track`, `_pay`, quotes, ...)
  into BavMoveLib: storage-reference-returning library helpers inline
  at every call site — CoreLib 23,455 / TradeLib 22,714, total worse.
  The duplication is load-bearing; do not "clean it up".
- Registry `public` -> `external`: +611B, over EIP-170 (24,634).
- Campaigns settle/seller dedupe: +19B. Campaigns file left untouched
  (also dormant: never deploy/wire, ruling stands).

## Optimizer-runs option (not adopted)

`optimizer_runs=1` on the shrunk source: deploy-set total 82,683
(another -769B; registry 23,954, margin 622). Not adopted: 200 runs is
the locked deployment setting and favors fan runtime gas over one-time
deploy bytes. It is a one-line `foundry.toml` change if ever wanted,
with a fresh size/gas check.

## Verification (full review)

- `forge build --sizes` exit 0, sizes above; size gate margin >500B
  holds (591B).
- `forge test --fuzz-seed 42`: **111/111 passed**, 23 suites, incl.
  invariant (64 runs) and `testSizeGateMarginOver500`.
- App tests exit 0; Worker **175 passed**; key-server **40/40**;
  e2e-staging **22 passed**; vendor-SRI 175 assertions;
  key-envelope 34 passed.
- ABI: registry/ledger/identity/campaigns selector-identical to
  baseline (only `minPinPrice` view->pure and `usdc` internalType
  label). Library ABI changes are the internal/dead removals above;
  libraries are plumbing, not a public surface.
- Secret scan of diff: clean (only `private` visibility keyword).
- Slither: not run — local install broken (`ModuleNotFoundError`);
  CI flags are in `.github/workflows/ci.yml` for the push.

## Deployment consequence — read before adopting

The five libraries already reported deployed on Polygon
(CoreLib/QuoteLib/ValidationLib/MoveLib/TradeLib) are the **old**
bytecode. Adopting this shrink means **redeploying the libraries**
(new addresses, gas again) and linking the registry against the new
ones; the old library addresses are abandoned. Registry, storage
ledger, and profile identity are not yet deployed, so they shrink for
free. QuoteLib is byte-identical in size and source-unchanged, but
Core/Trade link Move/Validation, so the set must be redeployed and
relinked as a set (except QuoteLib, which nothing changed — it can be
kept if its on-chain code is verified first).

Alternative if redeploying libraries is not wanted: keep the deployed
libraries and adopt only the registry/ledger changes — but the
registry links Core/Trade, whose source changed, so that path needs
the old Core/Trade source for the registry build. Cleanest is the
full shrunk set, redeployed once, then the existing deploy order:
QuoteLib (keep or redeploy) -> ValidationLib -> BavMoveLib ->
BavCoreLib -> BavTradeLib -> RegistryV2 -> BavStorageLedger ->
BavProfileIdentity. No campaigns. A fresh linked-bytecode deploy pack
must be generated from these artifacts after the new library
addresses exist (artifacts in this package carry the link
placeholders).
