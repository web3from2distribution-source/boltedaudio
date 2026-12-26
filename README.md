# Bolted Audio

**Your work. Your price. Locked to your buyers.**

Artists sell music directly to listeners. What the buyer gets is not a download link or a stream that can be taken away — it is a locked music file NFT (a `.bolt` file) that lives in the buyer's own wallet and plays inside the Bolted Audio platform. Lose your phone, keep your music: the copy is yours, recorded on-chain, and it comes back with your wallet.

Bolted Audio is the first music industry release under the DBPrecept Standard.

## Status

- **Test beta (v3).** Both contracts, the app, and the key server are built and tested — **123/123 Hardhat tests passing**, plus **37/37 key-server tests** (`node test/key-server-wots.test.mjs`) — and **deployment-ready pending final review, but not yet deployed** to Polygon mainnet. Flattened Remix files and step-by-step browser deployment directions are in [`deploy/`](deploy/DEPLOYMENT-DIRECTIONS.md). Deployed sizes: registry **22,366 bytes** (2,210 bytes of headroom under the 24,576 limit), campaigns **10,578 bytes**. Slither: **0 High**; 3 Medium `unused-return` (benign, in campaigns), 13 Low, 7 Info.
- **Public release: January 15, 2027.** Minting is not live publicly yet.
- **Launch catalog:** the platform launches with Mr. Redd's own past music — content he owns the rights to — as the opening catalog.
- **Unaudited.** No independent security audit yet. Do not use with real funds until it has. See [SECURITY.md](SECURITY.md).

## Repository structure — contracts and app, separate

This repo keeps its smart contracts and its app cleanly separated. No code from any other project or repo is mixed in.

- **`contracts/` — smart contracts only.** `BoltedAudioValueRegistry.sol` is the platform, `BoltedCommissionCampaigns.sol` is the separate commission-campaign / product-slot router that works alongside it, plus `MockUSDC.sol` (test-only). Self-contained: the only imports are the OpenZeppelin library (declared in `package.json`). No app code, no imports from other projects.
- **`app/` — marketplace app only.** One file, `app/index.html`, no build step. It talks to the contract **only** through a configured address plus ABI. It contains no contract code.
- **`test/` — contract tests** for `contracts/`.
- **`bav-key-server.mjs` — key server** (repo root). Receives ciphertext only (the artist encrypts in the app before upload; plaintext is rejected), hosts/pins ciphertext, and releases per-track decryption keys only on full alignment (see below). Never sends a chain transaction.
- **`docs/` — design specs**, including [docs/wots-content-unlock.md](docs/wots-content-unlock.md) (the .bolt key file), [docs/commission-campaigns.md](docs/commission-campaigns.md) (affiliate campaigns + product slots), and [docs/encryption-format.md](docs/encryption-format.md) (the `.boltenc` v1 encrypted-master format shared by upload, key server, and app player).
- **`deploy/` — Remix deployment kit.** Flattened single-file versions of both contracts (dependencies inlined, compile-verified standalone with the exact tested settings — solc **0.8.24 pinned**, cancun, viaIR, optimizer 200 — reproducing the tested deployed sizes, 22,366 / 10,578 bytes) plus [deploy/DEPLOYMENT-DIRECTIONS.md](deploy/DEPLOYMENT-DIRECTIONS.md): copy from GitHub into Remix, deploy registry → campaigns → wire the set-once router, read-back checks, app address setup, PolygonScan verification inputs.

**The contracts are the platform law; the app is one interface to them.** Either can be used without the other: deploy and use the registry from any interface, or point this app at a deployed registry by setting one address. If this app disappeared tomorrow, profiles, tracks, files, pins, and playback rights would still exist on-chain exactly as the contract defines them.

## The marketplace app

`app/index.html` is a single-file music NFT marketplace (Gumroad-style storefront, mobile-usable, no build step — open it or host it as a static page):

- **Connect wallet** (MetaMask/injected), Polygon (137) enforced with a switch prompt.
- **Free automatic profile:** on connect the app checks the `profiles` getter; with no profile it offers one-click free creation (gas only), and the contract also auto-creates it on first mint/sample/track.
- **Marketplace browse:** pinned copies for sale grouped into **product slots** — one seller + track + price shown as **"30x copies"** with a quantity selector — and tracks open for minting. Slot counts update live as copies sell; a slot disappears at zero. Quantity checkout settles atomically in one transaction at the per-copy split. Hear a sample (0.01 USDC once per wallet per track, then free), buy a pinned copy, or mint single/batch (app shows 10–100; V2 contract mint ceiling 10,000, locked in UI until revenue/operations unlock) copies — every action shows the exact USDC split from the contract quote functions plus Polygon gas estimated / on hold / actual / remainder, as separate lines, before signing. Every pinned/campaign/slot purchase carries a buyer-set **`maxTotal` price guard** (the app passes exactly the quoted total): if a seller unpins and re-pins higher between quote and execution, settlement reverts instead of charging more. Batch mints are anchored-only and carry **`expectedFirstTokenId`**, so a front-running mint reverts the batch instead of mis-anchoring every copy's WOTS pattern.
- **Artist storefront:** look up any artist wallet — profile, their tracks, their pinned listings — or load your own.
- **Sell your music:** register a track free (MP3/MP4/WAV, description ≤200 bytes, **cover art required** — token metadata carries the cover image only, never the master), set your price, mint copies, pin your files on the sales page (**0.01 USDC to pin; unpinning is free**, so a seller can always pull a listing). With a key server configured, **you encrypt the master yourself in the app** (AES-256-GCM, `.boltenc` v1) and upload only ciphertext over an authenticated request, with the per-track key wrapped to the server's public key; the server never receives plaintext, hosts/pins only the ciphertext, and returns the `mediaURI` + `contentHash` (SHA-256 of the *plaintext* master, computed locally) that you register on-chain. The plaintext master is never sent to the server and never registered on-chain — a plain master URI is public and permanent, and the app refuses one outside an explicit test-only override.
- **Library + player:** your owned `.bolt` files and in-app audio/video player. **The player does not start unless both are in alignment** — your .bolt key file uploaded, its lines matching the NFTs your wallet owns, and each line matching that NFT's own WOTS pattern anchored on-chain (`ownerOf` + `canPlay` + `tokenWotsPkHash` checked on-chain); misalignment locks the player and shows matched/missing/extra/pattern-mismatched with a Sync/reprint path. Encrypted masters **decrypt in memory only** and play from a temporary blob URL — no download, no plain media URL in the page; stopping, changing track, or locking clears the key and revokes the blob, and the released key is session-bound (short-lived server session; re-play re-checks alignment). Send/gift on your decision alone (no permit) with the exact send-fee split shown first.
- **Commission campaigns:** every seller can create a Gumroad-style campaign for the copies they have for sale — seller-chosen rate up to 50%, optional expiry — and affiliates join free and **pin the campaign slot onto their own profile**, displayed there badged as a commission item with the rate shown. Purchases from the affiliate's profile slot pay them per copy automatically — tracking is the on-chain pin record plus sale events, not link parameters; share links (`?profile=<wallet>&campaign=<id>`) are just a door to the profile. **Attribution is pin-required:** commission is only ever paid through an affiliate's pinned profile slot; buying direct from the seller (including direct slot checkout) pays no commission, and there is no caller-named-affiliate path. Affiliates set a personal **`minBps` rate floor** when joining — if the seller later cuts the campaign rate below it, purchases through that affiliate revert instead of settling at the lower rate. Commission comes out of the seller's proceeds; the buyer's price never changes. Earnings display in-app and settle instantly to the affiliate wallet.
- **.bolt key file manager:** generate/upload your WOTS content key file (one signature line per owned NFT — 100 NFTs = 100 lines in 1 file), sync it against your library, anchor each NFT's own WOTS pattern on-chain. The file **never rotates**: it is read to permit plays (free, lines not consumed) and presented to permit a buy, sell, or transfer (gas + platform fees). Downloads can be **encrypted at rest under a passphrase** (PBKDF2-SHA256 + AES-256-GCM; the passphrase is held only in the input field/memory for the session, never persisted or sent anywhere — lose it and that encrypted printing cannot be opened; plain key files still import). Every catalog change downloads a newly printed file — lines for NFTs you still possess kept exactly, lines for NFTs you no longer possess edited out.

**Honest status:** the app ships with `CONTRACT_ADDRESS` and `CAMPAIGNS_ADDRESS` set to the zero address and a visible "test beta — not yet deployed" banner; transactions stay disabled until `CONTRACT_ADDRESS` is set (campaign/slot checkout additionally needs `CAMPAIGNS_ADDRESS`) to the deployed, verified Polygon addresses (and `KEY_SERVER_URL` to the hosted key server). It never pretends to be live. Cover art is hosted at an https:// or ipfs:// URI the artist provides; masters (and, by default, samples) are encrypted by the artist in the app before upload and only the ciphertext is hosted/pinned — the server never receives plaintext — since chain state is public — `tracks(trackId).mediaURI` must only ever point at a `.boltenc` container. See [docs/encryption-format.md](docs/encryption-format.md).

## How it works

One registry contract — `BoltedAudioValueRegistry` — mints the platform's music NFTs and checks what can play or not. It never holds anyone's wallet, keys, or money: every payment moves straight from payer to artist, seller, and/or platform treasury in USDC on Polygon. **The only payment types are POL (gas) and USDC on Polygon.**

**No player NFT. No profile fee.** There is nothing to buy before you can listen or sell:

- **Profile — free, automatic, one per wallet.** Generated when your wallet logs in / first interacts (`registerProfile`, also auto-created on first track creation, mint, or sample). Your profile is your library + player + profile surface. Your library is simply the `.bolt` files your wallet owns (enumerable on-chain).
- **The music.** Artists register a track (cover art, playable sample, master media), set their own per-copy price ($0.45 minimum: 45 minutes at $0.01/minute), and listeners mint copies lazily — artists pay nothing upfront.
- **Samples cost 0.01 USDC once.** `hearSample` charges $0.01 to the artist the first time a wallet hears a track's sample; repeat listens are free, and the artist hears their own sample free.

### The one golden rule

> **If the NFT was not created here, it cannot be opened or played here. Music made here cannot be played anywhere else.**

`canPlay(fileId, wallet)` enforces it: the file must have been minted by this registry, be owned by the wallet, the wallet must have its (free) profile, and neither the file nor its track may be frozen, nor the registry paused. Track-level takedown (`freezeTrack`, owner-only) blocks minting, pinning, pinned sales, samples, and playback for a whole track — holders can still transfer copies or unpin listings to exit — and ownership can never be renounced (`renounceOwnership` reverts), so a paused/frozen platform can always be recovered by its owner. That closed circuit is the point — exclusive content an artist can sell directly, that a buyer genuinely owns inside the platform.

### WOTS content unlock — the .bolt key file

Masters are encrypted before hosting; the registry stores the encrypted payload URI and the SHA-256 `contentHash` of the plaintext master. **Each NFT is programmed with its own independent WOTS pattern** — derived per tokenId from the owner's content seed and anchored on-chain against that token at mint (`tokenWotsPkHash`), instead of the credential coming from the app. What unlocks playback is the **WOTS signature line for that token's pattern** in the owner's `.bolt` key file — **one line per owned NFT, so 100 NFTs = 100 independent patterns and 100 lines in 1 file**. The app only prints and reads lines; the pattern belongs to the NFT. **The file key is used in conjunction with the owned music NFTs to start the player, and without both in alignment it will not start.** The file is uploaded like the WOTS file within Stork Wallet, **but it never rotates**: it is either simply **read to permit plays** (free, lines are standing credentials, not consumed by playing) or **presented to permit a buy, sell, or transfer** (gas + platform fees). Any change within the music catalog is presented in the **newly printed (but never rotating)** file download — signatures for NFTs still possessed kept exactly, signatures for NFTs no longer possessed edited out — so the file you hold always matches the library you own. At play time the system verifies the line's signature **against the NFT's anchored pattern** and re-checks on-chain ownership (`ownerOf` + `canPlay`). **Any transfer clears the token's anchored pattern on-chain** and the new owner anchors their own — an old copied file cannot play music you no longer own, because its line no longer matches the chain. Revocation is by pattern-clearing + ownership check, not file deletion.

Honest frame: **WOTS signs, AES encrypts** — the token's WOTS pattern (w = 16, Keccak-256, 2,144-byte signature, one pattern per NFT signing only its own unlock challenge) is the post-quantum credential authorizing the per-track AES key; it never encrypts anything itself. The contract anchors only public patterns, never secrets; re-anchoring after a buy/receive is free (gas only) via `anchorTokenWots` / `anchorTokenWotsBatch`, so any app or key service can verify a line against the NFT itself. Content keys are a **separate seed and file from any vault spend keys** — a stolen key file cannot move NFTs or money, though it must be guarded like a house key for content you still own. Key release is enforced at the key server, not only in the app: `/play` requires a fresh single-use wallet signature, the token's WOTS line verifying against its anchored pattern, current `ownerOf` ownership, `canPlay`, and ciphertext/key/URI binding (the on-chain `mediaURI` must be the URI the server issued; the player verifies `SHA-256(decrypted) == contentHash` before playing) — any failure returns no key. Keys are session-bound and held in memory only. Full spec, file format, and lifecycle: [docs/wots-content-unlock.md](docs/wots-content-unlock.md) and [docs/encryption-format.md](docs/encryption-format.md).

### Commission campaigns and product slots

Every seller can create a **commission campaign** for the music NFTs they have for sale, Gumroad-style: set a rate (up to 50%), affiliates join and **pin the campaign's product slot onto their own profile** — deliberate, on-chain, easier to track than linkshare — where it displays badged as a commission item with the rate shown, and earn that rate on every copy sold from their profile, paid instantly out of the seller's proceeds, never added on top for the buyer and never taken from the artist/treasury fee cents. Share links point to the affiliate profile; attribution is the pin record plus the sale event. Sellers can list **multiple copies in one product slot** (same seller + track + price, shown as "30x copies"); buyers choose how many to buy, and the quantity settles atomically in one transaction at the **per-copy** split (price + send fee each — no batch discount on sales). Affiliates earn per copy, so moving a whole slot earns on every copy in it. Campaigns and slot checkout live in a separate contract, `BoltedCommissionCampaigns`, which never holds funds or NFTs and settles through one set-once-authorized registry hook. The router wiring is guarded: `commissionRouter` is a public getter with a `CommissionRouterSet` event, and `setCommissionRouter` (set-once, irreversible) reverts unless the address is a deployed contract whose `registry()` points back at this registry — a wrong address cannot be wired in silently. Every campaign/slot purchase carries the buyer's `maxTotal` guard on the whole checkout total. Full design, worked example, and open questions: [docs/commission-campaigns.md](docs/commission-campaigns.md).

### Sales page: pin / lock, unpin / unlock

Holders pin (lock) a copy onto the sales page at their price with `pinForSale` (**0.01 USDC** to the treasury), and unpin (unlock/remove) it with `unpinFromSale` (**free** — no USDC moves, so a seller with no balance or allowance can always pull a mispriced or frozen-track listing). Pinned copies are buyable via `buyPinned(tokenId, maxTotal)`, where `maxTotal` is the buyer's price guard: settlement reverts if the total charge (price + send fee) exceeds it. There is no "0 = no guard" mode. Copies also move person to person (gifts, P2P, wholesale batches of one track) through the registry's transfer functions — sending is the owner's decision alone; **no permit is required for NFT sends**. Plain ERC-721 transfers are blocked so copies always move inside the circuit, where the artist still gets their share.

## Where the money goes

**Every BAV fee is calculated on top of the actual cost of the transaction itself.** Network gas fees are separate, per action, whatever the network requests for each action independently. The USDC platform fee (exact split, below) and the POL network gas (estimated / held / actual / remainder) are **two separate lines, never blended**:

> **Total cost = artist price + platform fee + network gas**

Quote functions return the platform split; the interface shows the gas line per action. The table below is the USDC line only — add that action's POL gas for the full cost.

Creating NFTs costs **0.01 USDC per copy** (100 copies = $1.00), on top of the artist's copy price. Sending costs **0.02 USDC on top of transaction (gas) fees**, split $0.01 to the treasury and $0.01 to the artist — **if the sender is the artist, the send fee is only $0.01** (treasury cent only; nobody pays themselves). Fees come only from mints, transfers, pinning, and the once-only sample. Unpinning, profiles, and track creation are free. No player fee, no profile fee, no listing fee. Every fee-bearing function emits a `FeeBreakdown` event (payer, action, artist amount, seller amount, treasury amount, total — amounts always sum to the total), and quote views (`quoteMint`, `quoteBatchMint`, `quoteTransfer`, `quoteBuyPinned`, `quoteSample`, and the campaigns contract's `quoteCampaignBuy` / `quoteSlotBuy`) return the exact split **before** signing, so an interface can show exactly where every cent will go.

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
| Buy 4 copies from a slot (listed $0.50, 10% campaign) | $2.08 | $0.04 | $1.80 net ($0.20 commission to affiliate) | $0.04 |

Worked example: a fan mints one copy of a $0.25 track. Before signing, the interface calls `quoteMint` and shows two separate lines — USDC: artist $0.25 + treasury $0.01 = **$0.26**; POL: network gas for this action, estimated and held up front. Total cost = $0.25 + $0.01 + gas. After execution, the `FeeBreakdown` event confirms the USDC split on-chain, and the interface shows actual gas used and the remainder.

### Gas on hold, shown exactly

Every BAV action interface must show the two lines separately — USDC platform fee (exact split) and POL network gas — never blended into one number:

1. **Before signing:** the USDC fee split (from the quote view), the estimated POL gas, and the **gas amount held/reserved up front**.
2. **After execution:** actual gas used, and the **remainder** — what stays held as reserve/deposit versus what was consumed.

If an action routes through an ERC-4337 smart account, the reserve is the EntryPoint deposit: prefund held up front, `actualGasCost` consumed, remainder staying as deposit for the next action — all three numbers shown. For direct MetaMask sends, show estimated vs. actual POL gas with the same hold/reserve framing. No hidden holds: held, used, and remainder are always displayed, and the contract's `FeeBreakdown` events carry the USDC amounts needed to reconstruct the display after the fact.

## Architecture

- **Chain:** Polygon (137). **Payments:** POL for gas, native USDC on Polygon (`0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`, 6 decimals) for everything else. No other payment types.
- **Contracts:** single ERC-721 registry (enumerable, so libraries list on-chain; **22,366 bytes** deployed, 2,210 bytes of headroom) plus the separate `BoltedCommissionCampaigns` router (**10,578 bytes**) for affiliate campaigns and product-slot checkout, wired into the registry set-once with code/registry checks and a public getter + event. OpenZeppelin 5.6.1, Solidity **0.8.24 pinned** (`pragma solidity 0.8.24` in both contracts), Cancun, viaIR, optimizer 200 runs. Measured gas: `buySlotViaAffiliateProfile` for 100 copies = 10,195,519; anchored `buyBatch` of 100 = 16,305,658 — both far under Polygon's block gas limit; the cost is a display concern (gas-on-hold line), not a safety one.
- **Metadata:** full on-chain JSON; `image` is the artist's cover-art URI (the app requires cover art at track creation, so tokens are never imageless in practice). The media URI is **never** embedded in metadata — no `animation_url`, no on-chain SVG fallback — so metadata viewers can never become a playback path to the master.
- **Playback gating:** `canPlay` / `getPlaybackData` return the master URI only when allowed; `getSamplePlayback` does the same for samples — but chain state is public (`tracks()` exposes both URIs to anyone), so those views are a front-end convenience, not the lock. The lock is encryption: masters are `.boltenc` ciphertext (AES-256-GCM, per-track key), and the key server releases the key only on full alignment — fresh wallet signature + the token's WOTS line vs its anchored pattern (anchored on-chain per tokenId at mint, cleared on transfer, re-anchored by each new owner) + `ownerOf` + `canPlay` + ciphertext/key/URI binding, with the player verifying the plaintext hash after decryption. Samples are client-encrypted the same way, and `/sample` releases the sample key only on on-chain entitlement (`hasHeardSample`, the once-paid $0.01 record, or being the artist) — reading `sampleURI` directly yields ciphertext. See [docs/wots-content-unlock.md](docs/wots-content-unlock.md) and [docs/encryption-format.md](docs/encryption-format.md).
- **Key server:** `bav-key-server.mjs` (repo root) receives **ciphertext only** (`POST /upload`, authenticated by fresh wallet signature; **the artist encrypts in the app before upload and plaintext uploads are rejected**), stores/pins only the `.boltenc` ciphertext plus the track key post-quantum hybrid-wrapped (ML-KEM-768 + X25519, wrap v2; automatic, no extra artist step) to its public key (`GET /server-key`), and unwraps/releases the per-track decryption key only when **all alignments hold**: fresh single-use wallet signature, the token's WOTS line from the owner's `.bolt` key file verifying against that NFT's anchored pattern (`tokenWotsPkHash[tokenId]`; a zero/cleared pattern hard-fails), current `ownerOf` ownership, `canPlay`, and the ciphertext/key/URI binding. Key custody is stated honestly in docs/encryption-format.md: whoever holds the server secret keys plus the public ciphertext could decrypt masters, so guard and back it up with `DATA`. It reads the registry through its real ABI — track, `contentHash`, URIs, and entitlement all come from the chain, never from the caller. The two-key rule is enforced at key release, not only in the app — calling `/play` directly without the key file gets no key. Key release is session-bound (short-lived HMAC session token, default 10 minutes; keys held in memory only). Secrets come from environment variables only (`RPC_URL`, `BAV_ADDRESS`; `PINATA_JWT` optional for IPFS pinning, plus `PUBLIC_BASE_URL`, `PINATA_GATEWAY`, `SESSION_SECRET`, `SESSION_TTL_SECONDS`, `MAX_UPLOAD_BYTES`, `SERVER_KEY_JSON`/`SERVER_KEY_PATH`, `DATA`, `PORT`). **Back up `DATA` and the server key: losing either loses every per-track key, and ciphertext on IPFS becomes permanent noise.** Run it behind HTTPS only. Request format is documented in the file header; standalone tests: `node test/key-server-wots.test.mjs` (37/37; needs `npm install`).
- **Media types:** MP3, MP4, WAV only. No code can be registered as a track.

## Tests

```bash
npm install
npx hardhat test                 # 123/123
node test/key-server-wots.test.mjs   # 37/37
```

`contracts/MockUSDC.sol` is test-only (tests place its code at the real Polygon USDC address locally). Never deploy it anywhere real.

## License

Proprietary — All Rights Reserved. See [LICENSE](LICENSE). Copyright © 2026 Office of Arshad Khalil Redd.

## Contact

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [X / Twitter](https://x.com/web3from2build)

## Size correction (low 67, from c81608d)

Older size/optimizer numbers above (e.g. 22,366 / 10,578 bytes, optimizer 200) are stale and superseded. At c81608d, PROOF-LOG records optimizer_runs=50, Registry 24,543 bytes (33 B EIP-170 margin), BavStorageLedger 9,752, CampaignsV2 4,153. Re-measure both contracts at final HEAD after Luna critical/high/medium fixes and update this section + PROOF-LOG before any deploy; do not deploy on stale numbers.
