# Uniform-key reconsidered after Exodus review — 2026-12-24

Exodus `bav-uniform-review.zip` verdict: not public-proven as a whole.
Public HEAD `d095112` predates this local rebuild; that part stands.
Each conflict touched below. Nothing pushed/deployed; no gas.

## 1. Uniform key — PARTIAL/CONFLICTS → rule kept, same-hash rejected
Exodus fix proposed one wallet pattern hash across the collection.
**Rejected, with reason:** Mr. Redd set one file holding a *list of
WOTS lines for the whole collection*; per-token derived lines mean a
leaked line endangers one copy. One shared hash would make one leak a
collection-wide break (Exodus itself flagged that risk). Uniform =
one rule for every work copy (own + anchored line unlocks; entry
masterkey is an ordinary copy), not one hash. `anchorUsedBy` still
rejects another wallet/token claiming a line (tested).
Creator bypass: entry-only, sole bypass as Mr. Redd set; **no**
creator/masterkey bypass in `canPlay` (tested: creator without copy,
ex-owner, pending holder, non-holder all denied).

## 2. Anchoring — PARTIAL → explicit PendingKey state added
Zero anchor was ambiguous. Contract now carries `tokenKeyState`:
0 None, 1 Anchored, 2 PendingKey, 3 Revoked; `keyStateOf()`,
`KeyPending` event, `canPlayReason` 4=PendingKey, 8=Revoked.
Mint/anchored buy/gift/batch/campaign anchor same-tx; plain paths set
PendingKey (never playable/entry-open); recipient Sync anchors,
repeat Sync idempotent (tested). Sender inventing a recipient pattern
cannot be proven on-chain; default stays pending-key + Sync, anchored
gift only for known/trusted pattern, owner can re-anchor/revoke.
No public pattern-exchange UI at launch (harvesting risk).

## 3. One key file — MOSTLY ABSENT public → schema completed local
Local app already: filename, byte size, last NFT lock, whole-collection
lines. Added: `epoch` (seed generation, REPLACE bumps), `checksum`
(keccak over wallet/chain/registry/epoch/lines; mismatch = named
corrupt/truncated blocker, do not Sync from that copy), epoch/checksum
displayed. Alignment fixed per-token: matched only when line pkHash
equals that token's anchor; zero anchor listed pending-key separately
(anyMatched-too-broad closed). Wrong-wallet/chain/registry/duplicate/
damaged-line blockers already named. Canonical names stay
`bolted-key-file.json` / `.encrypted.json`.

## 4. Creator $0.01 — COMPLIANT prior, PARTIAL public → edges closed
Exact $0.57 balance-delta tests; zero-price creator/fan $0.01;
other-creator pays price+$0.01; qty 0/2/9/101/1000 revert, 1/10/100
exact. Receipt truth fixed: `MintReceipt.grossPaid` is what actually
left the minter — treasury==creator self-pay leg is skipped and no
longer reported as paid (tested, balance unchanged).

## 5. Local reported not proven → artifacts in-repo now
Foundry suites + seeds + commands live in this repo
(`test-foundry/`, `foundry.toml` solc 0.8.24 optimizer 200 viaIR
Cancun). Run: `forge test --fuzz-seed <seed>` seeds 1/7/42/137/2026.
Counts from the reconsidered run are recorded in
`workspace/proactivity/bav-build-2026-12-24/exodus-reconsidered.md`
(parent workspace) and commit messages. Until pushed, still local
proof — label stays reported, not public-proven. Push is Mr. Redd's word.

## Still open (named, not hidden)
Browser/real-server staging, recipient-pattern exchange, indexer past
scan cap, pin-floor value, storage/identity in-or-out, deploy word.
