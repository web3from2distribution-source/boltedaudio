# WOTS content unlock — each NFT's own pattern, the .bolt key file

Status: **test beta, deployment-ready pending final review, not deployed, unaudited** (123/123 Hardhat tests, 37/37 key-server tests). This document specifies how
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
  device except as your own download; the app never uploads it to any
  server; downloads can be **encrypted at rest under a passphrase**
  (PBKDF2-SHA256 + AES-256-GCM — set it in the app before downloading,
  enter the same passphrase to upload the file back; plain key files
  still import, and the passphrase is held only in the field/memory for
  the session, never persisted or sent anywhere).
  Note the honest limit: a stolen *wallet* key can simply re-anchor a
  fresh pattern and bypass the file, so the file is a second factor
  only while wallet and file stay separate; seed theft alone grants
  nothing (wallet signature + ownership are still required). If a file is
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
| `buyBatch(trackId, quantity, wotsPkHashes[], expectedFirstTokenId)` | buyer | qty × (price + $0.01) + gas | Mints 10–100, anchoring each copy's own pattern; reverts if `nextTokenId` moved since the patterns were derived |
| `anchorTokenWots(tokenId, wotsPkHash)` | current owner only | gas only | Anchor/re-anchor one token's pattern (after buy/receive clears it, or compromise recovery) |
| `anchorTokenWotsBatch(tokenIds[], wotsPkHashes[])` | current owner only | gas only | Same, up to 100 tokens in one call |
| `tokenWotsPkHash(tokenId)` | anyone | view | The token's anchored pattern (zero = none anchored; owner via `ownerOf`) |
| any transfer (`transferFile`, `transferBatch`, `buyPinned`, campaign/slot sale) | — | — | **Clears** the token's pattern (`TokenWotsCleared`); new owner anchors theirs |

Notes:

- **Anchored mints only.** There are no unanchored mint forms: every
  mint anchors a non-zero pattern in the mint transaction itself (a
  zero `wotsPkHash` reverts), so a copy is never born playable-by-
  nobody or pattern-less. `anchorTokenWots` / `anchorTokenWotsBatch`
  exist for re-anchoring after a buy/receive (transfer clears the
  pattern) and for compromise recovery.
- **Mint-time tokenId prediction:** patterns are derived for the
  tokenIds about to be minted (`nextTokenId`, `nextTokenId + 1`, …).
  Batch mints carry `expectedFirstTokenId` and **revert**
  (`ExpectedTokenIdMismatch`) if another mint landed first, instead of
  mis-anchoring every copy — the buyer re-derives and retries; no
  funds move on the reverted call. For a single `buyCopy`, a
  front-running mint anchors the supplied pattern to the actual
  tokenId; the app's alignment check detects the mismatch and
  re-anchors the correctly derived pattern (gas only). No funds or
  rights are at risk in the gap — the token simply won't play until
  the pattern matches.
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
      "wrappedTrackKey": null,  // always null: the per-track AES key is
                                // never put in the key file (see below)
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
- `wrappedTrackKey` stays `null`: the per-track AES key is **never**
  put in the key file. The line's signature is the key-release
  credential, and the key server releases the key per session only
  after the full alignment gate (below) — a copied key file alone
  therefore carries no decryption key.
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

## Encryption and key delivery — the fortified lock

Three layers, each guaranteeing only what it can:

- **Contract = law.** Ownership, per-token pattern anchor/clear,
  `canPlay` (including track-level `freezeTrack` takedown), fees,
  pause. It cannot keep anything secret: `tracks()` exposes
  `mediaURI`/`sampleURI` publicly, and `tokenURI` never embeds the
  media URI (no `animation_url`; cover art is required by the app).
  So the registered master must be **ciphertext only**.
- **Key server = gate** (`bav-key-server.mjs`). **The artist encrypts
  in the app before upload**: fresh per-track AES-256-GCM key,
  `.boltenc` v1 container ([encryption-format.md](encryption-format.md)),
  `contentHash = SHA-256(plaintext)` computed locally, track key wrapped
  (ML-KEM-768 + X25519 post-quantum hybrid, wrap v2) to the server
  public key (`GET /server-key`), automatically at upload. The
  server receives **ciphertext only**, rejects plaintext uploads,
  stores/pins the ciphertext and the wrapped key, and returns the URIs
  for the artist to register. `POST /play` unwraps and releases the key
  only when **all** hold: fresh single-use wallet signature; the token's
  WOTS line verifying against its anchored pattern (zero/cleared
  pattern hard-fails); `ownerOf` ownership; `canPlay`; and binding
  (on-chain `mediaURI` is the URI the server issued, stored ciphertext
  and wrapped key match their recorded hashes — an artist URI swap
  after sales gets no key; the player verifies
  `SHA-256(decrypted) == contentHash` before playing). `POST /sample` releases the
  encrypted sample's key only with a fresh signature, an on-chain
  profile, and entitlement — `hasHeardSample` (the once-paid $0.01
  record) or being the artist — so reading `sampleURI` directly yields
  ciphertext, and once entitled is always entitled. Key release is
  **session-bound**: a short-lived HMAC session token (default 10
  minutes) rides with the key, and re-play after expiry re-runs the
  full gate, so a transfer or freeze between sessions revokes playback.
- **App player = presentation.** Encrypted masters are fetched as
  ciphertext, **decrypted in memory** (WebCrypto AES-GCM, verifying
  `SHA-256(plaintext) == contentHash` before playing), and played from
  a temporary blob URL that is revoked on stop/track-change/lock. No
  download path, no plain media URL in the page, no persistent
  plaintext cache, key held in memory only and cleared on lock,
  logout, track change, and expiry.

Honest limits: the analog hole (capture/re-record), a compromised
device, and a legitimate owner deliberately extracting key/plaintext
with dev tools — no web player prevents those. The lock's job is that
**non-owners and ex-owners get nothing but ciphertext**, and casual
link/file sharing yields ciphertext. The server never receives
plaintext, but key custody is real trust: its filesystem holds the
server private key and every wrapped track key (mode 0600; back up
`DATA` and the server key — losing either loses every key), so it runs
behind HTTPS only; threshold/HSM custody is a later hardening step.

## What is implemented vs stubbed (test beta)

Implemented: per-token pattern derivation (app + reference tests,
cross-checked), anchored-only minting for single and batch (batch with
`expectedFirstTokenId`), pattern clearing on every transfer path,
owner-only re-anchor (single + batch), `tokenWotsPkHash` view, key-file
generate/upload/download (v2) with **optional passphrase encryption at
rest**, player start gate (no file or any misalignment —
missing/extra/pattern-mismatched = player locked, counts displayed,
Sync/reprint path), full WOTS w=16 signing and verification in the
browser (no stub signer), line add/remove on mint/buy/send with
still-possessed lines kept verbatim, buy/sell/transfer/mint requiring
the file to be presented, sync/reconcile with batch pattern anchoring
for received NFTs, line count display, play-time
signature-vs-anchored-pattern + `ownerOf`/`canPlay` verification,
**artist-side encryption in the app** (`.boltenc` v1, ciphertext-only
upload, wrapped track keys), **session-bound key release** with
ciphertext/key/URI binding and sample-entitlement gate, and the
**decrypt-in-memory player** (revoked blob URLs, no download path).
Key-server tests: 37/37 against the registry's real ABI shape.

Pending, honestly:

- **Deployment itself** — contracts, app addresses
  (`CONTRACT_ADDRESS` / `CAMPAIGNS_ADDRESS` / `KEY_SERVER_URL`), and a
  hosted key server behind HTTPS are not live yet; minting is not live
  publicly. Public release January 15, 2027.
- **Chunked streaming for large video** — `.boltenc` v1 is whole-file
  decrypt-then-play, acceptable for beta track sizes; v2 chunking is
  specified in [encryption-format.md](encryption-format.md), not built.
- **Threshold/HSM key custody and per-buyer watermarking** — later
  hardening; today track keys are wrapped to the server public key at
  upload and the server filesystem holds the wrapped keys + server
  private key, which must be backed up and hardened.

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
   from this file. Conversely, a stolen wallet key can re-anchor a
   fresh pattern and bypass the file entirely — the file is a second
   factor only while wallet and file stay separate, and recovery-by-
   re-anchor collapses it by design. The honest claim is
   possession-of-file + ownership alignment, enforced at key release.

9. Client scan cap, disclosed: the app scans at most 1,000 owned tokens
   client-side until an indexer exists. Sync refuses libraries over
   1,000 NFTs rather than editing out lines for unscanned tokens, and
   alignment cannot report aligned over the cap. Marketplace/storefront
   listings are likewise scan-capped in the beta app.

## Uniform NFT key + one collection file (2026-12-24 rebuild)
Every work copy is a key: NFT ownership + that token's standing WOTS anchor unlock it. Entry/masterkey copies use the same rule, no special pattern. Mint and anchored buy anchor atomically. Anchored gift/batch/campaign settlement can carry the recipient/buyer pattern in the same transaction when known; otherwise the recipient presses Sync once and the app auto-anchors behind the scenes.
One `.bolt` key file per wallet holds the whole collection: one WOTS line per owned NFT. The app displays filename, file size, encrypted/plain state, wallet, last NFT lock used (token/track/action/time), and the full WOTS line list with anchored/mismatch/not-owned status. Sync updates that same file: adds lines for owned keys, removes lines no longer owned, sorts/dedupes, auto-anchors mismatches, and reprints/downloads the newest printing. Anchor patterns are automatic; manual key-file Sync remains the intentional ceremony.
