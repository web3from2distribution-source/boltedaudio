# Exodus line reconciliation (autopilot seal, 2026-12-25)

Luna line (this branch) vs origin/main (Exodus line): merge base
`d095112`, Luna ahead with rulings 7–74 sealed, origin ahead 147
commits. **Do not merge blindly, do not force-push.** Push is
non-fast-forward until Mr. Redd chooses the push path (new branch /
reset origin to Luna line / merge commit) — that choice is his word,
not autopilot.

## Ported (consistent with Mr. Redd's rulings)
- Prepay bounds years 1..100, bytes 1..1e12 (Exodus Medium 52).
- Locked storage price per contentHash + `quotePrepayFor`
  (Exodus Medium 43; prospective pricing, cf. ruling 12A).
  Expired-claim takeover resets the lock (44A anti-squat).
- Indexed events / exact receipts already present (49A).
- Collection/store visibility already present (pinned/own only).

## Rejected (conflict with decided rulings)
- Storage prepay-before-mint gate (`mintReady` registry wiring),
  $0.45/GB/year locked-first-year, grace cycling economics —
  conflicts 39B no storage limit/gate, 27-revised rate-only,
  7–8 reserve auto-pay, 44A claim expiry.
- Commission campaigns / slot router economics — 41C no campaigns,
  resale/P2P is the commission sale.
- CREATOR-pinned owner/treasury, account-gate-every-creation —
  conflicts 42A multisig + timelocks, any-BAV-NFT entry.
- Takedown/freeze revoking paid playback — 34B/10A never revoke.
- Exodus numbering 41–64 is a different list from Luna rulings
  41–64; do not conflate.

## Push-ready stack (local, no push/deploy/gas without Mr. Redd)
Rulings 9–65 + residuals 52/54/70 + this port, each commit full
proof (`npm run proof` exit 0). Deploy still gated: Exodus
re-review of reconciled line, staging, masterkeys, deploy word,
V2 flip addresses + library deploy/link, ENTRY_REQUIRED +
PUBLIC_BASE_URL at deploy, fiat provider escrow wiring (43A).

## Merge 2026-12-25 (Luna 3a6cde4 + Exodus origin/main)

29 conflicts resolved in favor of Mr. Redd's rulings (Luna line): contracts, app, worker, terms, deploy docs, proof scripts. Exodus-only additions kept: docs/rebuild summaries, PROOF-LOG, PDF workflow. Exodus-only tests removed because they target Exodus APIs rejected by rulings (createAccount, mintReady storage gate, FeeSchedule constructor, collection/store UI): BavCreatorGate, BavGaps47, BavMedium41To64, BavRulings6To12, BavStorageRuling5High, app-collection-store, app-pending-sync. Consistent Exodus items were already ported in 3a6cde4 (prepay bounds, locked storage price).
