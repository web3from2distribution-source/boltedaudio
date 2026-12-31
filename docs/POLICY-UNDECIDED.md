# BAV policy items still undecided (Mr. Redd's call)

Implemented decisions are NOT reopened here: no admin takedown (34B),
explicit label only (35B), unlimited catalog + no storage limit/gate
with per-wallet rate limits (27-revised/39B), duplicate display names
with wallet-as-identity (40C), flat batch send fee (24B),
server-decrypt/watermark streaming (13), prospective pricing (12A),
owned playback never revoked (10A).

## Rulings 41–50 (medium, policy)
- 41 DECIDED 41C: no commission campaigns; resale/P2P is the manual
  commission sale. App never wires the campaigns router.
- 42 DECIDED 42A + 2026-12-27: 2-of-3 multisig owner (Safe/signers
  signers/attestor/Safe recorded in deploy/owner-config.json; Safe supplied 2026-12-29, unverified) + timelocks (router/attestor/payee/
  pricing rotations delayed + public; treasury/USDC/fees immutable;
  pause/freeze emergency-only, never revoke owned playback).
- 43 DECIDED 43A + crypto-only launch ruled 2026-12-27: crypto
  instant/final at launch; Stripe/PayPal/Plaid/card stub dormant,
  provider NOT a launch blocker. Future fiat proceeds escrow until
  dispute window closes, chargeback refunds from escrow.
- 7-8 DECIDED: wallet reserve above 0.50 USDC + 3 POL, exact minimum
  one last app transaction then mandatory top-up lock, MetaMask swap
  unaffected, no custody; storage auto-renew opt-in + allowance,
  due-only, reserve floor preserved.
- 44 DECIDED 44A: unverified storage claim expires in 7 days and is
  reclaimable (unearned credited pull-pattern to prior payer, residual 2; committed storage non-refundable); attestor-verified committed manifest
  makes claim permanent. Storage itself exists/unlimited per 39B.
- 45 DECIDED: sample mandatory (app + V2 contract ciphertext sample
  required); supply artist/unlimited.
- 46 DECIDED 46B: $0.45 minimum, no price cap; market decides.
- 47 DECIDED/redundant: regenerate WOTS key file (REPLACE) + Sync
  re-anchors fresh line; tombstoned old line never reusable.
- 48 DECIDED 48C: no verified badge/verifier; duplicate names allowed,
  wallet-linked profile is identity.
- Entry DECIDED: at least one anchored BAV NFT of ANY work enters;
  invite work/creator bypass only.
- 49 DECIDED 49A: exact receipt breakdown — FeeBreakdown legs are
  amounts actually moved (self-legs 0, artist-leg redirect counts as
  treasury, affiliate commission its own leg), legs sum to total ==
  payer delta; MintReceipt gross/back/net exact.
- 50 DECIDED 50A: retire V1 at flip — app reg* adapter + worker/node
  REGISTRY_V2 flag speak V2 shapes; flip is one commit (app flag +
  address, Worker REGISTRY_V2="1" + BAV_ADDRESS together). No V1
  cover-history claim before flip.

## Medium residuals — sealed on autopilot (2026-12-25)
- 52 DECIDED: public ciphertext `/media` stays public (content-
  addressed, useless without server-held key, URI permanence/export),
  per-IP egress rate cap + immutable cache. Covers public as before.
- 54 SUPERSEDED by living-work 5B (2026-12-26): sample may update
  after registration; every change in sample history + on-chain
  SampleChanged. 6B cover/tracklist same. 7A creator pays added
  storage (1yr at unified $0.45/GB-year, MB-ceil/$0.01-min parity
  quote, escrowed in BavStorageLedger — residuals 3/4); buyers/owners
  never pay for updates. Cover replacement is storage-charged too
  (audit fix 5; presentation fix, allowed while frozen, 9A). Declared
  storageBytes/duration must be attestor/worker-verified against
  actual stored bytes before signing. Storage-ledger in/out/grace
  ruled 2026-12-27 (90 days, locked on-chain); ledger deploys with BAV (ruled 2026-12-27).
- 58 Host binding: set PUBLIC_BASE_URL at deploy (documented in
  wrangler.toml); custom domain choice is the operator's.
- Entry gate activation: ENTRY_REQUIRED flip at deploy (any BAV NFT;
  ENTRY_TRACK_ID optional invite-work/creator naming).
- Exodus line reconciliation: see docs/EXODUS-RECONCILE.md — approved
  items ported, conflicting economics rejected by rulings above.

## Low / legal
- 65 DECIDED 65A: terms published docs/TERMS.md + app HowTo 15 —
  uploader liable/indemnifies, no admin takedown (34B), buyer
  play/resale license (no download/copyright), artist tax (no crypto
  withholding), crypto final, fiat escrow chargeback refund (43A).
- 70 DECIDED: no listening-history endpoint/table. Watermark trace
  only (watermark id, wallet, contentHash, sample flag, time),
  1-year retention, expired pruned, operator query only (D1/file),
  disclosed in TERMS + app HowTo 15.
- Privacy notice: permanent on-chain records (warned in app HowTo 13),
  D1 records incl. watermark traces above, storage_events bookkeeping.
- Single-operator custody of server key (18A per-artist envelope +
  rotation implemented; KMS/threshold is a later decision).


## Living work (rulings 1-4, 2026-12-26)
Creator may append parts in creator order or replace a part; existing
owners gain additions free and hear the newest sequence (same token/WOTS
line). Replaced hashes stay in permanent PartReplaced history and remain
claimed in trackByContent; there is no delete. Shuffle/repeat are
playback-only. Prospective price floor: $0.45 and a penny per current
minute (createTrack now takes durationMinutes; attestation digests bind
it). Deploy/app/worker/node ABIs must flip together with this ABI.

## Audit loop 2026-12-27 (deploy-readiness)
- 12A extended: setSample/setTracklist plain paths revert once an
  attestor is set; setSampleAttested/setTracklistAttested bind
  creator/action/track/hash/URI/storageBytes (BAV-UPDATE-ATTEST-v1,
  single-use). Declared storageBytes can no longer be under-declared
  to dodge the 7A charge once attestation is live.
- 16A: V1 genesis attestation digest binds the V1 id
  (BAV-V1-GENESIS-v1); a genesis attestation cannot claim another
  creator's V1 work.
- Governance proposals expire 7 days after eta (binding attestor,
  storage-ledger attestor/earnedPayee/pricing); storage-ledger
  executeAttestorRotation zero-pending bug fixed.
- Repair pass 2026-12-27 (code-fixable blockers):
  - Attestor signing flow BUILT: Worker POST /attest signs only
    stored-media-verified facts (record artist, manifest commit,
    storageBytes = manifest container bytes, durationMinutes =
    ceil(probed seconds/60) from commit-time probe: WAV/MP4-mvhd/
    MP3-Xing exact; inexact/absent probe fails closed unless
    operator sets ATTESTOR_ALLOW_UNPROBED=1). App routes genesis/
    add/replace/sample/tracklist through attested paths whenever
    on-chain bindingAttestor is set. Tracklist text stores on the
    Worker (POST /tracklist, content-addressed) so bytes verify.
    Still external: attestor wallet generation + ATTESTOR_PRIVATE_KEY
    secret + setBindingAttestor at deploy.
  - Storage ledger pricing is ruling 76 (on main dfaee28, kept
    over the local scaled-quote repair): pricePerMbYear = 450
    micro-USDC per decimal MB-year = $0.45/GB-year, $0.01/year
    minimum, prospective rate, committed prepayments non-refundable
    (expired-uncommitted takeover unearned is pull-credited).
    Unified 2026-12-27 + residual 3 parity 2026-12-30: registry
    quoteStorage == ledger quotePrepay(bytes,1) exactly; residual 4:
    registry charges escrow as committed ledger entries (ledger
    deploys before registry, bound in registry constructor, app
    approves ledger; vesting origin-fixed floor-linear, residual 1). Grace ruled 2026-12-27:
    90 days (7776000s), constructor/setPricing reject other values;
    Active->Grace->ExportOnly, never delete. Owner ruled 2-of-3
    multisig; signer/attestor addresses recorded; Safe address supplied 2026-12-29 (unverified, verify owners/threshold before handoff). Five library addresses reported 2026-12-29 PROVEN WRONG on Polygon 2026-12-30; NO V2 library or contract deployed; Option A void; clean restart deploys all 8 in order.
    Ledger deploys with BAV (ruled 2026-12-27).
  - Config defaults wired: PUBLIC_BASE_URL set to live Worker
    origin in wrangler.toml; ENTRY_REQUIRED/REGISTRY_V2 flip only
    in the one-commit V2 flip (values in V2 directions).
  - Fiat escrow policy + fail-closed /fiatCheckout stub built
    (escrowState, operator dispute windows) and ruled dormant for
    crypto-only launch 2026-12-27; provider is post-launch only.
- Still open (genuine blockers): verify Safe owners/threshold, deploy all 5 libraries + Registry/ledger/identity from clean-restart pack with byte-exact verification, attestor /attest check, browser staging, wiring + flip. Fiat provider is not a blocker. (Exodus review excluded by
  Mr. Redd 2026-12-27 for current BAV sequence.)
