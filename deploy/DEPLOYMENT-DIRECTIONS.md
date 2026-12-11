# Bolted Audio — Deployment Directions (Remix + MetaMask, Polygon mainnet)

Browser path only. No terminal. Two contracts, deployed in order, then wired
together once.

**Deployment order (do not change):**
1. `BoltedAudioValueRegistry` — constructor arg: `treasury_`
2. `BoltedCommissionCampaigns` — constructor arg: `registry_` (address from step 1)
3. On the registry: `setCommissionRouter(campaignsAddress)` — **SET-ONCE and
   irreversible.** The first non-zero router is permanent. Double-check the
   address character by character before confirming.

**Files to deploy from (in this repo, `deploy/` folder):**
- `Remix_BoltedAudioValueRegistry.sol` — flattened single file, dependencies inlined
- `Remix_BoltedCommissionCampaigns.sol` — flattened single file, dependencies inlined

Both verified to compile standalone and produce the exact tested bytecode
sizes: registry 24,524 bytes deployed (limit 24,576 — Remix will warn the
contract is large; that warning is expected), campaigns 9,997 bytes.

**Never deploy `contracts/MockUSDC.sol`.** It is test-only.

---

## Before you start — decisions that become final

- **Deployer wallet = owner** of both contracts (pause, freeze, treasury
  change, router wiring). Deploy from the wallet you intend to own the
  platform with. Ownership can be transferred later (registry uses
  two-step transfer), but start clean.
- **Treasury address** receives every platform fee cent. It can be changed
  later by the owner (`setTreasury`), so this one is not irreversible —
  but set it right the first time.
  Current intended treasury (pay wallet):
  `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`
- **POL for gas:** measured deploy gas — registry ≈ 5,528,755 gas,
  campaigns ≈ 2,283,576 gas, router wiring ≈ 47,144 gas. Total ≈ 7.86M gas.
  At typical Polygon gas prices that is well under 1 POL; keep at least
  2 POL in the deployer wallet to be safe. MetaMask shows the exact POL
  cost before you confirm each transaction.
- USDC is hardcoded in the registry to native Polygon USDC
  `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`. Nothing to configure.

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

- Compiler version: **0.8.24** (exact, not a nightly)
- Advanced configuration:
  - EVM version: **cancun**
  - Enable optimization: **ON**, runs: **200**
  - viaIR: **ON** ("Enable viaIR" checkbox)

If any of these differ, the deployed bytecode will not match the tested
build and PolygonScan verification will fail. Compile each file and
confirm no red errors (warnings about contract size are expected for
the registry).

## Step 2 — Connect MetaMask to Polygon

Deploy & Run tab → Environment: **Injected Provider — MetaMask**.
Confirm MetaMask is on **Polygon mainnet (chain 137)** and the account
shown is the intended owner wallet with POL in it.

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

## Step 5 — Wire the router (set-once, irreversible)

1. In Remix "Deployed Contracts", expand the **registry** instance.
2. Find `setCommissionRouter`, paste the **campaigns address**.
3. **Stop and verify the pasted address against Step 4, character by
   character.** This can never be changed or undone. A wrong address
   permanently disables campaign checkout on this registry.
4. Click it, confirm in MetaMask (small gas, ≈47k).

## Step 6 — Read-back checks (do all of these)

In Remix, on the deployed **registry** instance, click each and confirm:

| Call | Expected value |
|---|---|
| `owner` | your deployer wallet address |
| `treasury` | `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27` |
| `USDC` | `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` |
| `name` | `Bolted Audio Value` |
| `symbol` | `BAV` |
| `paused` | `false` |
| `totalSupply` | `0` |
| `profileCount` | `0` |

On the deployed **campaigns** instance:

| Call | Expected value |
|---|---|
| `owner` | your deployer wallet address |
| `registry` | the registry address from Step 3 |
| `paused` | `false` |

If any value is wrong, stop and report it before doing anything else.
Do not deploy a second copy to "fix" it without deciding first —
token IDs, track IDs, and the router wiring are permanent per deployment.

## Step 7 — Point the app at the contracts

In `app/index.html`, near the top, set the two constants:

```js
const CONTRACT_ADDRESS  = "<registry address from Step 3>";
const CAMPAIGNS_ADDRESS = "<campaigns address from Step 4>";
```

Until both are set, the app shows its "test beta — not yet deployed"
banner and keeps transactions disabled. That is by design.

## Step 8 — PolygonScan verification (each contract)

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
- **`setCommissionRouter`: set-once, irreversible.** Verify the address.
- Owner wallet controls pause/freeze/treasury. Guard that wallet.
- Fee constants, the golden rule, and WOTS pattern rules are baked into
  the bytecode. They cannot be edited after deployment — only a new
  deployment changes them, and a new deployment starts token/track IDs
  from zero.
- Test beta, unaudited. First real-money actions should be small
  (your own track, your own wallet) until the full loop is proven live:
  create track → mint → pin → buy → play.
