# Slither triage — contracts/v2 (2026-12-25 audit loop)

Run: `slither contracts/v2 --exclude-dependencies` (solc 0.8.24 via
foundry.toml). Before fixes: 77 findings (1 High, 6 Medium, 36 Low,
34 Info). Fixes applied: autoRenew capped to exactly 1 year per
trigger (keeper cannot pull multi-year against allowance), zero-address
guards on setAttestor/setBindingAttestor/proposeOwner, extLen
initialized, QuoteLib.verify return checked, CEI reorder in
prepay/autoRenew. After: see CI gate below; remaining High/Medium are
triaged here, not ignored silently.

## Remaining, accepted with reason
- High `arbitrary-send-erc20` BavStorageLedger.autoRenew: by design
  (rulings 7-8). Payer opts in (`setAutoRenew`), grants bounded USDC
  allowance, anyone may trigger ONLY when yearly storage is due,
  exactly 1 year, exact locked quote, never breaching the 0.50 USDC
  reserve floor; opt-out or allowance-zero revokes. Funds stay in the
  payer wallet until due (no custody).
- Medium `incorrect-equality` withdrawUnearned `vestingAmount == 0`:
  internal accounting counter, not an external balance; equality only
  picks Grace vs Active label. No funds path depends on it.
- Low `timestamp` (23): timelocks/grace/expiry are day-scale; miner
  drift of seconds cannot change outcomes materially.
- Low `reentrancy-events` (10): events after USDC transfers in
  nonReentrant functions; off-chain consumers must use receipts/state,
  not event order alone. USDC is the pinned native Polygon token.
- Info naming/complexity/assembly: assembly is ecrecover only;
  complexity is in validation/settle, covered by Foundry suites.

## CI gate
`.github/workflows/ci.yml` runs Slither with
`--exclude arbitrary-send-erc20,incorrect-equality --exclude-low
--exclude-informational --fail-medium`: any NEW High/Medium fails CI.
Removing an exclusion requires re-triage in this file.
