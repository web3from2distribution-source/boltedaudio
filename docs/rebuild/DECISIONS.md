# Named decisions — policy unknown, defaults are package defaults only

None of these is owner-approved. Each needs a ruling before deployment;
the code default is stated so the ruling is a yes/change, not a blank page.

| ID | Decision | Package default | If changed |
|---|---|---|---|
| D-FEE-PIN | Fee schedule hard-pinned $0.01×5 | Revert unless all 10,000 | FEE_VERSION bump + new deployment pack |
| D-QUOTE-TTL | Quote receipt lifetime | 600s (TS) | Longer = more stale-price risk |
| D-CHARGEBACK | Payment rails | USDC-only, hold 0 days | Card rails require escrow+revocable session first |
| D-CHARGEBACK-LOSS | Post-release chargeback loss | Undecided (named) | Artist/treasury pro-rata vs platform reserve |
| D-STORAGE-PRICE | Storage price/byte/year, who pays | Ledger param, payer = prepay caller | Subsidy changes ledger funding proof |
| D-STORAGE-GRACE | Grace length + rights | 90d, sell/play continue | Shorter grace = owner harm risk |
| D-STORAGE-EXPIRY | ExportOnly rights | No new sales, owners play/export, never delete | Any delete option breaks never-delete promise |
| D-STORAGE-REFUND | Refund scope | Linear vesting: payer withdraws unearned any time, owner/attestor claims earned; no burn/forever lock | — |
| D-ENTRY-MASTERKEY | Masterkey existence/scope | Enter/sample only, never key | Wider scope = silent ownership equivalent |
| D-URI-SCHEMES | Ciphertext URI schemes | https://, ipfs:// + .boltenc | New scheme = library version |
| D-BINDING | Binding attestor required? | Optional until set, then required; unattested labelled | Attestor key custody/rotation plan needed |
| D-RATE-* | Quotas (tracks/day 20 on-chain; upload/sample/play/catalog TS defaults) | REST.RATE values | Tune from staging abuse data |
| D-PIN-FLOOR | Minimum pin/campaign price | Pin fee $0.01; minimum price $0.45 (450,000) across board, locked | — |
| D-EXPIRY | Campaign expiry=0 meaning | No expiry, deliberate | Forbid 0 if campaigns must always end |
| D-PAUSED-EXIT | Exit send fees while paused/frozen/delisted | Waived, exitWaived event | Charging exit fees may trap owners without USDC |
| D-REMEDY | Delist/freeze/pause remedy | Paid playback/entry never revoked (commerce stops only), so no refund owed; reasonHash + appeal record | — |
| D-IDENTITY-NAME | Name claim rule + normalization | First claim, holder release; normalization app-side (risk named) | Confusable-name policy needed pre-launch |
| D-TRACKLIST | Private tracklist promise | Disclosure only; encrypted title/desc option | Promising privacy needs on-chain redesign |
| D-CAP | 2 GiB vs 2 GB, streaming hash, 512 MiB threshold | bav-1-6 pins GiB (carried) | Storage pricing depends on cap |
| D-NODE | Node parity vs retire | bav-1-6: parity or explicit retire | Silent divergence is the failure mode |
| D-CANONICAL | Canonical registry/campaigns pair | UNPROVEN — blocker | Catalog pin + verification pack wait on this |

Approval routing note: per room rule, approval requests go to Luna to
decide if possible, naming options/evidence/risks; held packages/keys/
private numbers still need Mr. Redd's explicit release. This package
contains no keys/secrets and releases nothing.

## Exodus fix-first (2026-12-24, local, not deployed)
- Owner: two-step transfer on registry/storage/identity; deploy owner should be a multisig.
- Router: initial set at deploy, rotation timelocked 2 days + public proposal event; campaigns router enforces buyer == caller.
- Indexes: owner-token and pin-bucket indexes; collection/entry/pinned/settle never scan total tokens.
- Self-dealing: artist fee leg never waived (routes to treasury when payer is artist); buyer=affiliate and affiliate=seller/artist revert. Creator mint price identity ($0.01/copy) is not a fee waiver and stands.
- Badge: verified drops on rename/metadata change/release.
- Anchor: app proof-checks WOTS line locally before anchoring; standing signature NEVER goes on-chain (Exodus re-review item 8 — public calldata would publish the unlock line). Owner-only plain anchor; wrong pattern only self-locks, playback still needs real line + wallet signature.
- Sync: explicit per-wallet consent before background sync; pending-sync marker until explicit reprint/download. No surprise gas, no silent stale file.
- Resume: parts bound to sessionId+uploadIds in Worker state, session claims, and app persisted binding; stale multipart tokens/parts rejected/discarded.
