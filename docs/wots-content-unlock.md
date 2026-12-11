# WOTS content unlock — each NFT's own pattern, the .bolt key file

Status: **test beta, not deployed, unaudited.** This document specifies how
Bolted Audio content unlock works. The registry contract anchors **each
NFT's own independent WOTS pattern** on-chain (`tokenWotsPkHash[tokenId]`);
the app (`app/index.html`) is only the printer/reader of the owner's
`.bolt` key file.

## The design in one paragraph

**Each NFT is programmed to produce its own independent WOTS pattern,
instead of the credential coming from the app.** At mint, a per-token WOTS
keypair is derived deterministically from the owner's content seed +
tokenId + trackId + registry + chain, and that token's WOTS public-key
hash is **anchored on-chain against the tokenId in the mint transaction
itself**. Every copy therefore carries a different pattern: 100 NFTs = 100
independent patterns, and 100 signature lines in the owner's one `.bolt`
key file. **The file key is used in conjunction with the owned music NFTs
to start the player, and without both in alignment it will not start** —
alignment now means lines matching owned NFTs **and** each line matching
that NFT's anchored pattern. The file is uploaded like the WOTS file
within Stork Wallet, **but it does not rotate**: it is either **simply read
to permit plays**, or **presented to permit a buy, sell, or transfer** —
which costs gas + platform fees. Any change within the music catalog is
presented upon the exacted access given within the **newly printed (but
never rotating)** WOTS file: signatures for NFTs still possessed are kept
exactly, signatures for NFTs no longer possessed are edited out. **Any
transfer clears the token's anchored pattern on-chain**, and the new owner
anchors **their own** pattern for that token — so a seller's old line stops
matching the chain the moment the NFT moves, before any file is reprinted.
At play time the system checks the line signature against the token's
anchored pattern **and** on-chain ownership (`ownerOf` + `canPlay`).

## Honest technical frame

- **WOTS signs, AES encrypts.** WOTS (Winternitz one-time signatures) is a
  signature scheme, not an encryption scheme. The master is encrypted with
  a per-track AES key; the token's WOTS pattern is the post-quantum
  credential that authorizes release/use of that track key. Nothing in
  this design asks WOTS to encrypt anything.
- **The pattern belongs to the NFT; the secret belongs to the owner.**
  The contract anchors only the token's WOTS **public**-key hash — public
  data. The derivation seed lives only in the owner's key file and never
  touches the chain. Any interface (not just this app) can verify a line
  against `tokenWotsPkHash[tokenId]`; no interface can mint a valid line
  without the owner's seed.
- **Chain state is public.** The registry stores the encrypted master's
  URI (`mediaURI` points at the encrypted payload) and `contentHash`
  (SHA-256 of the *plaintext* master, so a decrypted file can be
  verified). Anyone can fetch the encrypted blob; without the track key
  it is noise.
- **Revocation is by pattern-clearing + ownership check, not file
  deletion.** We cannot reach into a seller's downloads folder and delete
  their old key file — and we don't need to. A transfer zeroes
  `tokenWotsPkHash[tokenId]` in the same transaction; the new owner's
  re-anchor replaces it with a pattern the seller's signature cannot
  verify against. Playback additionally re-checks
  `ownerOf(tokenId) == wallet` and `canPlay(tokenId, wallet)` every time.
  The rewrite-without-the-line on send is the honest bookkeeping; the
  cleared pattern + ownership check are the enforcement.
- **The key file is a bearer credential for content you still own.** If
  someone steals your `.bolt` key file *and* you still own the NFTs, they
  hold valid unlock lines. They cannot move your NFTs or spend your money
  with it (see "separate from vault keys" below), but treat the file like
  a house key for your library. Mitigations: the file never leaves your
  device except as your own download; the app never uploads it; a future
  version can encrypt the file at rest under a passphrase. If a file is
  compromised, generate a fresh seed (compromise recovery, not rotation),
  reprint all lines, and re-anchor every token's pattern
  (`anchorTokenWotsBatch`) — old lines then fail the anchored-pattern
  check.

## Per-token pattern derivation

One independent WOTS keypair per NFT, deterministic from the owner's
content seed:

```
tokenSeed = keccak256(abi.encodePacked(
  "BAV-WOTS-TOKEN-SK", seed, registryAddress, tokenId, trackId, 137))
chainStart(j) = keccak256(abi.encodePacked(
  "BAV-WOTS-TOKEN-CHAIN", tokenSeed, j))          // j = 0..66
publicKey(j)  = keccak256 applied 15 times to chainStart(j)
pkHash        = keccak256(publicKey(0) ‖ … ‖ publicKey(66))
```

- A different token, track, registry, chain, or owner seed is a different
  pattern. Two copies of the same track in the same wallet have different
  patterns; the same token under a new owner has a different pattern.
- **Deterministic reprint:** the same seed always reproduces the same
  pattern and the same line for a token still possessed — reprinting the
  file never changes a still-possessed line.
- **One pattern, one challenge, ever.** A token's pattern signs only that
  token's unlock challenge (below). It is never asked to sign anything
  else, so the one-time discipline holds by construction; verification of
  the issued line is repeatable forever — that is what "read to permit
  plays" means. Re-acquiring a token you once sold re-anchors the same
  pattern (same seed) and the same line becomes valid again — but only
  while you own the NFT, which is the gate that matters.
- WOTS parameters: `w = 16`, hash = Keccak-256, `LEN1 = 64` nibbles,
  `LEN2 = 3` checksum nibbles (checksum = Σ(15 − dᵢ), big-endian),
  `NUM_CHAINS = 67`, signature = 67 × 32 bytes = **2,144 bytes**. Signing
  hashes each chain start `dⱼ` steps; verification hashes each signature
  element `15 − dⱼ` steps and recomputes `pkHash`.

Reference implementation + tests: `test/wots.test.js` (the app mirrors it;
cross-checked byte-for-byte).

## The unlock challenge

Each line signs one challenge binding the line to exactly one NFT in
exactly one wallet on exactly one registry:

```
challenge = keccak256(abi.encodePacked(
  "BAV-UNLOCK-v1", registryAddress, wallet, tokenId, trackId, 137))
```

A line therefore cannot be replayed for a different token, wallet,
registry, or chain — and because verification compares the recovered
`pkHash` against the pattern **anchored on-chain for that tokenId**, a
line from a previous owner (or a previous seed) fails even if its
signature is internally valid.

## On-chain anchor: `tokenWotsPkHash`

| Function | Who | Cost | Effect |
|---|---|---|---|
| `buyCopy(trackId, wotsPkHash)` | buyer | price + $0.01 + gas | Mints and anchors the NFT's own pattern in the same transaction |
| `buyBatch(trackId, quantity, wotsPkHashes[])` | buyer | qty × (price + $0.01) + gas | Mints 10–100, anchoring each copy's own pattern |
| `anchorTokenWots(tokenId, wotsPkHash)` | current owner only | gas only | Anchor/re-anchor one token's pattern (after buy/receive, unanchored mint, compromise recovery) |
| `anchorTokenWotsBatch(tokenIds[], wotsPkHashes[])` | current owner only | gas only | Same, up to 100 tokens in one call |
| `tokenWotsPkHash(tokenId)` | anyone | view | The token's anchored pattern (zero = none anchored; owner via `ownerOf`) |
| any transfer (`transferFile`, `transferBatch`, `buyPinned`, campaign/slot sale) | — | — | **Clears** the token's pattern (`TokenWotsCleared`); new owner anchors theirs |

Notes:

- The plain `buyCopy(trackId)` / `buyBatch(trackId, quantity)` forms mint
  **unanchored** (pattern = zero) for direct contract use; the player
  stays locked for that token until the owner anchors. The app always
  uses the anchoring forms.
- **Mint-time tokenId prediction:** the pattern is derived for the
  tokenId about to be minted (`nextTokenId`). If another mint lands first,
  the supplied pkHash is anchored to the actual tokenId regardless; the
  app's alignment check detects the mismatch and re-anchors the correctly
  derived pattern (gas only). No funds or rights are at risk in the gap —
  the token simply won't play until the pattern matches.
- Anchoring grants no playback right by itself. Signature-vs-anchored-
  pattern + `ownerOf` + `canPlay` still decide, every play.
- **Gas:** anchoring at mint adds one storage write + event per copy
  (measured +24,964 gas single mint; ~+24.8k per copy in batch, so
  ~+2.49M at 100 copies — one transaction). A separate post-mint
  `anchorTokenWots` costs 55,991 gas; `anchorTokenWotsBatch` for 100
  tokens 2,965,109. Anchoring at mint is the cheaper path and the app's
  default. Fees are unchanged: anchoring itself is free (gas only), on
  top of the settled USDC schedule.

## Player start gate — both in alignment, or it does not start

The player is started by the file key **in conjunction with** the owned
music NFTs and their anchored patterns. No part alone is enough:

1. **Key file uploaded.** The user uploads their `.bolt` key file into the
   app, the same upload ceremony as the WOTS file in Stork Wallet. No file
   loaded = player locked, with a clear message saying so.
2. **Lines align with owned NFTs and their anchored patterns.** The
   file's lines are checked against the NFTs the wallet currently owns
   on-chain and each token's `tokenWotsPkHash`:
   - **matched** — owned NFT with its line present;
   - **missing** — owned NFT with no line in the file;
   - **extra** — line for an NFT no longer owned;
   - **mismatched** — line present, but the NFT's anchored pattern is
     absent or different (received NFT not yet re-anchored, legacy line,
     seed changed).
   Any missing, extra, or mismatched line is misalignment: the player
   stays locked, the app shows the counts (with token IDs), and the path
   back is **Sync with library**, which reprints the file and anchors the
   owner's patterns in alignment.
3. **Per play**, the specific token's line is read and verified against
   the token's anchored pattern, and `ownerOf` + `canPlay` are re-checked
   fresh on-chain.

## Never rotating — read to play, presented to transact

Unlike vault spend keys, which rotate with every spend, **the content key
file never rotates**:

- **Identity and seed are fixed** for the life of the library. There is no
  next file, no rotation ceremony, no index-advance-to-spend. (File format
  v2 has no WOTS index at all — patterns are per-token, derived, not
  counted.)
- **Lines are standing unlock credentials.** Reading a line to permit a
  play is free, needs no transaction, and **does not consume the line** —
  the same line permits the thousandth play exactly as it permitted the
  first.
- **Two uses, exactly:**
  - **Read to permit plays** — free, no transaction, file unchanged.
  - **Presented to permit a buy, sell, or transfer** — those actions cost
    **gas + platform fees** per the settled schedule, shown exactly before
    signing. The file must be loaded for the action, because the action
    changes the catalog and the change must be printed into the file.
- **Newly printed on every catalog change.** Mint/buy/receive, send, sell,
  or a sync that detects any of these produces a **new download of the
  same file**: lines for NFTs still possessed are carried over
  **verbatim**, lines for NFTs no longer possessed are **edited out**, and
  newly acquired NFTs receive their lines (and their patterns are anchored
  on-chain). Same file, newly printed, never rotating.
- The one exception is compromise recovery, which is not rotation: if the
  seed is stolen, generating a fresh seed and re-anchoring every token's
  pattern is starting a new file identity on purpose, because the old one
  is burned.

## File format — one `.bolt` key file

JSON, downloaded as `bolted-key-file.json`. One file per wallet, **never
rotating**: the same file identity and seed throughout, newly printed in
full on every catalog change; the newest printing replaces the old one.
Lines for still-possessed NFTs are identical across printings.

```jsonc
{
  "format": "bolt-key-file",
  "version": 2,
  "wallet": "0x…",              // owner wallet this file belongs to
  "chainId": 137,               // Polygon
  "registry": "0x…",            // BAV registry address (zero until deployed)
  "seed": "0x…64 hex…",         // SECRET: content seed. Never share.
  "lineCount": 100,             // === lines.length (100 NFTs = 100 lines)
  "lines": [
    {
      "tokenId": 42,
      "trackId": 7,
      "pkHash": "0x…",          // this NFT's own pattern, as anchored on-chain
      "challenge": "0x…",       // the unlock challenge that was signed
      "signature": "0x…",       // 2,144-byte WOTS signature (hex)
      "wrappedTrackKey": null,  // per-track AES key wrapped for this line,
                                // filled by the key-delivery step (see below)
      "issuedAt": "2026-12-11T15:03:31.000Z"
    }
  ],
  "updatedAt": "2026-12-11T15:03:31.000Z"
}
```

Notes:

- `seed` is the root of every token pattern's secret chains. Whoever holds
  the seed can print valid lines — which is why the anchored-pattern +
  ownership checks at play time, not the file, are the real gate, and why
  the seed must be guarded like a key.
- `wrappedTrackKey` is `null` in the current test-beta build: the line's
  signature is the key-release credential, and wrapping/delivery of the
  per-track AES key against that credential is the key-service step that
  lands with encrypted-master hosting (see "What is stubbed" below).
- Legacy v1 files (index-based lines) still upload; their lines show as
  pattern-mismatched and Sync reprints them in v2 per-token form and
  anchors the patterns.

## Lifecycle

| Event | App / chain behavior |
|---|---|
| First use | Generate key file (fresh seed) or upload existing one (same upload flow as the Stork Wallet WOTS file). |
| Player start | Requires key file uploaded **and** lines aligned with owned NFTs **and** each NFT's anchored pattern; otherwise locked with matched/missing/extra/mismatched shown and a Sync/reprint path. |
| Play | Line **read** (free, not consumed, file unchanged) + signature verified against the token's anchored pattern + `ownerOf`/`canPlay` re-checked. |
| Buy / sell / transfer | Key file must be presented; action costs gas + platform fees; catalog change printed into a newly downloaded file. |
| Mint (`buyCopy` / `buyBatch` pkHash forms) | Pattern derived per tokenId and anchored **in the mint transaction**; lines printed; newly printed download. |
| Buy pinned (`buyPinned`) | Sale clears seller's pattern on-chain; buyer anchors **their** pattern for the token (gas only, prompted immediately), line printed, newly printed download. |
| Receive (gift/P2P from someone else) | Transfer cleared the sender's pattern. "Sync key file with library" prints the line and anchors the receiver's pattern (batch call); newly printed download. |
| Send / gift (`transferFile`) | Pattern cleared on-chain in the send transaction; line removed; newly printed download **without that signature** — you don't have the NFT anymore, and your old line no longer matches the chain. |
| Sell (your pinned copy is bought) | Pattern cleared on-chain at sale; detected on next sync; line removed, newly printed download. |
| Compromise recovery | Fresh seed → reprint all lines → `anchorTokenWotsBatch` re-anchors every token's pattern; old file's lines fail the anchored-pattern check. |

## Separate from vault spend keys — always

The `.bolt` content key file is **not** a Stork vault key file and must
never be merged with one:

- Vault WOTS keys authorize *spending* — a signature moves money.
- Content WOTS patterns authorize *playback* — a signature unlocks a track.
- Different seeds, different files, different challenge domains
  (`BAV-UNLOCK-v1` vs the vault's operation digest). A stolen content file
  cannot spend; a vault key file is never asked to unlock music.
- Same WOTS discipline (w = 16, Keccak-256, newly printed download on
  every catalog change, never rotating) so the ceremony feels identical —
  but the blast radius of either file never touches the other.

## What is implemented vs stubbed (test beta)

Implemented: per-token pattern derivation (app + reference tests,
cross-checked), anchor-at-mint for single and batch, pattern clearing on
every transfer path, owner-only re-anchor (single + batch),
`tokenWotsPkHash` view, key-file generate/upload/download (v2), player start
gate (no file or any misalignment — missing/extra/pattern-mismatched =
player locked, counts displayed, Sync/reprint path), full WOTS w=16
signing and verification in the browser (no stub signer), line add/remove
on mint/buy/send with still-possessed lines kept verbatim, buy/sell/
transfer/mint requiring the file to be presented, sync/reconcile with
batch pattern anchoring for received NFTs, line count display, play-time
signature-vs-anchored-pattern + `ownerOf`/`canPlay` verification.

Stubbed / pending, honestly:

- **Encrypted-master hosting + key delivery.** `wrappedTrackKey` is
  `null`; no key service exists yet. Until masters are hosted encrypted
  and track keys are wrapped/released against line credentials, playback
  of a plain (unencrypted) `mediaURI` proceeds after the pattern +
  ownership checks, and an encrypted payload (`.boltenc`) reports that
  decryption is pending the key-delivery step rather than pretending to
  play. The anchored pattern is what the key service will check: release
  the track key only when the presented line verifies against
  `tokenWotsPkHash[tokenId]` and `ownerOf` + `canPlay` pass.
- **Sample unlock** still uses the on-chain `hearSample` entitlement;
  WOTS patterns are for owned copies.
- **File encryption at rest** (passphrase) is a future hardening step.

## Security properties, summarized

1. **Each NFT has its own independent WOTS pattern**, derived per token
   and anchored on-chain at mint; the app is printer/reader only, and the
   contract never sees a secret.
2. Line binds wallet + token + track + registry + chain; no replay
   elsewhere. Verification is against the token's anchored pattern, not
   merely the line's self-consistency.
3. Playback requires valid line **and** current on-chain ownership.
4. Sending/selling clears the anchored pattern in the same transaction —
   the seller's line stops matching the chain immediately, even against
   copied old files; reprint removes the line from the record.
5. The file never rotates: identity/seed fixed, lines are standing
   credentials read to permit plays (not consumed), presented to permit
   buy/sell/transfer at gas + platform fees; catalog changes are newly
   printed downloads keeping still-possessed lines verbatim and editing
   out the rest. Patterns are deterministic per token — no index counter.
6. Player start requires all parts in alignment — uploaded key file,
   lines matching owned NFTs, and each line matching that NFT's anchored
   pattern — or it does not start.
7. Content keys cannot spend; vault keys are never involved.
8. Honest limit: file/seed theft + still owning the NFT = content access
   until a fresh seed is issued (compromise recovery) and every token's
   pattern re-anchored. The NFTs and funds themselves are never at risk
   from this file.
