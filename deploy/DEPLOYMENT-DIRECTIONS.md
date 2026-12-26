# Bolted Audio — Deployment Directions (Remix + MetaMask, Polygon mainnet)

## V2 (current — supersedes V1 steps below)  Deploy from `contracts/v2/` in this order:  Libraries in `contracts/v2/BavRestLibs.sol` are `internal` — do **not** deploy or link them separately; they are inlined. Deploy in this order: 1. `BavStorageLedger` (`contracts/v2/BavStorageAndIdentity.sol`) — constructor: `(usdc, pricePerByteYear, graceSeconds)`. **Ruling4 ruled: pricePerByteYear=9 ($0.45/GB/year exact), graceSeconds=7776000 (grace 90d), constructor `(usdc, 9, 7776000)`. Ruling5 pending; pricePerByteYear/graceSeconds are ruled values, not placeholders — do not deploy until ruling5/final review.** 2. `BavProfileIdentity` (same file) — constructor: `()`. 3. `BoltedAudioValueRegistryV2` (`contracts/v2/BoltedAudioValueRegistryV2.sol`) — constructor: `(usdc, FeeSchedule{10000,10000,10000,10000,10000}, 450000)` (450000 = minPinPrice). **Owner and treasury are pinned to CREATOR `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`** (no treasury argument). Read back `owner()` and `treasury()` — both must equal CREATOR before wiring anything. 4. `BoltedCommissionCampaignsV2` (`contracts/v2/BoltedCommissionCampaignsV2.sol`) — constructor: `(registry)` (address from step 3). Simulated total deployment gas ≈ **8.42M** (simulation only, not a quote). 5. Wiring requires the **CREATOR key** (owner-only): `registry.setCommissionRouter(campaigns)`, plus any `setBindingAttestor(...)`, `setPaused(...)`/`freezeTrack(...)`, and verifier/attestor configuration. A non-CREATOR deployer key cannot do these — plan the signing session around the CREATOR wallet. 6. App: do **not** flip `REGISTRY_V2` live until the verified V2 registry address is set in the same commit. Non-CREATOR wallets must `createAccount()` before create/mint/buy (`AccountRequired` otherwise); CREATOR is exempt.  The V1 flattened Remix kit and steps below are retained for the V1 beta only; do not deploy V1 files for a V2 launch.  ---  Browser path only. No terminal. Two contracts, deployed in order, then wired
together once, then the app and key server are pointed at them.

**Status: test beta, unaudited, deployment-ready pending final review — not
yet deployed.** Public release is January 15, 2027; minting is not live
publicly yet. First real-money actions after deployment should be small (your
own track, your own wallet) until the full loop is proven live:
upload → create track → mint → pin → buy → play.

**Deployment order (do not change):**
1. `BoltedAudioValueRegistry` — constructor arg: `treasury_`
2. `BoltedCommissionCampaigns` — constructor arg: `registry_` (address from step 1)
3. On the registry: `setCommissionRouter(campaignsAddress)` — **SET-ONCE and
   irreversible**, with the pre-checks in Step 5. The first valid router is
   permanent.
4. Read-backs (Step 6), app config (Step 7), key server (Step 8),
   PolygonScan verification (Step 9).

**Files to deploy from (in this repo, `deploy/` folder):**
- `Remix_BoltedAudioValueRegistry.sol` — flattened single file, OpenZeppelin
  dependencies inlined, single SPDX line, `pragma solidity 0.8.24` pinned
- `Remix_BoltedCommissionCampaigns.sol` — same

Both are compile-verified standalone with the exact tested settings and
reproduce the tested deployed sizes: registry **22,366 bytes** (limit
24,576 — 2,210 bytes of headroom; Remix may still warn the contract is
large, that warning is expected), campaigns **10,578 bytes**. Test state
behind this kit: 123/123 Hardhat tests, 37/37 key-server tests; Slither
0 High, 3 Medium `unused-return` (benign, campaigns), 13 Low, 7 Info.

**Never deploy `contracts/MockUSDC.sol`.** It is test-only.

**Encrypted masters only.** Chain state is public: `tracks()` exposes
`mediaURI`/`sampleURI` to anyone, forever. A plain (unencrypted) master
registered on-chain is public and permanent, and nothing can unpublish it.
Production tracks are encrypted by the artist in the app (`.boltenc` v1)
and uploaded as ciphertext only; the key server returns a ciphertext
URI to register — see
Step 8 and `docs/encryption-format.md`.

---

## Before you start — decisions that become final

- **Owner wallet — use a multisig or hardware wallet.** The deployer becomes
  owner of both contracts: pause/unpause, freeze/unfreeze files and whole
  tracks (takedown), treasury changes, and the one-time router wiring. That
  is a single-key risk if it sits on a hot wallet: whoever holds the owner
  key can pause playback/trading platform-wide, and if the key is lost while
  paused or frozen, nobody can unpause. (`renounceOwnership` on the registry
  reverts by design, so ownership can never be renounced into a bricked
  platform — but a *lost* owner key is still unrecoverable.) Recommended:
  deploy from a hardware wallet, then transfer ownership to a multisig —
  registry ownership transfer is two-step (`transferOwnership` then the new
  owner calls `acceptOwnership`; verify `owner()` after), campaigns
  ownership transfer is single-step, so character-check that address twice.
  Do the transfer before announcing anything, and test pause/unpause from
  the new owner once, small.
- **Treasury — a separate wallet from the owner.** The treasury receives
  every platform fee cent. Keep it a different address from the owner so a
  fee-collection wallet compromise cannot pause the platform and an owner
  compromise does not silently redirect fees. It can be changed later by the
  owner (`setTreasury`, instant, owner-only), so it is not irreversible —
  but set it right the first time.
  Current intended treasury (pay wallet):
  `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`
- **POL for gas:** the registry deploy is the large transaction (~22.3 KB of
  bytecode); campaigns and the router wiring are much smaller. MetaMask
  shows the exact POL cost before you confirm each transaction — check it
  every time. Keep at least 2 POL in the deployer wallet to be safe.
- USDC is hardcoded in the registry to native Polygon USDC
  `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`. Nothing to configure.
- Fee constants, the golden rule, WOTS pattern rules, the `maxTotal` price
  guards, and the set-once router are baked into the bytecode. They cannot
  be edited after deployment — only a new deployment changes them, and a new
  deployment starts token/track IDs from 1.

## Step 0 — Get the files into Remix

Option A (GitHub import, recommended): in Remix (remix.ethereum.org),
File Explorer → the GitHub icon ("Clone" / load from GitHub) or
"Load from URL", and pull this repo:
`https://github.com/web3from2distribution-source/boltedaudio`
Then open `deploy/Remix_BoltedAudioValueRegistry.sol`.

Option B (copy/paste): open the file on GitHub, copy the whole file,
create a new file in Remix with the same name, paste.

Note: the registry file is large (~250 KB with dependencies inlined).
Pasting can be slow; GitHub import is smoother. Compile may take a
minute in the browser because viaIR is on — that is normal, wait for it.

## Step 1 — Compiler settings (exact, both contracts)

Solidity Compiler tab in Remix:

- Compiler version: **0.8.24** (exact, not a nightly — both contracts pin
  `pragma solidity 0.8.24`, so any other version refuses to compile)
- Advanced configuration:
  - EVM version: **cancun**
  - Enable optimization: **ON**, runs: **200**
  - viaIR: **ON** ("Enable viaIR" checkbox)

If any of these differ, the deployed bytecode will not match the tested
build and PolygonScan verification will fail. Compile each file and
confirm no red errors (a contract-size warning for the registry is
expected and fine at 22,366 bytes).

## Step 2 — Connect MetaMask to Polygon

Deploy & Run tab → Environment: **Injected Provider — MetaMask**.
Confirm MetaMask is on **Polygon mainnet (chain 137)** and the account
shown is the intended owner wallet (hardware/multisig path per above)
with POL in it.

## Step 3 — Deploy the registry

1. Open `deploy/Remix_BoltedAudioValueRegistry.sol`, compile (Step 1 settings).
2. Deploy & Run tab → Contract dropdown: **BoltedAudioValueRegistry**
   (not an interface or library from the same file).
3. In the Deploy field, enter the treasury address:
   `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`
4. Click **Deploy**, confirm in MetaMask. Check the POL gas shown.
5. When it confirms, copy the deployed contract address from
   "Deployed Contracts" in Remix. Save it. This is the **registry address**.

## Step 4 — Deploy the campaigns contract

1. Open `deploy/Remix_BoltedCommissionCampaigns.sol`, compile (same settings).
2. Contract dropdown: **BoltedCommissionCampaigns**.
3. Deploy field: paste the **registry address** from Step 3.
4. Deploy, confirm in MetaMask.
5. Copy the deployed address. This is the **campaigns address**.

## Step 5 — Wire the router (set-once, irreversible) — pre-checks first

The contract protects this step — `setCommissionRouter` reverts unless the
address is a deployed contract whose `registry()` points back at this
registry — but it cannot protect you from wiring a *different valid*
campaigns deployment. Do every check, in order:

1. In Remix "Deployed Contracts", expand the **campaigns** instance and
   call `registry`. It must return the **registry address from Step 3**,
   character for character. If it returns anything else, stop: that
   campaigns contract was deployed against the wrong registry, and wiring
   it would revert anyway — redeploy campaigns with the right argument.
2. Expand the **registry** instance and call `commissionRouter`. It must
   return the zero address (`0x0000…0000`) — not yet wired.
3. Find `setCommissionRouter` on the registry, paste the **campaigns
   address** from Step 4, and **verify the pasted address against Step 4,
   character by character** (first 6 and last 6 characters at minimum,
   full string if you can). This can never be changed or undone.
4. Click it, confirm in MetaMask (small gas).
5. Immediately call `commissionRouter` on the registry again. It must now
   return the **campaigns address**, and the transaction must show a
   `CommissionRouterSet` event with that same address. If either differs,
   stop and report before doing anything else.

## Step 6 — Read-back checks (do all of these)

In Remix, on the deployed **registry** instance, click each and confirm:

| Call | Expected value |
|---|---|
| `owner` | your deployer/owner wallet address |
| `treasury` | `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27` |
| `USDC` | `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` |
| `commissionRouter` | the campaigns address from Step 4 |
| `name` | `Bolted Audio Value` |
| `symbol` | `BAV` |
| `paused` | `false` |
| `totalSupply` | `0` |
| `profileCount` | `0` |
| `nextTokenId` / `nextTrackId` | `1` / `1` |

On the deployed **campaigns** instance:

| Call | Expected value |
|---|---|
| `owner` | your deployer/owner wallet address |
| `registry` | the registry address from Step 3 |
| `paused` | `false` |
| `nextCampaignId` | `1` |

If any value is wrong, stop and report it before doing anything else.
Do not deploy a second copy to "fix" it without deciding first —
token IDs, track IDs, and the router wiring are permanent per deployment.

If you are moving ownership to a multisig/hardware wallet (recommended),
do it now, before any real track or sale: registry `transferOwnership`
→ new owner `acceptOwnership` → read back `owner()`; campaigns
`transferOwnership` (single-step — character-check) → read back `owner()`.

## Step 7 — Point the app at the contracts and key server

In `app/index.html`, near the top, set the three constants:

```js
const CONTRACT_ADDRESS  = "<registry address from Step 3>";
const CAMPAIGNS_ADDRESS = "<campaigns address from Step 4>";
const KEY_SERVER_URL    = "https://<your key server host>";  // Step 8, no trailing slash needed
```

Until the addresses are set, the app shows its "test beta — not yet
deployed" banner and keeps transactions disabled. That is by design.
Without `KEY_SERVER_URL`, the app cannot fetch the server wrapping key
to upload artist-encrypted masters, and decryption keys cannot be
released, so encrypted playback will not work — do not work around
that by registering plain masters.

## Step 8 — Key server

The key server (`bav-key-server.mjs`, repo root; Node 18+, `npm install` — ethers plus the pinned noble ML-KEM/X25519 libraries)
receives ciphertext only (the artist encrypts in the app before upload;
plaintext uploads are rejected), hosts/pins only ciphertext, and
releases per-track keys only on full alignment (fresh wallet signature +
WOTS line vs the token's anchored pattern + `ownerOf` + `canPlay` +
ciphertext/key/URI binding; samples require on-chain entitlement). It never
sends a chain transaction. Full format: `docs/encryption-format.md`.

Environment:

| Variable | Required | Value |
|---|---|---|
| `RPC_URL` | yes | Polygon RPC endpoint (chain 137) |
| `BAV_ADDRESS` | yes | registry address from Step 3 |
| `PINATA_JWT` | optional | Pinata JWT — pins ciphertext to IPFS (`ipfs://…?filename=<contentHash>.boltenc`) |
| `PUBLIC_BASE_URL` | if no Pinata | public HTTPS base of this server; ciphertext served at `<PUBLIC_BASE_URL>/media/<contentHash>.boltenc` |
| `SESSION_SECRET` | strongly recommended | long random secret for session tokens; unset = per-boot random, sessions die on restart |
| `DATA` | recommended | data directory (default `./bav-data`) — **back this up, see below** |
| `PORT` | optional | default `8787` |
| `SESSION_TTL_SECONDS` | optional | default `600` (10 minutes) |
| `PINATA_GATEWAY` | optional | default `https://gateway.pinata.cloud` |
| `MAX_UPLOAD_BYTES` | optional | default `100000000` |
| `SERVER_KEY_JSON` / `SERVER_KEY_PATH` | optional | server wrapping secret keys (ML-KEM-768 + X25519 hybrid, JSON); unset = generated at `DATA/server-key.json` on first boot. **Back up with `DATA`; rotating them orphans every wrapped key.** Artists hybrid-wrap track keys to the public half served at `GET /server-key`, automatically at upload |

Rules that are not optional:

- **HTTPS only.** Artists upload ciphertext and wrapped keys to
  `POST /upload` and owners receive decryption keys from `POST /play` —
  key release must travel over TLS (reverse proxy in front of the Node
  process). Never expose the raw port publicly. The server never
  receives plaintext masters; the app encrypts before upload and the
  server rejects plaintext.
- **Back up `DATA` and the server key — mandatory.** Together they hold
  every wrapped per-track key and the secret keys that unwrap them
  (files mode 0600). Losing either loses every key: ciphertext pinned
  to IPFS becomes permanent noise and sold copies can never play again.
  Whoever holds the server secret keys plus the public ciphertext could
  decrypt masters, so guard it like money. Back up encrypted, off-host,
  before the first real track, and after every new upload. There is no
  recovery path that does not also become an attack path.
- Set at least one of `PINATA_JWT` / `PUBLIC_BASE_URL`, or uploads
  return `/media` paths that cannot be registered on-chain.
- Publish the `GET /server-key` fingerprint where artists can pin it;
  a swapped server key would let a fake server collect wrapped keys.
- Harden the host like it holds the catalog — because it holds the
  keys to it.

Smoke test after Step 7, small and your own: create your free profile in
the app → upload a test master through the app (app encrypts locally,
uploads ciphertext only, returns `.boltenc` URI + content hash) →
register the track with cover art →
mint one copy → play it (key file aligned, decrypt-in-memory) → pin it
($0.01) → buy it from a second wallet with the quoted `maxTotal` → play
from the second wallet. Only then consider real catalog.

## Step 9 — PolygonScan verification (each contract)

On polygonscan.com → contract address → Contract → Verify and Publish:

- Compiler type: **Solidity (Single file)**
- Compiler version: **v0.8.24+commit.e11b9ed9**
- Open source license: **MIT**
- Optimization: **Yes**, runs **200**
- EVM version: **cancun**
- viaIR: must be enabled in the verification form's advanced/compiler
  settings if offered; if the form cannot set viaIR, use the
  "Standard JSON Input" method instead with viaIR: true in settings.
- Paste the exact flattened file you deployed from
  (`deploy/Remix_*.sol`) as the source.
- Constructor arguments (ABI-encoded, hex without 0x):
  - Registry: the treasury address padded to 32 bytes:
    `000000000000000000000000118fc9f45223ff1d2a0d4631e141938b2160bb27`
  - Campaigns: the registry address padded to 32 bytes (24 zeros +
    the 40 hex characters of the registry address, lowercase).

If verification fails, the usual cause is a compiler-setting mismatch
(viaIR off, wrong EVM version, optimizer runs not 200). Fix the setting,
not the source.

## Warnings, once more

- **MockUSDC: never deploy.**
- **`setCommissionRouter`: set-once, irreversible.** Pre-check
  `campaigns.registry()`, character-check the address, read
  `commissionRouter()` back after.
- **Encrypted masters only.** A plain master URI on-chain is public and
  permanent. Upload through the key server; register only the `.boltenc`
  ciphertext URI it returns. Cover art is required; token metadata
  carries the cover image only, never the master.
- **Owner = pause/freeze/treasury power.** Multisig or hardware wallet,
  treasury a separate wallet. A lost owner key while paused bricks the
  platform; renouncing is blocked on the registry for exactly that reason.
- **Back up the key server's `DATA`** before the first real track.
- **Test beta, unaudited.** Deployment-ready pending final review is not
  audited. Keep first actions small and your own until the full loop —
  upload → mint → pin → buy → play, including an affiliate-profile sale —
  is proven live. Public release January 15, 2027.

> V2 GATE (rulings 13-18): this deploy kit is v1 registry+campaigns only. V2 requires ValidationLib (external, link first), BavStorageLedger, registry constructor (usdc, storageLedger, fees, minPinPrice), setAttestor, optimizer_runs=50, registry 24475B margin 101. Do not deploy v2 from this kit as-is. See docs/rebuild/RULINGS-6-74.md.

## Version banner / library linking (low 68/72, from c81608d)

Banner at top says V2 current and supersedes V1 steps below; V1 flattened Remix kit is retained for V1 beta only - do not deploy V1 files for V2. Verify HEAD + Luna final sign-off (74) before any deploy. Library linking conflict to reconcile before deploy: top banner says BavRestLibs internal/inlined (do not link), while V2 GATE section says ValidationLib is external and must be deployed/linked first. Treat ValidationLib as external-linked unless Luna final scan proves otherwise, record its address in PROOF-LOG, and do not deploy while these sections disagree.
