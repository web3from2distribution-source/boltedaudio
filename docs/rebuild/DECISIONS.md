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
| D-STORAGE-REFUND | Refund scope | Unused pre-commit only | Committed refund needs retention funding replacement |
| D-ENTRY-MASTERKEY | Masterkey existence/scope | Enter/sample only, never key | Wider scope = silent ownership equivalent |
| D-URI-SCHEMES | Ciphertext URI schemes | https://, ipfs:// + .boltenc | New scheme = library version |
| D-BINDING | Binding attestor required? | Optional until set, then required; unattested labelled | Attestor key custody/rotation plan needed |
| D-RATE-* | Quotas (tracks/day 20 on-chain; upload/sample/play/catalog TS defaults) | REST.RATE values | Tune from staging abuse data |
| D-PIN-FLOOR | Minimum pin/campaign price | $0.01 (10,000) immutable param | Zero-price pins re-open spam/commission rounding |
| D-EXPIRY | Campaign expiry=0 meaning | No expiry, deliberate | Forbid 0 if campaigns must always end |
| D-PAUSED-EXIT | Exit send fees while paused/frozen/delisted | Waived, exitWaived event | Charging exit fees may trap owners without USDC |
| D-REMEDY | Delist/freeze refund, notice, appeal | reasonHash + appeal record only | Funding source + window + adjudicator needed |
| D-IDENTITY-NAME | Name claim rule + normalization | First claim, holder release; normalization app-side (risk named) | Confusable-name policy needed pre-launch |
| D-TRACKLIST | Private tracklist promise | Disclosure only; encrypted title/desc option | Promising privacy needs on-chain redesign |
| D-CAP | 2 GiB vs 2 GB, streaming hash, 512 MiB threshold | bav-1-6 pins GiB (carried) | Storage pricing depends on cap |
| D-NODE | Node parity vs retire | bav-1-6: parity or explicit retire | Silent divergence is the failure mode |
| D-CANONICAL | Canonical registry/campaigns pair | UNPROVEN — blocker | Catalog pin + verification pack wait on this |

Approval routing note: per room rule, approval requests go to Luna to
decide if possible, naming options/evidence/risks; held packages/keys/
private numbers still need Mr. Redd's explicit release. This package
contains no keys/secrets and releases nothing.
