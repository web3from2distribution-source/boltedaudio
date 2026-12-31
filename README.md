> **Rulings 1-80 / NOT_DEPLOYED (2026-12-27):** 78A plain source public scrutiny only, ESTP9 separate. 79 dbprecept first. 80 grants/fintech HELD - no submit/outreach. Tim EVM replaces Luna (historical Luna mentions are history only); no Tim release. Hezuendama held as a later separate app. See `docs/RULINGS-78A-80.md`. This banner does not claim deployment readiness.

# Bolted Audio

**Your work. Your price. Locked to your buyers.**

Artists sell music directly to listeners. What the buyer gets is not a download link or a stream that can be taken away — it is a locked music file NFT (a `.bolt` file) that lives in the buyer's own wallet and plays inside the Bolted Audio platform. Lose your phone, keep your music: the copy is yours, recorded on-chain, and it comes back with your wallet.

Bolted Audio is the first music industry release under the DBPrecept Standard.

## Status

- **V2 rebuild — NOT_DEPLOYED (no V2 library or contract on Polygon; reported library addresses proven wrong 2026-12-30; clean restart pending).** Rulings 1-80 are recorded (see docs/RULINGS-78A-80.md); implementation status varies by ruling (server-decrypt/watermark streaming, no admin takedown, explicit label only, unlimited catalog/storage with per-wallet rate limits, duplicate display names with wallet-as-identity). Proof is `npm run proof` at the current commit; do not quote older test counts/sizes from historical sections below. The V1 contracts/deploy kit are legacy. Open policy items: [docs/POLICY-UNDECIDED.md](docs/POLICY-UNDECIDED.md).
- **Public release: January 15, 2027.** Minting is not live publicly yet.
- **Launch catalog:** the platform launches with Mr. Redd's own past music — content he owns the rights to — as the opening catalog.
- **Unaudited.** No independent security audit yet. Do not use with real funds until it has. See [SECURITY.md](SECURITY.md).

## Repository structure — contracts and app, separate

This repo keeps its smart contracts and its app cleanly separated. No code from any other project or repo is mixed in.

- **`contracts/` — smart contracts only.** `contracts/v2/` is the current NOT_DEPLOYED implementation; the V1 registry and commission router are legacy. Commission campaigns are disabled by ruling 41C. `MockUSDC.sol` is test-only.
- **`app/` — marketplace app only.** One file, `app/index.html`, no build step. It talks to the contract **only** through a configured address plus ABI. It contains no contract code.
- **`test/` — contract tests** for `contracts/`.
- **`bav-key-server.mjs` — key server** (repo root). Receives ciphertext only (the artist encrypts in the app before upload; plaintext is rejected), hosts/pins ciphertext, and releases per-track decryption keys only on full alignment (see below). Never sends a chain transaction.
- **`docs/` — design and evidence**, including [docs/wots-content-unlock.md](docs/wots-content-unlock.md) (the .bolt key file and V1/V2 anchor behavior), [docs/commission-campaigns.md](docs/commission-campaigns.md) (superseded; campaigns are disabled), and [docs/encryption-format.md](docs/encryption-format.md).
- **`deploy/` — V1 legacy kit (files named V1-LEGACY-DO-NOT-USE, must not be used) plus V2 directions/owner-config.** V2 is NOT_DEPLOYED, no library deployed; deploy only from the clean-restart pack per [deploy/V2-DEPLOYMENT-DIRECTIONS.md](deploy/V2-DEPLOYMENT-DIRECTIONS.md). `deploy/linked-bytecode-pack/` is superseded (linked to proven-wrong addresses).

**The contracts are the platform law; the app is one interface to them.** Either can be used without the other: deploy and use the registry from any interface, or point this app at a deployed registry by setting one address. If this app disappeared tomorrow, profiles, tracks, files, pins, and playback rights would still exist on-chain exactly as the contract defines them.

## The marketplace app

`app/index.html` is a single-file music NFT marketplace (Gumroad-style storefront, mobile-usable, no build step — open it or host it as a static page):

- **Connect wallet** (MetaMask/injected), Polygon (137) enforced with a switch prompt.
- **Free automatic profile:** on connect the app checks the `profiles` getter; with no profile it offers one-click free creation (gas only), and the contract also auto-creates it on first mint/sample/track.
- **Marketplace browse:** individual pinned copies and tracks open for minting. Buy one pinned copy at a time; campaigns and multi-copy slot checkout are disabled by ruling 41C. Hear a sample (0.01 USDC once per wallet per track, then free), buy a pinned copy, or mint copies. Transactions are disabled while the registry address is zero. Current contract limits and runtime sizes must be measured from the exact build; no prior size or gas measurements are deployment evidence.
- **Artist storefront:** look up any artist wallet — profile, their tracks, their pinned listings — or load your own.
- **Sell your music:** register a track free (MP3/MP4/WAV, description ≤200 bytes, **cover art required** — token metadata carries the cover image only, never the master), set your price, mint copies, pin your files on the sales page (**0.01 USDC to pin; unpinning is free**, so a seller can always pull a listing). With a key server configured, **you encrypt the master yourself in the app** (AES-256-GCM, `.boltenc` v1) and upload only ciphertext over an authenticated request, with the per-track key wrapped to the server's public key; the server never receives plaintext, hosts/pins only the ciphertext, and returns the `mediaURI` + `contentHash` (SHA-256 of the *plaintext* master, computed locally) that you register on-chain. The plaintext master is never sent to the server and never registered on-chain — a plain master URI is public and permanent, and the app refuses one outside an explicit test-only override.
- **Library + player:** your owned `.bolt` files and in-app audio/video player. **The player does not start unless both are in alignment** — your .bolt key file uploaded, its lines matching the NFTs your wallet owns, and each line matching that NFT's own WOTS pattern anchored on-chain (`ownerOf` + `canPlay` + `tokenWotsPkHash` checked on-chain); misalignment locks the player and shows matched/missing/extra/pattern-mismatched with a Sync/reprint path. Encrypted masters are **decrypted and watermarked on the server and streamed** to a temporary blob URL — the track key never reaches the browser (ruling 13), no download, no plain media URL in the page; stopping, changing track, or locking revokes the blob, and the stream session is short-lived (re-play re-checks alignment). Send/gift on your decision alone (no permit) with the exact send-fee split shown first.
- **Resale/P2P:** no affiliate campaigns or campaign router are enabled (ruling 41C). Resale is a direct person-to-person sale; there is no affiliate commission feature.
- **.bolt key file manager:** generate/upload your WOTS content key file (one signature line per owned NFT — 100 NFTs = 100 lines in 1 file), sync it against your library, anchor each NFT's own WOTS pattern on-chain. The file **never rotates**: it is read to permit plays (free, lines not consumed) and presented to permit a buy, sell, or transfer (gas + platform fees). Downloads are **encrypted at rest under a required passphrase** (min 12, confirmed; ruling 30A) (PBKDF2-SHA256 + AES-256-GCM; the passphrase is held only in the input field/memory for the session, never persisted or sent anywhere — lose it and that encrypted printing cannot be opened; plain key files still import). Every catalog change downloads a newly printed file — lines for NFTs you still possess kept exactly, lines for NFTs you no longer possess edited out.

**Honest status:** `CONTRACT_ADDRESS`, `CAMPAIGNS_ADDRESS`, `KEY_SERVER_URL`, and the expected key-server fingerprint are unset/zero. No BAV registry, campaign router, or hosted key server is configured here. The V2 app/Worker path is NOT_DEPLOYED. Covers are uploaded files only, re-encoded in-browser (EXIF stripped); masters and samples are encrypted by the artist before upload and only ciphertext is hosted/pinned. See [docs/encryption-format.md](docs/encryption-format.md).

## How it works

One registry contract — `BoltedAudioValueRegistry` — mints the platform's music NFTs and checks what can play or not. It never holds anyone's wallet, keys, or money: every payment moves straight from payer to artist, seller, and/or platform treasury in USDC on Polygon. **The only payment types are POL (gas) and USDC on Polygon.**

**No player NFT. No profile fee.** There is nothing to buy before you can listen or sell:

- **Profile — free, automatic, one per wallet.** Generated when your wallet logs in / first interacts (`registerProfile`, also auto-created on first track creation, mint, or sample). Your profile is your library + player + profile surface. Your library is simply the `.bolt` files your wallet owns (enumerable on-chain).
- **The music.** Artists register a track (cover art, playable sample, master media), set their own per-copy price ($0.45 minimum: 45 minutes at $0.01/minute), and listeners mint copies lazily — artists pay nothing upfront.
- **Samples cost 0.01 USDC once.** `hearSample` charges $0.01 to the artist the first time a wallet hears a track's sample; repeat listens are free, and the artist hears their own sample free.

### The one golden rule

> **If the NFT was not created here, it cannot be opened or played here. Music made here cannot be played anywhere else.**

V2 ruling 34B: there is **no admin takedown** — a registered track stays up and owned-copy playback is never revoked by pause/freeze/delist (those stop new commerce only). Whether owner freeze/pause themselves remain is an open policy item (docs/POLICY-UNDECIDED.md).

### WOTS content unlock — the .bolt key file

Masters are encrypted before hosting; the registry stores the encrypted payload URI and the SHA-256 `contentHash` of the plaintext master. **Each NFT is programmed with its own independent WOTS pattern** — derived per tokenId from the owner's content seed and anchored on-chain against that token at mint (`tokenWotsPkHash`), instead of the credential coming from the app. What unlocks playback is the **WOTS signature line for that token's pattern** in the owner's `.bolt` key file — **one line per owned NFT, so 100 NFTs = 100 independent patterns and 100 lines in 1 file**. The app only prints and reads lines; the pattern belongs to the NFT. **The file key is used in conjunction with the owned music NFTs to start the player, and without both in alignment it will not start.** The file is uploaded like the WOTS file within Stork Wallet, **but it never rotates**: it is either simply **read to permit plays** (free, lines are standing credentials, not consumed by playing) or **presented to permit a buy, sell, or transfer** (gas + platform fees). Any change within the music catalog is presented in the **newly printed (but never rotating)** file download — signatures for NFTs still possessed kept exactly, signatures for NFTs no longer possessed edited out — so the file you hold always matches the library you own. At play time the system verifies the line's signature **against the NFT's anchored pattern** and re-checks on-chain ownership (`ownerOf` + `canPlay`). **Any transfer clears the token's anchored pattern on-chain** and the new owner anchors their own — an old copied file cannot play music you no longer own, because its line no longer matches the chain. Revocation is by pattern-clearing + ownership check, not file deletion.

Honest frame: **WOTS signs, AES encrypts** — the token's WOTS pattern (w = 16, Keccak-256, 2,144-byte signature, one pattern per NFT signing only its own unlock challenge) is the post-quantum credential authorizing the per-track AES key; it never encrypts anything itself. The contract anchors only public patterns, never secrets; re-anchoring after a buy/receive is free (gas only) via `anchorTokenWots` / `anchorTokenWotsBatch`, so any app or key service can verify a line against the NFT itself. Content keys are a **separate seed and file from any vault spend keys** — a stolen key file cannot move NFTs or money, though it must be guarded like a house key for content you still own. Key release is enforced at the key server, not only in the app: `/play` requires a fresh single-use wallet signature, the token's WOTS line verifying against its anchored pattern, current `ownerOf` ownership, `canPlay`, and ciphertext/key/URI binding (the on-chain `mediaURI` must be the URI the server issued; the player verifies `SHA-256(decrypted) == contentHash` before playing) — any failure returns no stream. The raw track key never reaches the browser (ruling 13); stream sessions are short-lived and single-use. Full spec, file format, and lifecycle: [docs/wots-content-unlock.md](docs/wots-content-unlock.md) and [docs/encryption-format.md](docs/encryption-format.md).

### Commission campaigns and product slots

Ruling 41C disables commission campaigns and their router. Resales/P2P transfers are direct; no affiliate or product-slot checkout is part of the current launch path. The old campaigns specification is retained only as a superseded historical design: [docs/commission-campaigns.md](docs/commission-campaigns.md).

### Sales page: pin / lock, unpin / unlock

Holders pin (lock) a copy onto the sales page at their price with `pinForSale` (**0.01 USDC** to the treasury), and unpin (unlock/remove) it with `unpinFromSale` (**free** — no USDC moves, so a seller with no balance or allowance can always pull a mispriced or frozen-track listing). Pinned copies are buyable via `buyPinned(tokenId, maxTotal)`, where `maxTotal` is the buyer's price guard: settlement reverts if the total charge (price + send fee) exceeds it. There is no "0 = no guard" mode. Copies also move person to person (gifts, P2P, wholesale batches of one track) through the registry's transfer functions — sending is the owner's decision alone; **no permit is required for NFT sends**. Plain ERC-721 transfers are blocked so copies always move inside the circuit, where the artist still gets their share.

## Where the money goes

**Every BAV fee is calculated on top of the actual cost of the transaction itself.** Network gas fees are separate, per action, whatever the network requests for each action independently. The USDC platform fee (exact split, below) and the POL network gas (estimated / held / actual / remainder) are **two separate lines, never blended**:

> **Total cost = artist price + platform fee + network gas**

Quote functions return the platform split; the interface shows the gas line per action. The table below is the USDC line only — add that action's POL gas for the full cost.

Creating NFTs costs **0.01 USDC per copy**, on top of the artist's copy price. Sending costs **0.02 USDC on top of transaction (gas) fees**, split $0.01 to the treasury and $0.01 to the artist; self-directed legs follow the current contract rules. Fees come from mints, transfers, pinning, and the once-only sample. Unpinning, profiles, and track creation are free. No player fee, profile fee, or listing fee. Current exact splits must be checked against the quote from the exact deployed contract; no deployment is configured here.

| Action | Payer pays (USDC, + POL gas) | Artist gets | Seller gets | Treasury gets |
|---|---|---|---|---|
| Create profile / create track | $0 | — | — | $0 |
| Hear sample (once per wallet per track) | $0.01 | $0.01 | — | $0 |
| Mint 1 copy (artist price $0.25) | $0.26 | $0.25 | — | $0.01 |
| Mint batch 10–100 (price $0.25, 100 shown) | $26.00 | $25.00 | — | $1.00 |
| Send/gift 1 copy (+ gas) | $0.02 | $0.01 | — | $0.01 |
| Artist sends own copy (+ gas) | $0.01 | — | — | $0.01 |
| Send batch (same track, ≤100, + gas) | $0.02 flat | $0.01 | — | $0.01 |
| Pin on sales page | $0.01 | — | — | $0.01 |
| Unpin from sales page | $0 (free) | — | — | $0 |
| Buy pinned copy (listed $0.50) | $0.52 | $0.01 | $0.50 | $0.01 |
| Buy pinned copy from the artist (listed $0.50) | $0.51 | — | $0.50 | $0.01 |
| Buy pinned copy from the artist (listed $0.50) | $0.51 | — | $0.50 | $0.01 |

### Gas on hold, shown exactly

Every BAV action interface must show the two lines separately — USDC platform fee (exact split) and POL network gas — never blended into one number:

1. **Before signing:** the USDC fee split (from the quote view), the estimated POL gas, and the **gas amount held/reserved up front**.
2. **After execution:** actual gas used, and the **remainder** — what stays held as reserve/deposit versus what was consumed.

If an action routes through an ERC-4337 smart account, the reserve is the EntryPoint deposit: prefund held up front, `actualGasCost` consumed, remainder staying as deposit for the next action — all three numbers shown. For direct MetaMask sends, show estimated vs. actual POL gas with the same hold/reserve framing. No hidden holds: held, used, and remainder are always displayed, and the contract's `FeeBreakdown` events carry the USDC amounts needed to reconstruct the display after the fact.

## Architecture

- **Chain:** Polygon (137). **Payments:** POL for gas, native USDC on Polygon (`0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`, 6 decimals) for everything else. No other payment types.
- **Contracts:** V2 registry and its external libraries are NOT_DEPLOYED. Current runtime sizes and wiring hashes are pending a fresh build; do not use legacy V1 deploy files or campaign-router order as current deployment instructions.
- **Metadata:** full on-chain JSON; `image` is the artist's cover-art URI (the app requires cover art at track creation, so tokens are never imageless in practice). The media URI is **never** embedded in metadata — no `animation_url`, no on-chain SVG fallback — so metadata viewers can never become a playback path to the master.
- **Playback gating:** `canPlay` / `getPlaybackData` return the master URI only when allowed; `getSamplePlayback` does the same for samples — but chain state is public (`tracks()` exposes both URIs to anyone), so those views are a front-end convenience, not the lock. The lock is encryption: masters are `.boltenc` ciphertext (AES-256-GCM, per-track key), and the key server streams a watermarked decryption only on full alignment — fresh wallet signature + the token's WOTS line vs its anchored pattern (anchored on-chain per tokenId at mint, cleared on transfer, re-anchored by each new owner) + `ownerOf` + `canPlay` + ciphertext/key/URI binding, with the server verifying the plaintext hash before emitting (ruling 13: raw key never reaches a browser). Samples are client-encrypted the same way, and `/sample` streams only on on-chain entitlement (`hasHeardSample`, the once-paid $0.01 record, or being the artist) — reading `sampleURI` directly yields ciphertext. See [docs/wots-content-unlock.md](docs/wots-content-unlock.md) and [docs/encryption-format.md](docs/encryption-format.md).
- **Key server:** `bav-key-server.mjs` (repo root) receives **ciphertext only** (`POST /upload`, authenticated by fresh wallet signature; **the artist encrypts in the app before upload and plaintext uploads are rejected**), stores/pins only the `.boltenc` ciphertext plus the track key post-quantum hybrid-wrapped (ML-KEM-768 + X25519, wrap v2; automatic, no extra artist step) to its public key (`GET /server-key`), and streams a watermarked decryption (ruling 13: the raw track key never leaves the server) only when **all alignments hold**: fresh single-use wallet signature, the token's WOTS line from the owner's `.bolt` key file verifying against that NFT's anchored pattern (`tokenWotsPkHash[tokenId]`; a zero/cleared pattern hard-fails), current `ownerOf` ownership, `canPlay`, and the ciphertext/key/URI binding. Key custody is stated honestly in docs/encryption-format.md: whoever holds the server secret keys plus the public ciphertext could decrypt masters, so guard and back it up with `DATA`. It reads the registry through its real ABI — track, `contentHash`, URIs, and entitlement all come from the chain, never from the caller. The two-key rule is enforced at stream issue, not only in the app — calling `/play` directly without the key file gets no stream. Playback is session-bound (short-lived HMAC stream token, default 10 minutes; per-session watermark). Secrets come from environment variables only (`RPC_URL`, `BAV_ADDRESS`; `PINATA_JWT` optional for IPFS pinning, plus `PUBLIC_BASE_URL`, `PINATA_GATEWAY`, `SESSION_SECRET`, `SESSION_TTL_SECONDS`, `MAX_UPLOAD_BYTES`, `SERVER_KEY_JSON`/`SERVER_KEY_PATH`, `DATA`, `PORT`). **Back up `DATA` and the server key: losing either loses every per-track key, and ciphertext on IPFS becomes permanent noise.** Run it behind HTTPS only. Request format is documented in the file header; standalone tests: `node test/key-server-wots.test.mjs` (37/37; needs `npm install`).
- **Media types:** MP3, MP4, WAV only. No code can be registered as a track.

## Tests

```bash
npm install
npm run proof
```

`contracts/MockUSDC.sol` is test-only (tests place its code at the real Polygon USDC address locally). Never deploy it anywhere real.

## License

Proprietary — All Rights Reserved. See [LICENSE](LICENSE). Copyright © 2026 Office of Arshad Khalil Redd.

## Contact

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [X / Twitter](https://x.com/web3from2build)


## Storage pricing

The unified storage rate is **$0.45 per decimal GB (1,000,000,000 bytes) per year** (rulings 25A/76; living-work 7A). Residual 3 parity (2026-12-30): registry `quoteStorage(bytes)` is identical to ledger `quotePrepay(bytes, 1)` — rounded up to whole decimal MB (1,000,000 bytes) x 450 micro-USDC, $0.01 minimum per charge/year (1 MB = 10,000 units, 1 GB-year = 450,000 units). Residual 4: every registry storage charge (genesis/add/replace/sample/tracklist/cover) escrows in `BavStorageLedger` as a committed entry — paidUntil + 90-day grace (locked on-chain; Active -> Grace -> ExportOnly, committed media never deleted), linear vesting to the earned payee, no instant treasury payment and no creator==treasury free leg; the app approves the ledger for storage. Residuals 1-2: vesting is origin-fixed floor-linear (repeated settles never accelerate), and an expired uncommitted claim takeover credits unearned money pull-pattern to the prior payer (`pendingUnearnedRefund` / `withdrawUnearnedRefund`); committed storage stays non-refundable. Platform owner is a ruled 2-of-3 multisig (signer/attestor/Safe addresses in deploy/owner-config.json; Safe supplied 2026-12-29, unverified). The repo is NOT_DEPLOYED; no storage-ledger address exists yet (ledger deploys before the registry, which binds it in its constructor).
