# BAV Clean Restart — start here (2026-12-30; source split 2027-01-01)

**STATUS 2027-01-01: steps 1-6 DEPLOYED + verified PASS on Polygon
mainnet. Do not redeploy them. Next: step 7 Registry, step 8 Identity.**
Ledger: `0xb92323564cCE18D0A80f075284514Ad8978d77eA`. Source split
2027-01-01 for Remix (page froze): one library per file + `BavTypes.sol`
+ registry base `BavRegistryBase.sol`; logic/ABI/runtime unchanged
except metadata hash. Remix step-7 open order (all `contracts/v2/`):
BavTypes, QuoteLib, ValidationLib, BavMoveLib, BavCoreLib, BavTradeLib,
BavRegistryBase, then BoltedAudioValueRegistryV2 last; select contract
BoltedAudioValueRegistryV2.

## What was wrong, plainly
- **Nothing is deployed.** The five library addresses reported
  2026-12-29 were checked on Polygon mainnet 2026-12-30 and are NOT
  BAV libraries: BavCoreLib / QuoteLib / ValidationLib addresses are
  wallets with no code; BavMoveLib / BavTradeLib addresses hold an
  identical unrelated token contract. Later attempts
  (0xcD6a…, 0xaE03…, 0x9d83…) also failed verification.
- **The naming mixup (fixed by the 2027-01-01 split):** the old
  `BavRestLibs.sol` file held five libraries; now each library has its
  own file named after it, shared types live in `BavTypes.sol`. Remix also lost compiled state across browsers, so it
  said "not compiled" / showed wallet addresses as if they were
  deployments. The chain is the truth, not Remix's screen.
- **The order error:** BavCoreLib was attempted first. Core links to
  Move + Quote + Validation, so it can only deploy *after* those
  three exist at verified addresses. Same for Trade and Registry.
- The old `linked-bytecode-pack` is superseded: its Registry was
  linked to the proven-wrong addresses. Do not deploy from it.

## The clean order — 8 steps, nothing else
| Step | Exact name to record | File it lives in | Links to (must be verified first) | Runtime |
|---|---|---|---|---|
| 1 | QuoteLib | contracts/v2/QuoteLib.sol | nothing | 1,151 B |
| 2 | ValidationLib | contracts/v2/ValidationLib.sol | nothing | 2,726 B |
| 3 | BavMoveLib | contracts/v2/BavMoveLib.sol | nothing | 5,273 B |
| 4 | BavCoreLib | contracts/v2/BavCoreLib.sol | BavMoveLib, QuoteLib, ValidationLib | 23,131 B |
| 5 | BavTradeLib | contracts/v2/BavTradeLib.sol | BavCoreLib, BavMoveLib, ValidationLib | 20,870 B |
| 6 | BavStorageLedger | contracts/v2/BavStorageLedger.sol | nothing | 10,940 B |
| 7 | BoltedAudioValueRegistryV2 | contracts/v2/BoltedAudioValueRegistryV2.sol | BavCoreLib, BavMoveLib, BavTradeLib; ctor binds step-6 ledger | 23,271 B |
| 8 | BavProfileIdentity | contracts/v2/BavProfileIdentity.sol | nothing | 2,394 B |

Six audit fixes + residuals 1-4 applied 2026-12-30 before deploy
(Mr. Redd ruled fix-first): takeover credits unearned storage prepay
pull-pattern to prior payer (blacklisted prior payer cannot block);
instant first-set wiring only inside 7 days of deploy (wire ledger
registry/attestor/earnedPayee + registry attestor within that window,
after it even a first set is a public 2-day timelocked proposal);
explicit label + sample hash bound at creation; storage price pinned
at $0.45/GB-year MB-ceil/$0.01-minimum, quote parity registry==ledger,
genesis/cover/add/replace/sample/tracklist storage ESCROWS committed
in BavStorageLedger (paidUntil + 90-day grace + never-delete, vests
to treasury; app approves the ledger; creator==treasury pays);
vesting origin-fixed floor-linear; owner proposals expire/cancellable;
freeze capped 30 days. Local-chain simulation: 8/8 byte-identical
runtime, ledger/registry wiring + Safe proposeOwner read-backs pass,
20,226,755 gas.

Never deploy BoltedCommissionCampaignsV2. Never call
setCommissionRouter. Compiler (already baked into the bytecode):
Solidity 0.8.24, optimizer ON 200 runs, viaIR ON, EVM cancun.
Constructor args are baked in: Ledger step 6 (USDC, 450, 7776000);
Registry step 7 (USDC 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
treasury 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27, storageLedger =
verified step-6 address filled by the page, fees 10000x5,
minPinPrice 450000).

## How to run it (one browser)
1. Open `deploy.html` in the browser that has MetaMask. One browser
   only — that was part of the original failure.
2. Connect MetaMask. It must say Polygon mainnet, chain 137. If it
   shows Amoy/testnet, STOP and switch network.
3. Click **Deploy QuoteLib**, confirm in MetaMask. Wait for PASS.
   PASS means the code on-chain is byte-for-byte the exact BAV
   bytecode (size + full byte comparison, including link addresses,
   library self-address, and Registry/Ledger immutables).
4. Repeat steps 2–8 in order. A step only unlocks after the
   previous PASS. The page relinks steps 4/5/7 and fills the registry
   storageLedger constructor word from verified step 6 automatically — no Remix, no compiling, no copying
   addresses by hand.
5. Any FAIL: STOP. Do not redeploy blind, do not skip ahead.
   Download/copy the log and send it back.
6. If a step was already deployed elsewhere, paste its address in
   that step's box and click Verify instead of redeploying.
7. After step 8 PASS: copy the log, send all 8 addresses labeled
   1–8. Then wiring (separate, within 7 days): verify Safe
   owners/threshold, ledger setRegistry/setAttestor/setEarnedPayee,
   registry setBindingAttestor, workpiece (approve ledger for storage
   escrow) + setEntryGate, read-backs,
   proposeOwner(Safe) ×3, Safe accept 2-of-3, verify owner()==Safe,
   one-commit flip, PolygonScan verify, smoke test. App/Worker
   variables are set AFTER deployment, from verified addresses.

Simulated end-to-end on a local chain (2026-12-30): all 8 deployed
in this order, every runtime byte-identical to expected, wiring
read-backs correct (ledger registry/attestor/earnedPayee, registry
storageLedger/bindingAttestor, commissionRouter zero), proposeOwner
(Safe) on all three contracts succeeded. Simulated total gas
20,226,755 units; MetaMask shows the real POL cost before each
confirmation.

## Files in this pack
- `deploy.html` — the only file you open. No external requests.
- `manifest.json` — order, sizes, link graph, proven-wrong list.
- `01-…` to `08-…` `.creation-template.hex` + `.abi.json` — numbered
  by deploy step, named by exact contract/library name.
- This README.

Source note: built from local contracts/v2 with six audit fixes +
residuals 1-4 + redundant-code skim (uncommitted, not pushed, not
deployed). Regenerate with deploy/build-clean-restart-pack.py after
any contract change; never deploy a stale pack against new source.
