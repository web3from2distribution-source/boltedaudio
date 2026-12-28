# Bolted Audio V2 — Deployment Directions (Polygon mainnet, browser/Remix)

Status: prepared at merged line `8a87ef9` + audit fixes. NOT deployed.
Deploy only on Mr. Redd's exact deploy word. No step here authorizes gas.

## Compiler (exact, every file)
Solidity 0.8.24, optimizer ON runs 200, viaIR ON, EVM cancun
(matches foundry.toml; any difference breaks PolygonScan verification).

## Deploy order (libraries first — they are EXTERNAL, DELEGATECALL)
RegistryV2 bytecode contains link placeholders; deploying it unlinked
reverts/fails. Deploy and link in this order:
1. `QuoteLib` (contracts/v2/BavRestLibs.sol)
2. `ValidationLib` (same file)
3. `BavMoveLib` (same file; links ValidationLib)
4. `BavCoreLib` (same file; links BavMoveLib + ValidationLib)
5. `BavTradeLib` (same file; links BavMoveLib + ValidationLib; split so every library fits EIP-170)
6. `BoltedAudioValueRegistryV2` (links BavCoreLib, BavTradeLib, BavMoveLib, QuoteLib)
   Constructor: `(usdc, treasury, FeeSchedule, minPinPrice)` =
   - usdc `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` (native Polygon USDC)
   - treasury `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27` (pay wallet)
   - FeeSchedule `(10000,10000,10000,10000,10000)` — constructor rejects
     any other values
   - minPinPrice `450000` ($0.45) — constructor rejects any other floor
7. Storage ledger DEPLOYS WITH BAV (ruled 2026-12-27): `BavStorageLedger(usdc, 450,
   7776000)` and `BavProfileIdentity()`. Ledger price is ruled
   by 76: 450 micro-USDC per decimal MB-year = $0.45/GB-year,
   $0.01/year minimum, prospective rate, prepayments non-refundable.
   Unified 2026-12-27: registry quoteStorage (living-work 7A
   creator charge) is also $0.45/GB-year — one storage rate.
   Grace RULED 2026-12-27: 90 days = 7776000, locked on-chain
   (constructor/setPricing reject any other grace). Ledger is in the deploy set; no separate word needed. Worker storage bookkeeping
   (first GB free) is BAVIB-side accounting, never a gate (39B).
8. DO NOT deploy/wire campaigns: ruling 41C — no commission campaigns,
   resale/P2P is the manual commission sale. Never call
   `setCommissionRouter` at launch. `BoltedCommissionCampaignsV2` stays
   undeployed/unwired.

## Wiring after registry deploy (owner = 2-of-3 multisig, ruled 2026-12-27)
Owner config: deploy/owner-config.json — threshold 2, signers 3,
Signers recorded: 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27, 0x12c1cb2e979DDcE21330B48bB11db8e62F417150, 0xa5aEe6680F78250833A474e86597e22463c8E581; attestor 0x1215E8828EDFAcd908e862Ca15965C6966EB836E; Safe address TBD until created.
Deploy/wire with deployer, then proposeOwner(Safe) + Safe
acceptOwnership (2-of-3) on registry, storage ledger, and profile
identity; verify owner()==Safe on all three BEFORE app/Worker flip.
Single-key owner is never the final state.
1. Generate a fresh attestor wallet offline; `wrangler secret put
   ATTESTOR_PRIVATE_KEY` on the Worker; `setBindingAttestor(
   attestorWallet)` — initial set instant; later rotation
   timelocked 2 days (42A). Zero address reverts. From this moment
   plain create/add/replace/sample/tracklist revert on-chain and
   the app uses Worker /attest (stored-media-verified duration/
   bytes; exact probe required). Verify /attest answers before
   registering the workpiece.
2. Register workpiece (57 min, $0.57), mint masterkey deck.
3. `setEntryGate(workpieceTrackId)` — set-once. Entry = at least one
   anchored BAV NFT of ANY work; the named track only identifies the
   invite work/creator bypass.
4. Read back: `owner()`, `treasury()`, `usdc()`, `bindingAttestor()`,
   `entryTrackId()`, `commissionRouter()` must be `address(0)`,
   `paused()` false. Stop on any mismatch.

## App/Worker flip (ONE commit, same release, never flag without address)
- app/index.html: `REGISTRY_V2=true` AND `CONTRACT_ADDRESS` = V2 address.
- cloudflare/wrangler.toml: `REGISTRY_V2="1"`, `BAV_ADDRESS` = same V2
  address, `ENTRY_REQUIRED="1"`, `ENTRY_TRACK_ID` = workpiece id,
  `PUBLIC_BASE_URL` = live worker origin (host-poisoning guard).
- Node key server: `BAV_REGISTRY_V2` + address likewise.
- Server-key fingerprint read back unchanged before/after.

## Verify + smoke (same day)
- PolygonScan Standard-JSON verify libraries + registry; Sourcify too.
- Smoke with own wallet, small: upload → register → mint $0.57 →
  sample → pin → buy → play (watermarked stream, no raw key) → gift →
  Sync → entry check → reserve lock/top-up.
- Track-4 MP4 re-register on V2; do not duplicate-create on V1.
- Rollback: revert app/Worker vars to V1; V2 stays dormant, no funds move.

## Hard blockers before deploy word
- Push merged line to GitHub main (App write access) + CI green there.
- Browser staging pass (upload/mint/play/gift) on the exact commit.
- 2-of-3 Safe address (TBD until created); signers 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27, 0x12c1cb2e979DDcE21330B48bB11db8e62F417150, 0xa5aEe6680F78250833A474e86597e22463c8E581; attestor 0x1215E8828EDFAcd908e862Ca15965C6966EB836E.
- Fiat is NOT a launch blocker: crypto-only launch ruled
  2026-12-27. Fiat windows (Stripe/PayPal/Plaid) stay unwired/dormant
  (escrow policy + fail-closed stub only, terms disclose 43A/65A);
  adding a provider later is a separate post-launch decision.


## Living work (rulings 1-7, 2026-12-26)
Creator may append parts in creator order or replace a part; existing
owners gain additions free and hear the newest sequence (same token/WOTS
line). Replaced hashes stay in permanent PartReplaced history and remain
claimed in trackByContent; there is no delete. Shuffle/repeat are
playback-only. Prospective price floor: $0.45 and a penny per current
minute (createTrack now takes durationMinutes; attestation digests bind
it). Deploy/app/worker/node ABIs must flip together with this ABI.
Sample (5B) and cover/tracklist (6B) update with permanent public
history; 54 sample-lock superseded. Creator pays added storage (7A):
addPart/replacePart/setSample/setTracklist take storageBytes and pull
one year at unified $0.45/GB-year to treasury; owners never pay. Attestor/
worker must verify declared bytes/duration against stored media.
