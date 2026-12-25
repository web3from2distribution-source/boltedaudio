# E2E matrix (layout 28) + Campaigns verification pack (layout 27)

Status: matrix defined, NOT run. Requires staging browser/server/chain +
canonical addresses. Sim/compile evidence is in logs/ and is not E2E.

## E2E rows (each: setup → action → exact expected)
| # | Area | Expected |
|---|---|---|
| 1 | Creator single mint $0.25 track | Paid $0.01, back $0, net $0.01 + gas separate; MintReceipt matches |
| 2 | Artist bulk 100 / fan bulk 100 | $1.00 / $26.00 + gas; both succeed; app qty >100 blocked; contract quote 10,000 allowed, 10,001 reverts BadQty; large single tx may exceed block/RPC gas |
| 3 | Quote receipt | Price change / split-swap / stale / wrong chain → revert, UI requotes |
| 4 | Front-run single mint | FirstId revert, pattern not bound to wrong token, requote path |
| 5 | No-signature mint/buy/send | NO_WOTS_SIGNATURE before prompt, nothing sent |
| 6 | Sample | Fan first pays code0, repeat code2 free, artist code1; UI names each |
| 7 | Key-file alignment | matched/missing/extra/mismatched/locked/wrong-wallet each block correctly |
| 8 | Recovery | Lost file → new seed → anchorBatch → play OK; old line denied |
| 9 | Entry gate | Non-holder play/key denied; gifted owner plays after re-anchor; masterkey no key |
| 10 | Upload 1–6 | Commit hang, two tabs, refresh resume, orphan sweep dry-run, cap boundaries |
| 11 | Video | MP4 faststart + non-faststart warn; seek large file; corrupt piece no play |
| 12 | URI truth | Plain URI / zero hash / FLAC / no cover direct-call reverts |
| 13 | Catalog | Wrong registry banner blocks buy; indexer lag >64 blocks stale banner |
| 14 | Tracklist | Non-holder enumeration matches leakage disclosure exactly |
| 15 | Pin/campaign | 0/1-wei pin reverts; no-inventory campaign reverts; expired direct+affiliate revert; rate cut below joined floor reverts |
| 16 | Paused/frozen exit | Send/unpin/anchor succeed fee-waived; mint/pin/buy/sample blocked; canPlayReason named |
| 17 | Storage | Prepay→commit→grace→ExportOnly; sweep never deletes committed; refund pre-commit only |
| 18 | Chargeback (if card) | Unlock→chargeback→session revoked, escrow clawback, repeat play denied |
| 19 | Identity | Spoof name taken reverts; unverified badge absent; address-first display |
| 20 | Rate/abuse | Burst upload/mint/sample/catalog hits quota with retry-after |
| 21 | Mobile | iOS/Android MetaMask: connect/switch/quote/prompt/background-return, no stacked prompts |
| 22 | Scrub | Corrupt piece quarantined, .bak repair, re-scrub OK, attestation recorded |

## Campaigns PolygonScan verification pack (layout 27)
Known from prior evidence (not re-verified here): campaigns
`0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63`, Blockscout verified reported;
best-evidenced registry `0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd`
exact-match spot-check only; canonical pair UNPROVEN; public repo says not
deployed / zero placeholders (conflict unresolved).
Owner/browser steps to close it:
1. PolygonScan + Blockscout pages for both addresses: source verified?
   compiler version, EVM, viaIR, optimizer runs, constructor args.
2. Read getters: campaigns.registry(), registry.commissionRouter(),
   fees/fee version, treasury, owner; confirm they point at each other.
3. Bytecode: deployed runtime hash vs local build from stated commit
   (d095112f) with recorded settings; exact match or named diff.
4. Event history: CommissionRouterSet, first CampaignCreated, SlotBought.
5. Record results + screenshots/URLs in repo; only then pin catalog
   (registry, chainId 137, feeVersion) and update README deployed wording.
Until then: UNKNOWN stands; do not claim verified/canonical/live.
