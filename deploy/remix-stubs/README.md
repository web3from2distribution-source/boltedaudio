# Remix stub compile for step 7 Registry (freeze fix)

Problem: Registry compile set included deployed BavCoreLib (553 lines) +
BavTradeLib (570) + BavMoveLib (209) + QuoteLib (40) + ValidationLib (111).
Remix froze compiling ~2,453 lines with viaIR.

Fix: compile Registry against these signature-identical stubs instead.
Stub bodies revert; stubs are NEVER deployed. Registry bytecode links to the
already-deployed libraries. Verified: Registry ABI (202 entries), creation
and runtime bytecode (23,271 B) identical to full-source compile after
zeroing link slots / stripping CBOR metadata. All 88 library selectors
present in deployed Polygon bytecode. Compile set drops to 1,293 lines.

## Files to put in ONE Remix folder (15)
From contracts/v2: BavTypes.sol, BavRegistryStatePart1.sol,
BavRegistryStatePart2.sol, BavRegistryBasePart1.sol,
BavRegistryBasePart2.sol, BavRegistryBasePart3.sol,
BavRegistryOpsPart1.sol, BavRegistryOpsPart2.sol,
BavRegistryFinalPart1.sol, BoltedAudioValueRegistryV2.sol
From deploy/remix-stubs (REPLACE the big library files, same names):
BavCoreLib.sol, BavTradeLib.sol, BavMoveLib.sol, QuoteLib.sol,
ValidationLib.sol
Do NOT put the real BavCoreLib/BavTradeLib/BavMoveLib files in the folder.

## Compile
Open BoltedAudioValueRegistryV2.sol. Solidity 0.8.24, optimizer ON runs 200,
viaIR ON, EVM cancun. Compile. Select contract BoltedAudioValueRegistryV2.

## Link deployed libraries (CRITICAL - before Deploy)
Registry links only BavCoreLib, BavTradeLib, BavMoveLib.
After compiling, open artifacts/BoltedAudioValueRegistryV2.json.
In its "deploy" section add/replace the Polygon entry:

    "137": {
      "linkReferences": {
        "./BavCoreLib.sol":  { "BavCoreLib":  "0x9049C60179E1a64046ec8a1B54D0Abb340bcDdAC" },
        "./BavTradeLib.sol": { "BavTradeLib": "0x98AD8EdF125861F2655F14DeeE0b6321bf16aE78" },
        "./BavMoveLib.sol":  { "BavMoveLib":  "0x57E9AEE6e525D42e940490EF6d654104E0E47AAb" }
      },
      "autoDeployLib": false
    }

If the generated file already has a Polygon entry with different file-path
keys (e.g. "contracts/BavCoreLib.sol"), keep those exact keys and only set
the addresses + "autoDeployLib": false. Save the file. Do not recompile
after editing (recompiling regenerates the artifact and wipes the edit).

## Deploy
Deploy & Run: Injected Provider / MetaMask, Polygon mainnet 137, treasury.
Constructor: USDC 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
treasury 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27,
Ledger 0xb92323564cCE18D0A80f075284514Ad8978d77eA,
fee schedule (10000,10000,10000,10000,10000), 450000.

SAFETY CHECK: exactly ONE MetaMask signature must appear.
If Remix asks for more signatures, it is auto-deploying stub libraries -
REJECT in MetaMask, do not sign, recheck the artifact edit above.
A Registry linked to stubs would deploy but every library call would revert.
