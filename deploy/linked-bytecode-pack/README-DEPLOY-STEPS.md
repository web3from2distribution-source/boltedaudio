> **SUPERSEDED 2026-12-30 — DO NOT DEPLOY FROM THIS PACK.** Its Registry/Core/Trade bytecode is linked to library addresses proven wrong on Polygon mainnet. Use the clean-restart pack (steps 1-8) instead. Kept for history only.

# BAV deploy — crystal-clear steps (no Remix compiling)

## What happened / headache resolved
`BavRestLibs.sol` is ONE file holding FIVE libraries. Remix has to compile
the whole heavy file (viaIR) every time, which is why pages timed out and
tons of `.json` metadata appeared (normal Remix artifacts, ignore them).
This pack removes Remix from deployment completely: the contracts were
compiled once, here, with the exact settings (Solidity 0.8.24, optimizer
ON 200 runs, viaIR ON, EVM cancun), and the resulting **binary bytecode**
is in this pack, already linked to the library addresses below.
`deploy.html` just hands that binary to MetaMask. Nothing compiles in
your browser. Nothing in this pack deploys by itself.

## Already deployed (your reported addresses, Polygon)
| # | Contract | Address |
|---|----------|---------|
| 1 | BavCoreLib | `0xD7ACd2a9FD159E69Bb102A1ca21C9a3e3A5F771B` |
| 2 | QuoteLib | `0x7EF2e0048f5bAeDe046f6BF797943daF4ED8CB47` |
| 3 | ValidationLib | `0xDA0bab807633f07f013f94DD0E6A4F96F8742B53` |
| 4 | BavMoveLib | `0x358AA13c52544ECCEF6B0ADD0f801012ADAD5eE3` |
| 5 | BavTradeLib | `0xd2a5bC10698FD955D1Fe6cb468a17809A08fd005` |
| — | Safe (2-of-3 owner) | `0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13` |
| — | Attestor wallet | `0x1215E8828EDFAcd908e862Ca15965C6966EB836E` (secret already entered in Cloudflare by you) |

Link facts from the compiled code (verified in `manifest.json`):
- BavMoveLib links to nothing. QuoteLib, ValidationLib link to nothing.
- BavCoreLib links to BavMoveLib + QuoteLib + ValidationLib.
- BavTradeLib links to BavCoreLib + BavMoveLib + ValidationLib.
- RegistryV2 links to BavCoreLib + BavMoveLib + BavTradeLib.
- Because BavCoreLib went first, Remix may have auto-deployed its own
  copies of its libraries and embedded THOSE addresses. That is fine —
  Step 0 below checks the actual on-chain code, whichever addresses are
  embedded, and confirms each embedded library is the right size.

## Sizes (runtime, EIP-170 limit 24,576 — all fit)
QuoteLib 1,151 · ValidationLib 2,762 · BavMoveLib 4,590 ·
BavCoreLib 23,741 (margin 835) · BavTradeLib 19,546 (margin 5,030) ·
RegistryV2 24,023 (margin 553) · BavStorageLedger 8,113 ·
BavProfileIdentity 2,140.

## Steps — do exactly this, in order
1. Unzip the pack. Open `deploy.html` in the browser that has MetaMask.
2. MetaMask: Polygon mainnet, deployer account (the one that deployed
   the libraries), enough POL for gas.
3. Click **“0. Check library links on-chain”**. This is read-only, no gas.
   - PASS: every embedded library shows `codeBytes` equal to
     `expectedRuntime`. Continue.
   - FAIL: any `codeBytes=0` or wrong size → STOP. Copy the whole log
     and send it back. Do not deploy the Registry. (Fix is a relinked
     Core/Trade from this pack; one step, no Remix.)
4. Click **“1. Deploy BoltedAudioValueRegistryV2”**, confirm in MetaMask.
   Constructor is already baked into the binary: USDC
   `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`, treasury
   `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`, fees
   (10000,10000,10000,10000,10000), minPinPrice 450000.
   Wait for the page to print `contractAddress`. **Copy it, label it
   “RegistryV2”, send it back.**
5. Click **“2. Deploy BavStorageLedger”** (constructor baked in: USDC,
   450, 7776000 = $0.45/GB-year, 90-day grace). Copy address, label
   “StorageLedger”, send it back.
6. Click **“3. Deploy BavProfileIdentity”** (no constructor args).
   Copy address, label “ProfileIdentity”, send it back.
7. STOP there. Do NOT deploy campaigns (ruled out). Next phase after
   addresses return: setBindingAttestor(attestor), register workpiece,
   setEntryGate, read-backs, proposeOwner(Safe) on Registry + Ledger +
   Identity, Safe acceptOwnership 2-of-3 on all three, verify
   owner()==Safe, then the one-commit app/Worker flip. Variables are
   set AFTER deployment, from the returned addresses.

## Files
- `deploy.html` — the only file you open.
- `manifest.json` — compiler settings, sizes, every link offset,
  constructor args, SHA-256 of each deploy payload.
- `*.deploy-data.hex` — exact binary sent per contract (creation code +
  constructor args). `*.creation-linked.hex` — same without args.
  Library files are included for a relink/redeploy if Step 0 fails.
- `*.abi.json` — ABIs for PolygonScan verification / app wiring.

## Safety
- The page makes no network requests of its own; it only talks to
  MetaMask. It refuses any chain except Polygon (137) and asks for
  confirmation before each deploy.
- No keys/seeds anywhere in this pack. Attestor secret stays only in
  Cloudflare.
- Source: local commit `41d1f30` (signers/attestor recorded; same tree
  landed on main as `eebb1fa`). No contract was deployed by making
  this pack.
