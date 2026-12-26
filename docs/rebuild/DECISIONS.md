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
| D-REMEDY | Delist/freeze/pause remedy | **Ruling 10A (Mr. Redd 2026-12-25): owned playback never revoked, no incident lever** (commerce stops only), storage linear vesting, committed media never deleted | — |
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

## Ruling 12A — price (Mr. Redd, 2026-12-25, local c6329e4 line)
Creator-set price, prospective only: `setPrice` (artist only, $0.45 floor)
changes the price for NEW mints; existing copies keep immutable
`tokenMintPrice` snapshot (list price at mint; creator copies snapshot
list price though creator pays $0.01 fee only) and any pin price.
`TrackPriceChanged(trackId, old, new)` emitted; outstanding quotes die
via receipt price binding. Floors unchanged: $0.45 = 45 min × $0.01/min
register/set/pin/campaign; pin fee $0.01. App HowTo states prospective
rule; app set-price UI rides the V2 flip (REGISTRY_V2=false, live V1 ABI
unchanged). NOTE head divergence: Exodus line f4f6cf6/f05b0fd is NOT this
line; reconcile before push/deploy. No push/deploy/gas in this change.

## Rulings 11A + 10A — sponsor/hash, owned play (Mr. Redd, 2026-12-25)
- **11A sponsor/hash:** sponsorship, when an operator enables it
  (`SPONSOR_GAS_ENABLED=1` + `SPONSOR_MAX_GAS_WEI` cap + registry set,
  else fail-closed), covers Polygon **gas only** for `createTrack`.
  Never work price, platform fees, sample/pin/send, or storage — USDC
  stays exact and separate (`usdcCovered: "0"` in the authorization).
  Hash-bound + manifest-last: `POST /sponsorGas` issues a 600s token
  only after the upload manifest (written last) is committed and
  manifest sha256 == recorded ciphertextHash for that contentHash and
  artist wallet; token binds wallet/chain 137/registry/action/
  contentHash/ciphertextHash/manifestHash/cap. `POST /sponsorGasCheck`
  revalidates token + manifest/record binding at spend time. Any
  missing/mismatched hash, stranger wallet, or uncommitted manifest =
  no sponsorship (fail-closed; self-pay gas remains available).
  Disabled by default; no paymaster/key is configured in this change.
- **10A owned play:** owned+anchored playback/entry is never revoked
  by pause/freeze/delist (all three at once included); they stop new
  commerce only. The Worker `KEY_RELEASE_INCIDENT_PAUSED` lever is
  **removed** (Mr. Redd: C "seems to be a bug waiting to happen") —
  no env/param/branch can pause owned-copy playback streaming.
  Storage: linear vesting (payer withdraws unearned, owner/attestor
  claims earned, no double claim), expiry = Grace -> ExportOnly,
  committed media never sweepable/deletable in any state.

## Ruling 9A — cover (Mr. Redd, 2026-12-25)
Cover is presentation only, never rights or unlock; fixability over
locked-forever, with permanence recorded. `setCover(trackId, coverURI)`
(artist only, cover URI truth-checked, same-cover reverts) changes ONLY
`coverURI` — contentHash, media/sample URIs, price, binding, pins,
tokens, anchors, canPlay/canEnter untouched; no remint, no new edition.
Allowed while paused/frozen/delisted (rights-issue fix lands even with
commerce stopped; owned playback still never revoked, ruling 10A).
Immutable history: `CoverChanged(trackId, creator, oldCoverHash,
newCoverHash, newCoverURI)` emitted at creation (old = 0) and every
change; hashes are keccak256 of the cover URI (uploaded covers are
content-addressed by sha256 name, so the URI binds image bytes), log
block timestamp is the change time. Buyers can prove the cover at
purchase from the log chain. App replace-cover rides V2 `setCover`
(REGISTRY_V2=false; live V1 `updateTrackURIs` path unchanged) and
HowTo states the rule. RegistryV2 runtime margin thin — flag Exodus;
head divergence vs Exodus line still needs reconcile before push/deploy.

## Ruling 13 — universal track-key extraction: D+watermark (Mr. Redd, 2026-12-25)
Server decrypts/streams segments; the raw track key NEVER reaches a
browser. `/play` and `/sample` (Worker + Node key server) run the full
alignment gate and issue only a short-lived bound stream session
(wallet, token/track, contentHash, sample flag, mediaType, per-session
watermark id derived from the session secret — never returned to the
client). `POST /stream` unwraps internally, decrypts piece by piece
(v2; legacy v1 whole-file), verifies SHA-256(plaintext) against the
bound hash before emitting (verify pass, then emit pass; skipped only
when the commit manifest recorded that exact verified hash), embeds
the watermark (MP4 free box / WAV LIST INFO + PCM LSB / MP3 ID3v1-style
trailer), and streams plaintext segments with no-store headers. The
app just presses Play — segments assemble into the temporary blob as
before, no extra user step, and the app refuses any response carrying
a raw key. Honest limits: playback can still be recorded (analog
hole); the watermark is a forensic trace for leaked copies, defeated
by re-encoding/metadata stripping. What is removed is permanent
universal-key piracy from one owner extraction. Server-key custody
(single key unwraps catalog) remains ruling 18.
