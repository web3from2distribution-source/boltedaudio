#!/usr/bin/env python3
"""Local-chain simulation of the clean-restart pack: deploy all 8 in
order on anvil (chain 31337), byte-compare runtime code against the
pack templates exactly as deploy.html does, then wire attestor +
propose Safe ownership and read back. No mainnet, no gas."""
import json, pathlib, re, subprocess, time, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
PACK = ROOT / "deploy" / "clean-restart-2026-12-30"
RPC = "http://127.0.0.1:18545"
ATTESTOR = "0x1215E8828EDFAcd908e862Ca15965C6966EB836E"
SAFE = "0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13"

def rpc(method, params):
    req = urllib.request.Request(RPC, data=json.dumps(
        {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
        headers={"content-type": "application/json"})
    r = json.loads(urllib.request.urlopen(req).read())
    if "error" in r: raise RuntimeError(f"{method}: {r['error']}")
    return r["result"]

def fill(template_hex, offsets, state, self_addr=None, self_slot=None, immutables=None):
    b = bytearray(bytes.fromhex(template_hex))
    for o in offsets:
        a = bytes.fromhex(state[o["library"]][2:])
        b[o["start"]:o["start"] + 20] = a
    if self_slot is not None and self_addr:
        b[self_slot:self_slot + 32] = b"\x00" * 32
        b[self_slot + 12:self_slot + 32] = bytes.fromhex(self_addr[2:])
    for s in immutables or []:
        word = s["value_word_hex"]
        if s.get("dynamic_from_step"):
            word = "000000000000000000000000" + state[s["dynamic_from_step"]][2:].lower()
        v = bytes.fromhex(word)
        for off in s["offsets"]: b[off:off + 32] = v
    return bytes(b)

def send(frm, data, to=None):
    tx = {"from": frm, "data": data, "gas": hex(30_000_000)}
    if to: tx["to"] = to
    h = rpc("eth_sendTransaction", [tx])
    for _ in range(50):
        rc = rpc("eth_getTransactionReceipt", [h])
        if rc: break
        time.sleep(0.2)
    assert rc and rc["status"] == "0x1", f"tx failed {h} {rc}"
    return rc

def call(to, data):
    return rpc("eth_call", [{"to": to, "data": data}, "latest"])

def sel(sig):
    # use cast for keccak selector
    out = subprocess.check_output(
        [str(pathlib.Path.home() / ".foundry/bin/cast"), "sig", sig]).decode().strip()
    return out

def main():
    html = (PACK / "deploy.html").read_text()
    steps = json.loads(html[html.index("const STEPS = ") + 14:html.index(";\n", html.index("const STEPS = "))])
    acct = rpc("eth_accounts", [])[0]
    state, total_gas = {}, 0
    for s in steps:
        data = fill(s["creation_hex_template"], s["creation_link_offsets"], state)
        ctor = s["constructor_args_hex"]
        for d in s.get("constructor_dynamic", []):
            word = "000000000000000000000000" + state[d["from_step"]][2:].lower()
            i = d["word_index"] * 64
            ctor = ctor[:i] + word + ctor[i + 64:]
            print("  ctor", d["label"], "=", state[d["from_step"]])
        rc = send(acct, "0x" + data.hex() + ctor)
        addr = rc["contractAddress"]; state[s["name"]] = addr
        total_gas += int(rc["gasUsed"], 16)
        code = bytes.fromhex(rpc("eth_getCode", [addr, "latest"])[2:])
        expected = fill(s["runtime_hex_template"], s["runtime_link_offsets"], state,
                        addr, s["runtime_self_address_slot"], s["runtime_immutable_slots"])
        ok = code == expected
        print(s["step"], s["name"], addr, "runtime", len(code), "byte-identical" if ok else "MISMATCH")
        assert ok, s["name"]
    reg, led, ident = state["BoltedAudioValueRegistryV2"], state["BavStorageLedger"], state["BavProfileIdentity"]
    # residual 4 wiring inside 7-day window: ledger registry/attestor/
    # earnedPayee (treasury), registry attestor; read backs.
    TREASURY = "0x118Fc9f45223FF1D2a0D4631E141938b2160BB27"
    def addr_word(a): return "000000000000000000000000" + a[2:].lower()
    send(acct, sel("setRegistry(address)") + addr_word(reg), led)
    send(acct, sel("setAttestor(address)") + addr_word(ATTESTOR), led)
    send(acct, sel("setEarnedPayee(address)") + addr_word(TREASURY), led)
    for sig, want, to in [("registry()", reg, led), ("attestor()", ATTESTOR, led),
                          ("earnedPayee()", TREASURY, led),
                          ("storageLedger()", led, reg)]:
        got = call(to, sel(sig))
        assert got.lower().endswith(want[2:].lower()), (sig, got)
        print(sig, "read-back ok:", want)
    send(acct, sel("setBindingAttestor(address)") + addr_word(ATTESTOR), reg)
    got = call(reg, sel("bindingAttestor()"))
    assert got.lower().endswith(ATTESTOR[2:].lower()), got
    print("bindingAttestor wired:", ATTESTOR)
    router = call(reg, sel("commissionRouter()"))
    assert int(router, 16) == 0, router
    print("commissionRouter zero (never wired at launch)")
    for name, addr in [("registry", reg), ("ledger", led), ("identity", ident)]:
        send(acct, sel("proposeOwner(address)") + "000000000000000000000000" + SAFE[2:].lower(), addr)
        print(name, "proposeOwner(Safe) ok")
    print("total deploy gas (sim):", total_gas)
    print("SIMULATION PASS: 8/8 byte-identical, wiring read-backs ok")

if __name__ == "__main__":
    main()
