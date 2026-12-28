# BAV rulings ledger — settled 2026-12-27 (Mr. Redd)

Everything settled on 2026-12-27, recorded as rulings up to deploy time.
Code is ready; deploy waits only on the blockers at the bottom.
No deploy, gas, or Exodus review in the current sequence.

## Rulings

- **R-2026-12-27-1 Storage rate unified: $0.45/GB-year.**
  Registry `quoteStorage` (living-work 7A creator charge) and the
  storage ledger (ruling 76) are the same rate: 450,000 micro-USDC
  per 1e9 bytes, ceiling, $0.01/year minimum on the ledger,
  prospective, non-refundable. The earlier $0.60 7A rate is retired.
  Landed on main `988afe4`.
- **R-2026-12-27-2 Storage grace: 90 days, locked.**
  `STORAGE_GRACE_SECONDS = 90 days` (7,776,000s). Constructor and
  `setPricing` reject any other grace — grace is ruled, not
  governable. Active → Grace → ExportOnly, never delete.
  Landed on main `e99ef91`.
- **R-2026-12-27-3 Owner: 2-of-3 multisig.**
  Registry, storage ledger, and identity end owned by a 2-of-3 Safe.
  Single-key owner is never final: deploy/wire → `proposeOwner(Safe)`
  → Safe `acceptOwnership` (2-of-3) on all three → verify
  `owner() == Safe` before flip. Safe + 3 signer addresses are TBD
  placeholders in `deploy/owner-config.json`; none invented.
  Landed on main `e99ef91`.
- **R-2026-12-27-4 Crypto-only launch.**
  USDC/POL wallet payments at launch, instant/final. Fiat
  (Stripe/PayPal/Plaid/card) stub stays dormant and fail-closed;
  a fiat provider is NOT a launch blocker and is a separate
  post-launch decision. The escrow rule (hold until dispute window
  closes, chargeback refunds from escrow) still binds any future
  fiat window. Landed on main `24722df`.
- **R-2026-12-27-5 Storage ledger deploys with BAV.**
  `BavStorageLedger(usdc, 450, 7776000)` is step 7 of the deploy
  set, wired and ownership-handed to the Safe with the registry —
  not a later add-on. Landed on main `12d797e`.
- **R-2026-12-27-6 Control panel: one panel for every app.**
  The DBPrecept Clearing House control panel is a separate private
  repo (`web3from2distribution-source/bav-control-panel`). It is
  the control panel for every app controlled by the DBPrecept
  smart-contract Clearing House; each released app gets a new tab.
  Read-only monitoring + emergency-only controls (freeze
  sales/updates; attestor/payee/pricing proposals via 2-of-3 +
  timelock). Never: takedown, edit creator work, revoke owned
  playback, move user funds — absent by construction, tested absent.
- **R-2026-12-27-7 No Exodus review in the current sequence.**
  Mr. Redd directed the current BAV sequence "without the review
  from exodus" (2026-12-27). Exodus re-review is not a deploy
  blocker unless he reverses this. Held Exodus products stay held.
- **R-2026-12-27-8 Repair landed, proof green.**
  Attestor signing flow, attested sample/tracklist, V1-bound genesis
  digest, and governance 7-day expiry landed on main `ea01784`;
  CI including Slither gate and Pages green. `REGISTRY_V2` stays
  false until the one-commit flip at deploy.

## Deploy blockers (only these remain)

1. Safe address + 3 signer addresses (2-of-3) — Mr. Redd supplies.
2. Attestor wallet + `ATTESTOR_PRIVATE_KEY` secret +
   `setBindingAttestor` at deploy.
3. Real browser/MetaMask staging on the exact landed commit
   (upload, attested register, mint, watermarked play sequence,
   add/replace/sample/tracklist, gift/Sync, entry, reserve).
4. Mr. Redd's exact deploy word.

Not blockers: fiat provider (R-4), Exodus review (R-7), storage
rate/grace/ledger scope (R-1, R-2, R-5 — all ruled and landed).

## Deploy order (when the word is given)

Remix/browser route, Polygon mainnet, stop at mismatch:
QuoteLib → ValidationLib → BavMoveLib → BavCoreLib → BavTradeLib →
RegistryV2 → BavStorageLedger. No campaigns contract/router.
Verify, smoke test, Safe ownership handoff on registry/ledger/
identity, then one-commit app/Worker/node flip
(`REGISTRY_V2`, addresses, `ENTRY_REQUIRED=1`) and retire V1.
