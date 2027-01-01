#!/usr/bin/env python3
"""Rebuild deploy/clean-restart-2026-12-30 from fresh forge artifacts.

Run `forge build` first. Writes manifest.json, per-step ABI + creation
template hex, and refreshes the STEPS array inside deploy.html (the
page logic is unchanged). Templates have library link placeholders
zeroed; deploy.html relinks in-page to the fresh verified addresses
and byte-compares on-chain runtime code after each deploy.
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "out-foundry"
PACK = ROOT / "deploy" / "clean-restart-2026-12-30"

USDC = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359"
TREASURY = "0x118Fc9f45223FF1D2a0D4631E141938b2160BB27"

STEPS = [
    ("QuoteLib", "QuoteLib.sol", "library", "QuoteLib (library 1 of 5 — links nothing)"),
    ("ValidationLib", "ValidationLib.sol", "library", "ValidationLib (library 2 of 5 — links nothing)"),
    ("BavMoveLib", "BavMoveLib.sol", "library", "BavMoveLib (library 3 of 5 — links nothing)"),
    ("BavCoreLib", "BavCoreLib.sol", "library", "BavCoreLib (library 4 of 5 — links BavMoveLib + QuoteLib + ValidationLib)"),
    ("BavTradeLib", "BavTradeLib.sol", "library", "BavTradeLib (library 5 of 5 — links BavCoreLib + BavMoveLib + ValidationLib)"),
    ("BavStorageLedger", "BavStorageLedger.sol", "contract",
     "BavStorageLedger (residual 4 escrow; price pinned 450 = $0.45/GB-year, grace 90 days)"),
    ("BoltedAudioValueRegistryV2", "BoltedAudioValueRegistryV2.sol", "contract",
     "BoltedAudioValueRegistryV2 (links BavCoreLib + BavMoveLib + BavTradeLib; ctor binds step-6 ledger)"),
    ("BavProfileIdentity", "BavProfileIdentity.sol", "contract", "BavProfileIdentity"),
]

def word_addr(a): return "000000000000000000000000" + a[2:].lower()
def word_uint(n): return "%064x" % n

ZERO_WORD = "00" * 32
CTOR = {
    # storageLedger word (index 2) is dynamic: filled in deploy.html /
    # simulation from the verified step-6 BavStorageLedger address.
    "BoltedAudioValueRegistryV2": (
        word_addr(USDC) + word_addr(TREASURY) + ZERO_WORD
        + word_uint(10000) * 5 + word_uint(450000),
        f"usdc={USDC}, treasury={TREASURY}, storageLedger=<step 6 BavStorageLedger, filled by page>, FeeSchedule=(10000,10000,10000,10000,10000), minPinPrice=450000"),
    "BavStorageLedger": (
        word_addr(USDC) + word_uint(450) + word_uint(7776000),
        f"usdc={USDC}, pricePerMbYearMicroUsdc=450, graceSeconds=7776000"),
}
# Immutable labels in declaration order per contract (values baked at deploy).
IMMUTABLES = {
    "BoltedAudioValueRegistryV2": [("usdc", word_addr(USDC)), ("treasury", word_addr(TREASURY)),
                                   ("storageLedger", None)],  # None = dynamic step-6 address
    "BavStorageLedger": [("usdc", word_addr(USDC))],
}
CTOR_DYNAMIC = {
    "BoltedAudioValueRegistryV2": [
        {"label": "storageLedger", "word_index": 2, "from_step": "BavStorageLedger"}],
}

def template(obj_hex, link_refs):
    """Zero link placeholders; return (hex_without_0x, offsets list)."""
    h = obj_hex[2:] if obj_hex.startswith("0x") else obj_hex
    offsets = []
    for _file, libs in (link_refs or {}).items():
        for lib, refs in libs.items():
            for r in refs:
                offsets.append({"library": lib, "start": r["start"], "length": r["length"]})
    b = bytearray(bytes.fromhex(re.sub(r"__\$[0-9a-fA-F]+\$__", "00" * 20, h)))
    for o in offsets:
        b[o["start"]:o["start"] + o["length"]] = b"\x00" * o["length"]
    offsets.sort(key=lambda o: o["start"])
    return b.hex(), offsets

def main():
    for stale in list(PACK.glob("[0-9][0-9]-*.abi.json")) + \
            list(PACK.glob("[0-9][0-9]-*.creation-template.hex")):
        stale.unlink()
    steps = []
    for i, (name, src, kind, label) in enumerate(STEPS, 1):
        art = json.loads((OUT / src / f"{name}.json").read_text())
        creation_hex, clinks = template(art["bytecode"]["object"], art["bytecode"].get("linkReferences"))
        runtime_hex, rlinks = template(art["deployedBytecode"]["object"],
                                       art["deployedBytecode"].get("linkReferences"))
        runtime_bytes = len(runtime_hex) // 2
        margin = 24576 - runtime_bytes
        if margin <= 500:
            sys.exit(f"SIZE GATE FAIL: {name} runtime {runtime_bytes} margin {margin} (need >500)")
        imm_refs = art["deployedBytecode"].get("immutableReferences") or {}
        self_slot = None
        imm_slots = []
        labels = IMMUTABLES.get(name, [])
        # solc keys immutables by AST id; declaration order = ascending id.
        ids = sorted(imm_refs.keys(), key=lambda k: int(k) if k.isdigit() else 0)
        label_i = 0
        for k in ids:
            refs = imm_refs[k]
            if k == "library_deploy_address":
                self_slot = refs[0]["start"]
                continue
            if label_i >= len(labels):
                sys.exit(f"{name}: unexpected immutable id {k}")
            lab, val = labels[label_i]; label_i += 1
            slot = {"label": lab,
                    "value_word_hex": val if val is not None else ZERO_WORD,
                    "offsets": sorted(r["start"] for r in refs)}
            if val is None:
                slot["dynamic_from_step"] = "BavStorageLedger"
            imm_slots.append(slot)
        if label_i != len(labels):
            sys.exit(f"{name}: expected immutables {labels}, got {label_i}")
        ctor_hex, ctor_plain = CTOR.get(name, ("", "(none)"))
        steps.append({
            "step": i, "name": name, "label": label, "kind": kind,
            "source": f"contracts/v2/{src}",
            "creation_hex_template": creation_hex,
            "runtime_hex_template": runtime_hex,
            "creation_link_offsets": clinks,
            "runtime_link_offsets": rlinks,
            "runtime_self_address_slot": self_slot,
            "constructor_args_hex": ctor_hex,
            "constructor_dynamic": CTOR_DYNAMIC.get(name, []),
            "constructor_args_plain": ctor_plain,
            "runtime_bytes": runtime_bytes,
            "creation_bytes": len(creation_hex) // 2,
            "eip170_margin": margin,
            "links_to": sorted({o["library"] for o in clinks},
                               key=lambda n: [s[0] for s in STEPS].index(n)),
            "runtime_immutable_slots": imm_slots,
        })
        (PACK / f"{i:02d}-{name}.abi.json").write_text(json.dumps(art["abi"], indent=2) + "\n")
        (PACK / f"{i:02d}-{name}.creation-template.hex").write_text(creation_hex + "\n")
        print(i, name, "runtime", runtime_bytes, "margin", margin, "links", steps[-1]["links_to"])

    manifest = {
        "status": "Steps 1-6 DEPLOYED + verified PASS on Polygon mainnet 2026-12-30/31 (libraries + BavStorageLedger 0xb92323564cCE18D0A80f075284514Ad8978d77eA); do not redeploy. Next: step 7 Registry, step 8 Identity. Source split 2027-01-01 for Remix (one library per file + BavTypes.sol + BavRegistryState/Base/Ops.sol; deployed library files untouched); logic/ABI/runtime bytecode unchanged except metadata hash.",
        "chain": "Polygon mainnet (137) ONLY — stop if wallet shows Amoy/testnet",
        "compiler": {"solc": "0.8.24", "optimizer": True, "optimizer_runs": 200,
                     "via_ir": True, "evm_version": "cancun"},
        "source": "contracts/v2 split files 2027-01-01; regenerated by deploy/build-clean-restart-pack.py from fresh forge build",
        "audit_fixes_2026_12_30": [
            "1 storage claim takeover refunds unearned to prior payer",
            "2 instant first-set wiring only inside 7-day window, then timelocked proposal",
            "3 explicit label at create/add/replace birth, attestation-bound, on-only",
            "4 genesis sampleHash required nonzero, attestation-bound",
            "5 storage price pinned 450; genesis + cover storage charged at $0.45/GB-year",
            "6 owner proposals expire 7d + cancellable; freeze capped 30d auto-expire",
        ],
        "residuals_2026_12_30": [
            "1 vesting origin-fixed floor-linear (released field); repeated settles never accelerate",
            "2 takeover unearned credited pull-pattern (pendingUnearnedRefund/withdrawUnearnedRefund); blacklisted prior payer cannot block",
            "3 quote parity: registry quoteStorage == ledger quotePrepay(bytes,1), MB-ceil x450, $0.01 min",
            "4 registry storage charges escrow committed in BavStorageLedger (paidUntil+90d grace+never-delete, vests to earnedPayee; creator==treasury pays; app approves ledger); ledger deploys step 6 BEFORE registry step 7, registry ctor binds it",
        ],
        "proven_wrong_do_not_use": {
            "BavCoreLib": "0xD7ACd2a9FD159E69Bb102A1ca21C9a3e3A5F771B",
            "QuoteLib": "0x7EF2e0048f5bAeDe046f6BF797943daF4ED8CB47",
            "ValidationLib": "0xDA0bab807633f07f013f94DD0E6A4F96F8742B53",
            "BavMoveLib": "0x358AA13c52544ECCEF6B0ADD0f801012ADAD5eE3",
            "BavTradeLib": "0xd2a5bC10698FD955D1Fe6cb468a17809A08fd005",
            "later_attempts": ["0xcD6a42782d230D7c13A74ddec5dD140e55499Df9",
                               "0xaE036c65C649172b43ef7156b009c6221B596B8b",
                               "0x9d83e140330758a8fFD07F8Bd73e86ebcA8a5692"],
        },
        "safe_unverified": "0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13",
        "attestor": "0x1215E8828EDFAcd908e862Ca15965C6966EB836E",
        "deploy_order": [s[0] for s in STEPS],
        "never_deploy": ["BoltedCommissionCampaignsV2 (ruling: no campaigns; never call setCommissionRouter at launch)"],
        "steps": [{k: v for k, v in s.items()
                   if k not in ("creation_hex_template", "runtime_hex_template")} for s in steps],
    }
    (PACK / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

    html = (PACK / "deploy.html").read_text()
    start = html.index("const STEPS = ")
    end = html.index(";\n", start)
    html = html[:start] + "const STEPS = " + json.dumps(steps) + html[end:]
    (PACK / "deploy.html").write_text(html)
    print("manifest + deploy.html refreshed")

if __name__ == "__main__":
    main()
