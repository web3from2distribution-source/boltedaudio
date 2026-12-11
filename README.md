# Bolted Audio

**Gumroad, but with music distribution via locked NFT content inside the platform.**

Artists sell music directly to listeners. What the buyer gets is not a download link or a stream that can be taken away — it is a locked music file NFT (a `.bolt` file) that lives in the buyer's own wallet and plays inside the Bolted Audio platform. Lose your phone, keep your music: the copy is yours, recorded on-chain, and it comes back with your wallet.

Bolted Audio is the first music industry release under the DBPrecept Standard.

## Status

- **Test beta (v3).** Both contracts are built and tested (104/104 tests passing) and **deployment-ready, but not yet deployed** to Polygon mainnet. Flattened Remix files and step-by-step browser deployment directions are in [`deploy/`](deploy/DEPLOYMENT-DIRECTIONS.md).
- **Public release: January 15, 2027.** Minting is not live publicly yet.
- **Opening catalog:** the platform launches with Mr. Redd's own past music catalog — content he owns the rights to — as the opening catalog.
- **Unaudited.** No independent security audit yet. Do not use with real funds until it has. See [SECURITY.md](SECURITY.md).

## Repository structure — contracts and app, separate

This repo keeps its smart contracts and its app cleanly separated. No code from any other project or repo is mixed in.

- **`contracts/` — smart contracts only.** `BoltedAudioValueRegistry.sol` is the platform, `BoltedCommissionCampaigns.sol` is the separate commission-campaign / product-slot router that works alongside it, plus `MockUSDC.sol` (test-only). Self-contained: the only imports are the OpenZeppelin library (declared in `package.json`). No app code, no imports from other projects.
- **`app/` — marketplace app only.** One file, `app/index.html`, no build step. It talks to the contract **only** through a configured address plus ABI. It contains no contract code.
- **`test/` — contract tests** for `contracts/`.
- **`docs/` — design specs**, including [docs/wots-content-unlock.md](docs/wots-content-unlock.md) (the .bolt key file) and [docs/commission-campaigns.md](docs/commission-campaigns.md) (affiliate campaigns + product slots).
- **`deploy/` — Remix deployment kit.** Flattened single-file versions of both contracts (dependencies inlined, verified to compile standalone with the exact tested settings) plus [deploy/DEPLOYMENT-DIRECTIONS.md](deploy/DEPLOYMENT-DIRECTIONS.md): copy from GitHub into Remix, deploy registry → campaigns → wire the set-once router, read-back checks, app address setup, PolygonScan verification inputs.

**The contracts are the platform law; the app is one interface to them.** Either can be used without the other: deploy and use the registry from any interface, or point this app at a deployed registry by setting one address. If this app disappeared tomorrow, profiles, tracks, files, pins, and playback rights would still exist on-chain exactly as the contract defines them.

## The marketplace app

`app/index.html` is a single-file music NFT marketplace (Gumroad-style storefront, mobile-usable, no build step — open it or host it as a static page):

- **Connect wallet** (MetaMask/injected), Polygon (137) enforced with a switch prompt.
- **Free automatic profile:** on connect the app checks the `profiles` getter; with no profile it offers one-click free creation (gas only), and the contract also auto-creates it on first mint/sample/track.
- **Marketplace browse:** pinned copies for sale grouped into **product slots** — one seller + track + price shown as **"30x copies"** with a quantity selector — and tracks open for minting. Slot counts update live as copies sell; a slot disappears at zero. Quantity checkout settles atomically in one transaction at the per-copy split. Hear a sample (0.01 USDC once per wallet per track, then free), buy a pinned copy, or mint single/batch (10–100) copies — every action shows the exact USDC split from the contract quote functions plus Polygon gas estimated / on hold / actual / remainder, as separate lines, before signing.
- **Artist storefront:** look up any artist wallet — profile, their tracks, their pinned listings — or load your own.
- **Sell your music:** register a track free (MP3/MP4/WAV, description ≤200 bytes, SHA-256 content hash computed locally from the master file if you pick it), set your price, mint copies, pin/unpin your files on the sales page (0.01 USDC each).
- **Library + player:** your owned `.bolt` files and in-app audio/video player. **The player does not start unless both are in alignment** — your .bolt key file uploaded, its lines matching the NFTs your wallet owns, and each line matching that NFT's own WOTS pattern anchored on-chain (`ownerOf` + `canPlay` + `tokenWotsPkHash` checked on-chain); misalignment locks the player and shows matched/missing/extra/pattern-mismatched with a Sync/reprint path. Send/gift on your decision alone (no permit) with the exact send-fee split shown first.
- **Commission campaigns:** every seller can create a Gumroad-style campaign for the copies they have for sale — seller-chosen rate up to 50%, optional expiry — and affiliates join free and **pin the campaign slot onto their own profile**, displayed there badged as a commission item with the rate shown. Purchases from the affiliate's profile slot pay them per copy automatically — tracking is the on-chain pin record plus sale events, not link parameters; share links (`?profile=<wallet>&campaign=<id>`) are just a door to the profile. Commission comes out of the seller's proceeds; the buyer's price never changes. Earnings display in-app and settle instantly to the affiliate wallet.
- **.bolt key file manager:** generate/upload your WOTS content key file (one signature line per owned NFT — 100 NFTs = 100 lines in 1 file), sync it against your library, anchor each NFT's own WOTS pattern on-chain. The file **never rotates**: it is read to permit plays (free, lines not consumed) and presented to permit a buy, sell, or transfer (gas + platform fees). Every catalog change downloads a newly printed file — lines for NFTs you still possess kept exactly, lines for NFTs you no longer possess edited out.

**Honest status:** the app ships with `CONTRACT_ADDRESS` and `CAMPAIGNS_ADDRESS` set to the zero address and a visible "test beta — not yet deployed" banner; every transaction stays disabled until that one constant is set to the deployed, verified Polygon registry address. It never pretends to be live. Media hosting (cover art, samples, masters at https:// or ipfs:// URIs) is the artist's to provide; production streaming should use encrypted masters with a key-delivery check, since chain state is public.

## How it works

One registry contract — `BoltedAudioValueRegistry` — mints the platform's music NFTs and checks what can play or not. It never holds anyone's wallet, keys, or money: every payment moves straight from payer to artist, seller, and/or platform treasury in USDC on Polygon. **The only payment types are POL (gas) and USDC on Polygon.**

**No player NFT. No profile fee.** There is nothing to buy before you can listen or sell:

- **Profile — free, automatic, one per wallet.** Generated when your wallet logs in / first interacts (`registerProfile`, also auto-created on first track creation, mint, or sample). Your profile is your library + player + profile surface. Your library is simply the `.bolt` files your wallet owns (enumerable on-chain).
- **The music.** Artists register a track (cover art, playable sample, master media), set their own per-copy price (zero allowed), and listeners mint copies lazily — artists pay nothing upfront.
- **Samples cost 0.01 USDC once.** `hearSample` charges $0.01 to the artist the first time a wallet hears a track's sample; repeat listens are free, and the artist hears their own sample free.

### The one golden rule

> **If the NFT was not created here, it cannot be opened or played here. Music made here cannot be played anywhere else.**

`canPlay(fileId, wallet)` enforces it: the file must have been minted by this registry, be owned by the wallet, the wallet must have its (free) profile, and the file must not be frozen. That closed circuit is the point — exclusive content an artist can sell directly, that a buyer genuinely owns inside the platform.

### WOTS content unlock — the .bolt key file

Masters are encrypted before hosting; the registry stores the encrypted payload URI and the SHA-256 `contentHash` of the plaintext master. **Each NFT is programmed with its own independent WOTS pattern** — derived per tokenId from the owner's content seed and anchored on-chain against that token at mint (`tokenWotsPkHash`), instead of the credential coming from the app. What unlocks playback is the **WOTS signature line for that token's pattern** in the owner's `.bolt` key file — **one line per owned NFT, so 100 NFTs = 100 independent patterns and 100 lines in 1 file**. The app only prints and reads lines; the pattern belongs to the NFT. **The file key is used in conjunction with the owned music NFTs to start the player, and without both in alignment it will not start.** The file is uploaded like the WOTS file within Stork Wallet, **but it never rotates**: it is either simply **read to permit plays** (free, lines are standing credentials, not consumed by playing) or **presented to permit a buy, sell, or transfer** (gas + platform fees). Any change within the music catalog is presented in the **newly printed (but never rotating)** file download — signatures for NFTs still possessed kept exactly, signatures for NFTs no longer possessed edited out — so the file you hold always matches the library you own. At play time the system verifies the line's signature **against the NFT's anchored pattern** and re-checks on-chain ownership (`ownerOf` + `canPlay`). **Any transfer clears the token's anchored pattern on-chain** and the new owner anchors their own — an old copied file cannot play music you no longer own, because its line no longer matches the chain. Revocation is by pattern-clearing + ownership check, not file deletion.

Honest frame: **WOTS signs, AES encrypts** — the token's WOTS pattern (w = 16, Keccak-256, 2,144-byte signature, one pattern per NFT signing only its own unlock challenge) is the post-quantum credential authorizing the per-track AES key; it never encrypts anything itself. The contract anchors only public patterns, never secrets; re-anchoring after a buy/receive is free (gas only) via `anchorTokenWots` / `anchorTokenWotsBatch`, so any app or key service can verify a line against the NFT itself. Content keys are a **separate seed and file from any vault spend keys** — a stolen key file cannot move NFTs or money, though it must be guarded like a house key for content you still own. Full spec, file format, lifecycle, and what is still stubbed (encrypted-master hosting + key delivery): [docs/wots-content-unlock.md](docs/wots-content-unlock.md).

### Commission campaigns and product slots

Every seller can create a **commission campaign** for the music NFTs they have for sale, Gumroad-style: set a rate (up to 50%), affiliates join and **pin the campaign's product slot onto their own profile** — deliberate, on-chain, easier to track than linkshare — where it displays badged as a commission item with the rate shown, and earn that rate on every copy sold from their profile, paid instantly out of the seller's proceeds, never added on top for the buyer and never taken from the artist/treasury fee cents. Share links point to the affiliate profile; attribution is the pin record plus the sale event. Sellers can list **multiple copies in one product slot** (same seller + track + price, shown as "30x copies"); buyers choose how many to buy, and the quantity settles atomically in one transaction at the **per-copy** split (price + send fee each — no batch discount on sales). Affiliates earn per copy, so moving a whole slot earns on every copy in it. Campaigns and slot checkout live in a separate contract, `BoltedCommissionCampaigns`, which never holds funds or NFTs and settles through one set-once-authorized registry hook. Full design, worked example, and open questions: [docs/commission-campaigns.md](docs/commission-campaigns.md).

### Sales page: pin / lock, unpin / unlock

Holders pin (lock) a copy onto the sales page at their price with `pinForSale`, and unpin (unlock/remove) it with `unpinFromSale`. Each pin or unpin action costs **0.01 USDC** to the treasury. Pinned copies are buyable via `buyPinned`. Copies also move person to person (gifts, P2P, wholesale batches of one track) through the registry's transfer functions — sending is the owner's decision alone; **no permit is required for NFT sends**. Plain ERC-721 transfers are blocked so copies always move inside the circuit, where the artist still gets their share.

## Where the money goes

**Every BAV fee is calculated on top of the actual cost of the transaction itself.** Network gas fees are separate, per action, whatever the network requests for each action independently. The USDC platform fee (exact split, below) and the POL network gas (estimated / held / actual / remainder) are **two separate lines, never blended**:

> **Total cost = artist price + platform fee + network gas**

Quote functions return the platform split; the interface shows the gas line per action. The table below is the USDC line only — add that action's POL gas for the full cost.

Creating NFTs costs **0.01 USDC per copy** (100 copies = $1.00), on top of the artist's copy price. Sending costs **0.02 USDC on top of transaction (gas) fees**, split $0.01 to the treasury and $0.01 to the artist — **if the sender is the artist, the send fee is only $0.01** (treasury cent only; nobody pays themselves). Fees come only from mints, transfers, pin/unpin, and the once-only sample. No player fee, no profile fee, no listing fee. Every fee-bearing function emits a `FeeBreakdown` event (payer, action, artist amount, seller amount, treasury amount, total — amounts always sum to the total), and quote views (`quoteMint`, `quoteBatchMint`, `quoteTransfer`, `quoteBuyPinned`, `quoteSample`, and the campaigns contract's `quoteCampaignBuy` / `quoteSlotBuy`) return the exact split **before** signing, so an interface can show exactly where every cent will go.

| Action | Payer pays (USDC, + POL gas) | Artist gets | Seller gets | Treasury gets |
|---|---|---|---|---|
| Create profile / create track | $0 | — | — | $0 |
| Hear sample (once per wallet per track) | $0.01 | $0.01 | — | $0 |
| Mint 1 copy (artist price $0.25) | $0.26 | $0.25 | — | $0.01 |
| Mint batch 10–100 (price $0.25, 100 shown) | $26.00 | $25.00 | — | $1.00 |
| Send/gift 1 copy (+ gas) | $0.02 | $0.01 | — | $0.01 |
| Artist sends own copy (+ gas) | $0.01 | — | — | $0.01 |
| Send batch (same track, ≤100, + gas) | $0.02 flat | $0.01 | — | $0.01 |
| Pin or unpin on sales page | $0.01 | — | — | $0.01 |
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
- **Contracts:** single ERC-721 registry (enumerable, so libraries list on-chain; 24,524 bytes) plus the separate `BoltedCommissionCampaigns` router (9,997 bytes) for affiliate campaigns and product-slot checkout, wired into the registry set-once. OpenZeppelin, Solidity 0.8.24, Cancun, viaIR, optimizer 200 runs.
- **Metadata:** full on-chain JSON with guaranteed non-blank image (artist cover art or on-chain SVG fallback); `animation_url` points at track media.
- **Playback gating:** `canPlay` / `getPlaybackData` return the master URI only when allowed; `getSamplePlayback` does the same for samples. Chain state is public, so masters are hosted encrypted and unlocked by the signature line for each NFT's own WOTS pattern (anchored on-chain per tokenId at mint, cleared on transfer, re-anchored by each new owner), with the anchored pattern + `ownerOf` + `canPlay` re-checked at play time — see [docs/wots-content-unlock.md](docs/wots-content-unlock.md). Key delivery for encrypted masters is the pending production step; test beta is honest about that in the app.
- **Media types:** MP3, MP4, WAV only. No code can be registered as a track.

## Tests

```bash
npm install
npx hardhat test
```

`contracts/MockUSDC.sol` is test-only (tests place its code at the real Polygon USDC address locally). Never deploy it anywhere real.

## License

MIT — see [LICENSE](LICENSE). Copyright © 2026 Office of Arshad Khalil Redd.

## Contact

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [X / Twitter](https://x.com/web3from2build)
