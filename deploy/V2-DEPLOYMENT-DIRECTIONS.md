# Bolted Audio V2 — Deployment Directions (Polygon mainnet, clean-restart bytecode pack — NO Remix)

Status 2026-12-30 CLEAN RESTART: **NO V2 library or contract is deployed.**
The five library addresses reported 2026-12-29 were proven wrong on
Polygon mainnet (Core/Quote/Validation = wallets, 0 code; Move/Trade =
identical unrelated token contract). Option A (keep deployed
libraries) is VOID. `deploy/linked-bytecode-pack/` is SUPERSEDED — its
Registry bytecode is linked to the proven-wrong addresses; do not
deploy from it. Deploy all 8 units in the order below from the
clean-restart pack (deploy.html deploys 1-8 in order, relinks 4/5/7 to
the fresh verified addresses in-page, fills registry ctor storageLedger
from verified step 6, and verifies on-chain code
byte-for-byte after each step). Safe address supplied by Mr. Redd
2026-12-29: 0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13 (verify
owners/threshold/network before ownership handoff). Attestor secret
entered in Cloudflare per Mr. Redd 2026-12-29. Six audit fixes applied 2026-12-30 (Mr. Redd ruled fix-before-deploy):
(1) storage claim takeover refunds unearned to prior payer, only earned
retained; (2) instant first-set of attestor/router (registry) and
attestor/earned-payee (ledger) only inside a 7-day wiring window from
deploy — after it, even a first set is a public 2-day timelocked
proposal, so wire attestor within 7 days of deploying; (3) explicit
label is a create/add/replace parameter bound into attestation — work
is labeled at birth, label on-only; (4) genesis sampleHash is a
required nonzero parameter bound into attestation; (5) storage price
pinned at 450 in ledger constructor/setPricing (different rate = new
deployment), genesis and cover-change storage charged; (6) owner proposals expire in
7 days and are cancellable on registry/ledger/identity, pending
router/attestor/payee/pricing proposals cancellable, track freeze
capped at 30 days and auto-expires (owned playback never revoked).
Residuals 1-4 also fixed 2026-12-30 (Mr. Redd ruled fix): (1) vesting
origin-fixed floor-linear via tranche released field — repeated settles
never accelerate; (2) takeover unearned credited pull-pattern to prior
payer (pendingUnearnedRefund/withdrawUnearnedRefund), blacklisted prior
payer cannot block, committed storage non-refundable; (3) quote parity
registry quoteStorage == ledger quotePrepay(bytes,1): MB-ceil x450,
$0.01 minimum; (4) registry storage charges ESCROW committed in
BavStorageLedger (paidUntil + 90-day grace + never-delete, vests to
earnedPayee, creator==treasury pays, app approves the ledger) — ledger
deploys step 6 BEFORE registry step 7 and the registry constructor
binds it. Redundant removed-design code skimmed (unused rate-quota /
chargeback-escrow interfaces, quotePrepayFor alias, duplicate quote/
payStorage helpers consolidated in BavMoveLib).
Shrink techniques from the generation-two archive adopted where needed
for EIP-170 (dead/internal library code, shared attestation-consume);
nothing was deployed, so no redeploy cost. Registry ABI changed
pre-deploy: create/add/replace/claim/setCover gained
sampleHash/explicit/storageBytes parameters; app + Worker updated. No step here authorizes gas beyond Mr. Redd's deploy word.

NAMING / FILE SPLIT (2027-01-01, Remix froze on the large files):
the old `BavRestLibs.sol` (1,569 lines) is split one library per file —
`QuoteLib.sol`, `ValidationLib.sol`, `BavMoveLib.sol`, `BavCoreLib.sol`,
`BavTradeLib.sol` — plus shared types/interfaces/state in `BavTypes.sol`.
The registry (800 lines) is split by inheritance into part files of
120 lines or fewer each: `BavRegistryStatePart1.sol` (96) +
`BavRegistryStatePart2.sol` (111) + `BavRegistryBasePart1.sol` (109) +
`BavRegistryBasePart2.sol` (100) + `BavRegistryBasePart3.sol` (62) +
`BavRegistryOpsPart1.sol` (119) + `BavRegistryOpsPart2.sol` (104) +
`BavRegistryFinalPart1.sol` (118) + `BoltedAudioValueRegistryV2.sol`
(74; deploy THIS contract; the abstract parts are never deployed alone). Per Mr. Redd's 2027-01-01 ruling, only
undeployed files were further split: the deployed step 1-5 library
files (incl. BavCoreLib.sol 553 lines, BavTradeLib.sol 570 lines) are
left exactly as deployed. Pure file move: logic, ABI, constructor, storage
layout and deployed-library compatibility unchanged; bytecode identical
except metadata hash / link-slot file paths. `BavStorageLedger.sol` and
`BavProfileIdentity.sol` are self-contained (split 2026-12-31). Always
use the exact library/contract name and step number, never the file
name, when recording an address.

STATUS 2027-01-01: steps 1-6 DEPLOYED and verified PASS on Polygon
mainnet (QuoteLib 0xa0B76DF9797E710c0162fd64fc50d480dD700947,
ValidationLib 0x37a566f19f6F24EDe207c19c47b9CB9a9A1614B7,
BavMoveLib 0x57E9AEE6e525D42e940490EF6d654104E0E47AAb,
BavCoreLib 0x9049C60179E1a64046ec8a1B54D0Abb340bcDdAC,
BavTradeLib 0x98AD8EdF125861F2655F14DeeE0b6321bf16aE78,
BavStorageLedger 0xb92323564cCE18D0A80f075284514Ad8978d77eA).
Do NOT redeploy steps 1-6. Next is step 7 Registry, then step 8 Identity.
Safe verified 2-of-3: 0xF62796539ab8B9d93d3beD6C793D989BD8F9a262
(the earlier 0xeEb9...ad13 does NOT verify; never hand it ownership).

## Compiler (exact, every file)
Solidity 0.8.24, optimizer ON runs 200, viaIR ON, EVM cancun
(matches foundry.toml; any difference breaks PolygonScan verification).

## Deploy order 1-8 (libraries first — they are EXTERNAL, DELEGATECALL; steps 1-6 DONE)
RegistryV2 bytecode contains link placeholders; deploying it unlinked
reverts/fails. Deploy and link in this order:
1. `QuoteLib` (contracts/v2/QuoteLib.sol) — DONE, do not redeploy
2. `ValidationLib` (contracts/v2/ValidationLib.sol) — DONE
3. `BavMoveLib` (contracts/v2/BavMoveLib.sol; links nothing) — DONE
4. `BavCoreLib` (contracts/v2/BavCoreLib.sol; links BavMoveLib + QuoteLib + ValidationLib) — DONE
5. `BavTradeLib` (contracts/v2/BavTradeLib.sol; links BavCoreLib + BavMoveLib + ValidationLib) — DONE
6. Storage ledger DEPLOYS WITH BAV (ruled 2026-12-27) and BEFORE the
   registry (residual 4): `BavStorageLedger(usdc, 450, 7776000)`.
   Price ruled by 76: 450 micro-USDC per decimal MB-year =
   $0.45/GB-year, $0.01/year minimum, committed prepayments
   non-refundable. Grace 90 days = 7776000 locked on-chain.
7. `BoltedAudioValueRegistryV2` (links BavCoreLib, BavMoveLib, BavTradeLib)
   REMIX OPEN ORDER (all in contracts/v2/, same folder so imports resolve):
   BavTypes.sol, QuoteLib.sol, ValidationLib.sol, BavMoveLib.sol,
   BavCoreLib.sol, BavTradeLib.sol, BavRegistryStatePart1.sol,
   BavRegistryStatePart2.sol, BavRegistryBasePart1.sol,
   BavRegistryBasePart2.sol, BavRegistryBasePart3.sol,
   BavRegistryOpsPart1.sol, BavRegistryOpsPart2.sol,
   BavRegistryFinalPart1.sol, then open
   BoltedAudioValueRegistryV2.sol LAST and select contract
   BoltedAudioValueRegistryV2 (not any BavRegistry*Part). Compile that file
   only; expect several MetaMask signatures (Remix auto-deploys duplicate
   linked libraries — extra gas only).
   Constructor: `(usdc, treasury, storageLedger, FeeSchedule, minPinPrice)` =
   - usdc `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` (native Polygon USDC)
   - treasury `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27` (pay wallet)
   - storageLedger = `0xb92323564cCE18D0A80f075284514Ad8978d77eA`
     (verified step-6 BavStorageLedger; copy exactly)
   - FeeSchedule `(10000,10000,10000,10000,10000)` — constructor rejects
     any other values
   - minPinPrice `450000` ($0.45) — constructor rejects any other floor
8. `BavProfileIdentity()`. DO NOT deploy/wire campaigns: ruling 41C — no commission campaigns,
   resale/P2P is the manual commission sale. Never call
   `setCommissionRouter` at launch. `BoltedCommissionCampaignsV2` stays
   undeployed/unwired.

## Wiring after registry deploy (owner = 2-of-3 multisig, ruled 2026-12-27)
Owner config: deploy/owner-config.json — threshold 2, signers 3,
Signers recorded: 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27, 0x12c1cb2e979DDcE21330B48bB11db8e62F417150, 0xa5aEe6680F78250833A474e86597e22463c8E581; attestor 0x1215E8828EDFAcd908e862Ca15965C6966EB836E; Safe 0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13 (supplied 2026-12-29, unverified).
Deploy/wire with deployer, then proposeOwner(Safe) + Safe
acceptOwnership (2-of-3) on registry, storage ledger, and profile
identity; verify owner()==Safe on all three BEFORE app/Worker flip.
Single-key owner is never the final state.
1. Ledger wiring within 7 days: `setRegistry(registry)`,
   `setAttestor(attestorWallet)`, `setEarnedPayee(treasury)` — instant
   only inside the wiring window, else timelocked proposal. Storage
   charges revert until registry is wired; earned vests to treasury.
2. Attestor wallet 0x1215E8828EDFAcd908e862Ca15965C6966EB836E;
   secret entered in Cloudflare per Mr. Redd 2026-12-29 (never in
   chat/repo); `setBindingAttestor(
   attestorWallet)` — initial set instant ONLY within 7 days of
   registry deploy (wiringDeadline); later rotation
   timelocked 2 days (42A). Zero address reverts. From this moment
   plain create/add/replace/sample/tracklist revert on-chain and
   the app uses Worker /attest (stored-media-verified duration/
   bytes; exact probe required). Verify /attest answers before
   registering the workpiece.
3. Register workpiece (57 min, $0.57; creator approves LEDGER for genesis storage escrow), mint masterkey deck.
4. `setEntryGate(workpieceTrackId)` — set-once. Entry = at least one
   anchored BAV NFT of ANY work; the named track only identifies the
   invite work/creator bypass.
5. Read back: registry `owner()`, `treasury()`, `usdc()`,
   `storageLedger()` = step 6, `bindingAttestor()`, `entryTrackId()`,
   `commissionRouter()` must be `address(0)`, `paused()` false; ledger
   `registry()`/`attestor()`/`earnedPayee()`/price 450/grace 7776000.
   Stop on any mismatch.

## App/Worker flip (ONE commit, same release, never flag without address)
- app/index.html: `REGISTRY_V2=true` AND `CONTRACT_ADDRESS` = V2 address AND `STORAGE_LEDGER_ADDRESS` = step-6 ledger (storage approves ledger).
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

## Remaining path (clean restart, in order)
1. One browser, MetaMask, Polygon mainnet (137) — stop if Amoy.
   Open the clean-restart pack deploy.html, connect, deploy steps
   1 QuoteLib -> 2 ValidationLib -> 3 BavMoveLib -> 4 BavCoreLib ->
   5 BavTradeLib -> 6 BavStorageLedger ->
   7 BoltedAudioValueRegistryV2 -> 8 BavProfileIdentity. Each step must show
   PASS (on-chain code byte-for-byte exact) before the next unlocks.
   FAIL = STOP, send the log, do not redeploy blind.
2. Record each labeled address (step number + exact name). STOP;
   no campaigns, never setCommissionRouter.
3. Wiring below, Safe ownership handoff, verify, smoke, flip.
Browser staging pass (upload/mint/play/gift) on the exact commit
remains required before flip. Signers 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27, 0x12c1cb2e979DDcE21330B48bB11db8e62F417150, 0xa5aEe6680F78250833A474e86597e22463c8E581; attestor 0x1215E8828EDFAcd908e862Ca15965C6966EB836E.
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
addPart/replacePart/setSample/setTracklist/setCover take storageBytes
and escrow one year at unified $0.45/GB-year (MB-ceil/$0.01-min) in
BavStorageLedger; owners never pay. Attestor/
worker must verify declared bytes/duration against stored media.
