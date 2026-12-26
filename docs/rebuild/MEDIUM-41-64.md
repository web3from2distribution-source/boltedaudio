# Medium 41-64 disposition (from HEAD 3f1f031)
Luna critical 13-18 untouched/separate. No clone/gas/deploy. Original GitHub only.
Baseline forge: 83/84, pre-existing fail testStorageEdges (high 19). After: 87/88, same sole fail (+4 new medium tests). Registry runtime 24493, margin 83 (was 101).

## Fixed in code
- 41 NotMintReady error replaces BadQty for mintReady gate (BadQty kept for qty).
- 42 Sponsor/reserve events indexed (h, sponsor/funder); 45 adds NeverDeleteReserveSpent(indexed h,to,amount).
- 43 quotePrepayFor(h,bytes,years) quotes lockedPricePerByteYear[h] (fallback current); UI must use it once locked. App v2 wiring still gated by critical 17.
- 52 prepay bounds: years 1..100, bytes 1..1e12, enforced in quotePrepay, quotePrepayFor and prepay (BadAmount).
- 56 USDC code/decimals/address are deploy read-backs only: ctor checks broke etched/legacy mocks (decimals call: 13 suites; code-length: 57 tests) so both were reverted to keep no-break. Verify decimals()==6 and exact Polygon USDC at deploy prep (critical 13-16).
Tests: test-foundry/BavMedium41To64.t.sol (43/52, 44, 45, 46) 4/4.

## Verified already / by design (no logic change, would break rulings)
- 44 sponsorOf is takeover-only: set only when a non-payer prepays a committed, expired entry (SponsorRecorded). Active entry: non-payer top-up reverts. Test pins this.
- 46 deletionEligible never-prepaid (paidUntil=0) is false forever. Test pins this; worker must not delete unknown hashes.
- 47 hash version: mintReadyVersioned(h, registryVersion, attestorEpoch); re-commit requires same manifest+bytes, stale mintReady expires. Re-upload = new contentHash or same-manifest re-commit only.
- 48 cover copy in app: cover is token image only, never master/animation_url.
- 51 markCommitted bytesStored/manifest mismatch reverts BadAmount; attestor cannot restate size on re-commit.
- 53 ledger owner is pinned treasury constant, no transferOwnership by design. 54 deploy read-back: owner()==treasury, registry treasury/owner/storageLedger/usdc.
- 55 setCommissionRouter set-once, requires code + registry() back-pointer; rotation is timelocked propose/execute, not silent replace.
- 57 app enforces Polygon 137 (ensurePolygon, switch prompt) before tx.
- 58 ValidationLib.requireCoverURI: https/ipfs only, length bounds, rejects .boltenc and quotes/backslash/space/control.
- 59 sample: hearSample requires tradable track; entitlement hasHeardSample is separate from storage state, sample key release stays gated (high 29).
- 60 send/transfer fee routes treasury+artist per fee schedule; it does not fund storage reserve (high 26 routing decision separate, not changed here).
- 61 pin is pause/tradable-gated; unpin always free (exit must never trap). 62 anchor/revoke allowed during pause/ExportOnly (recovery of own pattern). 63 registerProfile allowed during pause (free, no funds; auto-profile must not brick recovery).
- 64 indexer: consume SponsorRecorded in log order; sponsorOf is latest takeover sponsor, not first payer; reserve balance = Funded - Spent events per indexed h.

## Gated, not claimed fixed
- 49 grace countdown UI, 50 ExportOnly export flow, 43 app display: app has no v2 storage UI yet = critical 17, separate Luna work. Contract views exist (quotePrepayFor, grace/deletionEligible, storageState); do not fake UI wiring here.
- Deploy read-backs (54/55/56 exact addresses) belong to deploy prep, critical 13-16 separate; no deploy/gas in this pass.
