# BAV rest — layout 1–28 remaining corrections

Date basis 2026-12-24. Public HEAD stated `d095112f` (full
`d095112f3f63b6a5068ce219448e578d7a4819d6` per cross-ref). Sources:
`../bav-crossref-28/BAV_CROSSREF_28.md` (verdicts below are its verdicts),
`../bav-1-6/` (issues 1–6 reference code/sims), `../rebuild-package/bav/`
(295-line registry, 85-line campaigns). **No deploy, repo edit, post,
transaction, keys, or secrets. Nothing here is fixed/live.** Corrections are
new-generation code/design in this package; a sim/compile pass is never
called live. Cross-ref counts: COMPLIANT 2 (2,9), PARTIAL 20,
NONCOMPLIANT 4 (5,19,20,22), UNKNOWN 2 (4,27), total 28.
Priority order worked: creator quote identity (1–3), bulk breaking (2),
mint no-signature failure (6), WOTS/key-file (7–10), entry gate (11),
catalog/tracklist (21,23), storage/chargeback (4,5), Campaigns
verification (24,27), E2E (28).

Code map: `contracts/src/BavRestLibs.sol` (quote/validation/interfaces),
`BoltedAudioValueRegistryV2.sol`, `BoltedCommissionCampaignsV2.sol`,
`BavStorageAndIdentity.sol`, `contracts/test/BavRest.t.sol`;
`src/shared/rest-canonical.ts`, `src/browser/keyfile-alignment.ts`,
`src/browser/entry-gate-catalog-mobile.ts`,
`src/worker/scrub-rate-chargeback.ts`; sims `sim/sim.py`, `sim/sim.mjs`.
Compile: solc 0.8.24 cancun/viaIR/opt200 via py-solc-x, OK (logs/compile.txt);
Foundry tests compile-checked only, NOT executed (no forge in env).
Sims: PY 839,578 pass/0 fail, mutants 12/12 killed; JS 341,648/0, mutants
10/10; seeds 1,7,42,137,2026; 3 repeats identical (logs/).

### 1. Creator single mint $0.01 gross/net — PARTIAL → corrected in code
Evidence: rebuild quote artistAmt=0 when minter=artist; fee schedule was a
constructor parameter, so $0.01 unproven per deployment; no gross/net receipt.
Gap: deployment could carry any mintFee; UI could imply creator "earns" it.
Correction: D-FEE-PIN — constructor reverts `FeeScheduleMismatch` unless all
five fees = 10,000 ($0.01); `MintReceipt(minter,track,qty,grossPaid,
receivedBack,netCost,quoteHash)`; creator qty1: paid 10,000, back 0, net
10,000; `mintReceiptLine` in TS, gas POL separate line. Tests:
testCreatorSingleGrossNet; sim fixed vector creator single. Unknown: whether
owner wants any fee ever ≠$0.01 (then FEE_VERSION bump, named).

### 2. Bulk mint breaking / quote identity — COMPLIANT, preserved + hardened
Evidence: cross-ref paired 100×$0.25 artist $1.00+gas, fan $26.00+gas.
Correction: identity logic kept verbatim in V2 quoteMint; added receipt
binding (3), duplicate-line rejection, expected-first guard retained.
Tests: testBulkIdentity (both sides executed in test code, forge unrun);
sim identity delta + fixed vectors; mutants M1/M2 killed. Remaining: fan
bulk on a real chain/staging is E2E (28), not claimed here.

### 3. Quote binding minter/track/qty/fees/receipt — PARTIAL → corrected
Evidence: rebuild bound minter/track/qty in view + maxTotal only; split
could change under same total. Correction: `QuoteReceipt` binds registry,
chainId, minter, trackId, qty, pricePerCopy, artistAmt, treasuryAmt, total,
feeVersion, expectedFirstTokenId, expiry; `mintWithQuote` recomputes and
compares every field (`QuoteLib.verify`); stale → `StaleQuote`. Price change
via setPrice kills outstanding quotes. Tests: testQuoteReceiptBinding
(split-swap same total, price change); sim per-field mutation ×11 + stale;
mutants M3/M4. Decision D-QUOTE-TTL (600s default in TS).

### 4. Chargeback after unlock — UNKNOWN → design, decision named
Evidence: no chargeback code anywhere; USDC transfer has no chargeback.
Correction: `IChargebackEscrow` interface + `chargebackDecision` TS:
IF card/off-chain rails are ever added, proceeds escrow for hold window,
unlock is revocable session (never raw track key), clawback escrow-first,
session/anchor revoked, repeat play fails key release. D-CHARGEBACK (rail),
D-CHARGEBACK-LOSS (post-release allocation) must be decided BEFORE card
rails; package default CHARGEBACK_HOLD_DAYS=0 = USDC-only. Tests: sim
chargeback split/revoke; E2E row. Unknown: actual payment-rail intent.

### 5. Storage prepaid/refund/grace/never-delete — NONCOMPLIANT → ledger added
Evidence: no storage economics in rebuild; bav-1-6 sweep protects committed
objects only. Correction: `BavStorageLedger` — prepay per contentHash
(pricePerByteYear × years, D-STORAGE-PRICE), markCommitted (manifest-last)
sets never-delete forever (`sweepAllowed=false`), states
Active→Grace (D-STORAGE-GRACE 90d)→ExportOnly, refund only unused
pre-commit prepay, attestation + challenge. TS `storageGate`: grace keeps
sell/play, ExportOnly stops new sales, delete never. Tests:
testStorageNeverDelete; sim states; mutant M9. Unknown: price, who pays
(artist vs buyer vs treasury subsidy), provider-exit export format.

### 6. Mint no-signature silent failure — PARTIAL → explicit everywhere
Evidence: zero anchor reverted, but hearSample silently returned for
artist/repeat; no signature-line verification. Correction: `NoWotsSignature`
/ `BadWotsLine` / `DuplicateWotsLine` errors; hearSample returns + emits
SampleResult code 0 paid / 1 artist-free / 2 already-heard; sampleStatus
view; canPlayReason codes 0–7; TS `requireSignatureLine` throws named error
before any prompt ("nothing was sent"). Tests: testNoSigExpectedIdDuplicate,
testSampleCodes; sim sample codes. Unknown: key-server line verification
itself lives in server not in package — INTEGRATE point named.

### 7. Key-file state / wallet mismatch visibility — PARTIAL → state machine
Evidence: public README alignment states; bav-1-6 resume wrong-wallet
refusal; no manager in newer pkg. Correction: `alignmentReport` — per-token
matched/missing/extra/pattern-mismatched + reason, blockers
KEYFILE_MISSING/LOCKED/WALLET_MISMATCH, canBuy/canPlay/canTransfer gates;
wallet switch re-runs report + quote. Tests: sim alignment states/blockers;
E2E wallet-switch row. Unknown: real file format fields (INTEGRATE parser).

### 8. Predicted tokenId WOTS race — PARTIAL → expected id everywhere
Evidence: bulk had expectedFirstTokenId, mintCopy did not. Correction:
`mintCopy(trackId, expectedTokenId, …)` (ABI break, named), mintWithQuote
binds expectedFirst, `buyPinnedAndAnchor` binds pattern to exact token in
same tx; anchorUsedBy prevents one line serving two tokens. Tests:
testNoSigExpectedIdDuplicate (front-run id 99 reverts); sim race check.
Migration note: app must read nextTokenId + quote immediately before prompt
and handle FirstId revert as "someone minted first — requote", not retry blind.

### 9. Standing WOTS vs per-token pattern / re-anchor — COMPLIANT, extended
Evidence: standing anchor, transfer zeroes, owner re-anchor. Correction:
kept; added `anchorBatch` (≤100) parity, `revokeAnchor`, duplicate-line
guard, anchor allowed while paused (recovery is an exit right). Tests:
testAnchorLifecycle. Standing semantics unchanged: never rotates per play,
separate from Stork spend WOTS.

### 10. Key-file loss/reprint/revocation/recovery — PARTIAL → ceremony
Evidence: sync/reprint in public README; no recovery in newer code.
Correction: RECOVERY_STEPS (wallet ownership root → list owned/anchors →
new seed → revoke/anchorBatch → verify canPlayReason → reprint; old lines
fail anchor match); unrecoverable = lost wallet keys only; stolen-file
warning window named. Tests: testAnchorLifecycle revoke path; E2E lost-file
row. Unknown: seed generation UX/entropy in real app (INTEGRATE).

### 11. Entry gate/masterkeys/gift/non-holder/creator — PARTIAL → matrix
Evidence: profile free, sample once, canPlay gate; no masterkey model.
Correction: `entryDecision` default-deny matrix; D-ENTRY-MASTERKEY
masterkey = enter/sample only by default, never key release; creator bypass
own-track only; gifted owner = owner for play/pin/gift; key release
default-deny server-side. Tests: sim entry matrix; mutants M10/M11 (PY) /
M8/M9 (JS). Unknown: whether a masterkey should exist at all (decision).

### 12. Commit hang — PARTIAL (bav-1-6), unchanged here
Evidence: bav-1-6 state machine/lease/heartbeat, sims 35,532 JS +
1,600,532 PY ×3. Correction in rest pkg: none needed; integration remains:
wire INTEGRATE markers into real Worker/R2/D1, staging fault injection.
Tests: bav-1-6 sims + E2E hang rows. Unknown: real Worker behaviour.

### 13. Duplicate tab / idempotency — PARTIAL (bav-1-6), unchanged
Evidence: Web Locks/lease, deterministic idem keys, reconcile-before-send.
Rest addition: quote receipt + expectedTokenId make duplicate mint fail
loudly (FirstId/quote mismatch) instead of double-minting a pattern.
Tests: E2E two-tab row. Unknown: real IndexedDB pending-tx wiring.

### 14. Cross-refresh resume — PARTIAL (bav-1-6), unchanged
Evidence: wrapped-only resume store, wrong-wallet/expiry delete, hash verify.
Rest addition: alignment report must re-run after resume before play/buy.
Tests: E2E refresh rows. Unknown: browser storage eviction behaviour (26).

### 15. Provider-rule mocks exact — PARTIAL (bav-1-6), unchanged
Evidence: equal-part rule, seeds pass. Correction: provider contract tests
in staging with recorded R2 error codes (10048 etc.) — checklist in
DEPLOYMENT.md. Unknown: exact Cloudflare errors until staging runs.

### 16. Stale signature/nonce/session parity — PARTIAL (bav-1-6), extended
Evidence: canonical messages, Node parity reference; Worker sig/nonce not
implemented in reference. Rest addition: profile/binding signatures use
same EIP-191 + chain/registry/expiry binding pattern on-chain. Correction:
shared golden vectors executed Worker+Node, persisted nonce store.
Unknown: Node parity vs retire decision (bav-1-6 SUMMARY).

### 17. 2 GB cap / streaming — PARTIAL (bav-1-6), unchanged
Evidence: 2 GiB pinned, 410 pieces, Blob/SW plan. Decisions remain:
GiB vs GB, piece-hash manifest vs Blob-only claim, 512 MiB threshold.
Rest addition: storage ledger prices bytesStored, so cap choice has a
storage-cost consequence to price. Tests: E2E large-MP4 row.

### 18. Manifest-last/scrub/repair — PARTIAL → scrub logic added
Evidence: manifest-last comment + sweep protection; no scrubber.
Correction: `scrubManifest` verdicts OK/PIECE_MISSING/PIECE_CORRUPT/
MANIFEST_CORRUPT/REPAIRABLE_FROM_BAK with actions (quarantine = no key
release; repair from .bak then re-scrub; attestation to ledger on OK).
Tests: sim scrub ×5; mutant M12/M10. Unknown: manifest schema in real
Worker (INTEGRATE: piece cipherHash list required), scrub cadence/cost.

### 19. URI/hash/media truth — NONCOMPLIANT → contract+app validation
Evidence: rebuild createTrack accepted any strings. Correction:
`ValidationLib.requireTrackTruth` — MediaType enum MP3/MP4/WAV, contentHash
nonzero, media/sample `.boltenc` https/ipfs only (D-URI-SCHEMES), cover
required non-ciphertext, URI ≤512B; bindingHash stored + TrackCreated;
optional bindingAttestor signature path (D-BINDING: once set, unattested
create reverts; before that tracks labelled unattested in catalog). TS
`trackTruthError` mirrors. Direct-call bypass now reverts. Tests:
testTrackTruth; sim truth fuzz; mutant M5. Unknown: attestor key custody.

### 20. Rate/abuse/storage attestation — NONCOMPLIANT → interfaces+defaults
Evidence: only batch bounds/pause in rebuild. Correction: IRateQuota /
IStorageAttestor interfaces; on-chain backstop 20 tracks/wallet/day
(D-RATE-TRACKS, `RateLimited`); TS TokenBucket + REST.RATE defaults
(upload/sample/play/catalog quotas, D-RATE-*); ledger attestStored +
challengeAttestation; scrub OK → attest. Tests: sim bucket refill.
Unknown: quota values, Sybil cost (fee/deposit decision), alert routing.

### 21. Catalog vs chain truth — PARTIAL → pin + freshness gate
Evidence: public mappings, no indexer, canonical registry unknown,
zero-address live-app conflict. Correction: `catalogFreshness` pin
(registry+chainId+feeVersion) + max-lag gate, WRONG_REGISTRY/CATALOG_STALE
errors block buying; registry getTrack/trackCount views for indexer;
unattested/delisted/frozen labelled. Tests: sim catalog pin/lag.
Blocker: canonical registry/campaigns pair still unproven — catalog must
not pin until owner names it (see 27).

### 22. Artist identity/profile spoofing — NONCOMPLIANT → signed identity
Evidence: profile was bool only. Correction: `BavProfileIdentity` —
EIP-191 signed profile (nameHash/avatar/metadataHash, chain/registry/expiry
bound), one holder per nameHash (D-IDENTITY-NAME first-claim/release),
verified badge separate verifier role, address-first UI rule. Tests: sim
name-taken; E2E spoof row. Unknown: name normalization (case/unicode
confusables) must be canonicalised app-side before hashing — named risk;
label registry policy.

### 23. Tracklist leakage — PARTIAL → disclosure + private option
Evidence: URIs/hash/owners public on-chain. Correction: TRACKLIST_LEAKAGE
disclosure list (UI must label public fields), keep plaintext URI/key/line
out of metadata, D-TRACKLIST encrypted title/description option.
Tests: E2E enumeration row. Unknown: whether product promises privacy —
if yes, on-chain URI fields themselves need redesign (new generation).

### 24. Pin floor/resale/campaign — PARTIAL → floor+inventory+expiry unified
Evidence: pin price could be 0; campaign seller/inventory unproven; direct
buy ignored expiry. Correction: minPinPrice immutable (D-PIN-FLOOR,
default $0.01) enforced pin + campaign + settle; createCampaign requires
track exists, price ≥ floor, expiry future-or-0, pinnedCount(seller,track,
price) > 0; one `isLive` for direct/affiliate/join/pinSlot; setRate cannot
cut below max joined minBps; deactivateCampaign. Tests:
testPinFloorCampaignExpiry; sim floor/expiry; mutants M6/M7. Unknown:
floor value, expiry=0 allowed (D-EXPIRY named).

### 25. Frozen/paused/delist/refund/remedy — PARTIAL → exit rights
Evidence: rebuild paused blocked sendCopy/sendBatch (exit blocked).
Correction: D-PAUSED-EXIT — send/unpin/anchor/revoke allowed while
paused/frozen/delisted, send fees waived on exit (exitWaived event);
delistTrack distinct from freeze; pause/freeze carry reasonHash;
appealRemedy record. D-REMEDY: refund/notice/appeal policy still owner
decision (who refunds, window, source of funds). Tests: testPausedExit;
mutant M8. Unknown: remedy funding.

### 26. Mobile/MetaMask prompts — PARTIAL → prompt plan
Evidence: mobile-usable claim, no prompt sequencing in newer pkg.
Correction: MOBILE_PROMPT_PLAN + promptSequence (connect→switch 137→exact
allowance only if needed→action; quote receipt before prompt; pending
intent persisted pre-prompt; wallet-switch abort+requote; fallbacks).
Tests: E2E mobile matrix rows. Unknown: real device behaviour until tested.

### 27. Campaigns PolygonScan verification — UNKNOWN → pack, not claim
Evidence: campaigns `0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63` prior
explorer evidence, Blockscout verified reported; repo says not deployed;
rebuild campaigns simplified vs deployed size. Correction:
docs/CAMPAIGNS_VERIFICATION.md exact-match pack (compiler/settings/
constructor/router read-back, bytecode hash vs repo build) for owner to run
in browser. No verification claimed here. Blocker: canonical pair +
deployed commit/settings unproven.

### 28. Video/sample/locked/gifted/non-holder E2E — PARTIAL → matrix
Evidence: unit/sim coverage, Foundry unrun, no E2E matrix. Correction:
docs/E2E_MATRIX.md full matrix (MP4 faststart/non, sample codes, locked/
misaligned, gift→re-anchor→play, non-holder denied, bulk fan/artist,
paused exit, storage grace, chargeback, mobile). This package adds sim +
compile evidence only; E2E requires staging browser/server/chain.
Blocker: staging environment + canonical addresses.

## Remaining blockers (exact)
1. Canonical BAV registry/campaigns pair, deployed commit/settings/
   constructor args unproven; four registry generations not collapsed.
2. ABI parity vs public deployed contracts not established (V2 is a new
   generation; mintCopy/createTrack signatures break).
3. bav-1-6 + rest TS are reference sections with INTEGRATE markers; real
   app/Worker/Node/R2/chain not run.
4. Foundry tests compile-checked, not executed (no forge); E2E not run.
5. Decisions D-* in docs/DECISIONS.md need owner/Luna ruling before deploy.
