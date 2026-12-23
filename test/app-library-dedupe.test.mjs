// Library duplicate / send-preflight simulation:
//   node test/app-library-dedupe.test.mjs
// Reproduces the 2026-12-22 report: token #3 shown twice in the operator
// wallet library after a send-back that only approved the $0.02 fee
// (sender held $0 USDC, so transferFile could never collect the fee).
// Extracts the pure guards from app/index.html; no chain, no gas.
import assert from "node:assert";
import fs from "node:fs";

const html = fs.readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
let passed = 0;
const ok = (name, cond) => { assert(cond, name); passed++; console.log("ok -", name); };

const start = html.indexOf("const sameAddress =");
const end = html.indexOf("const usdcFmt =", start);
assert(start > 0 && end > start, "helpers extractable");
const { dedupeTokenIds, sendPreflight } = new Function(
  "ethers",
  html.slice(start, end) + "\nreturn { dedupeTokenIds, sendPreflight };"
)({ getAddress: (a) => a });

const pay = "0x118Fc9f45223FF1D2a0D4631E141938b2160BB27"; // artist / treasury
const op = "0x12c1cb2e979DDcE21330B48bB11db8e62F417150"; // holds token #3

// Dedupe: enumeration or overlapping loads can never render a copy twice.
ok("duplicate token 3 collapses to one card",
  dedupeTokenIds([3n, 3n]).join() === "3");
ok("mixed duplicates keep first-seen order",
  dedupeTokenIds([1n, 2n, 2n, 3n, 1n]).join() === "1,2,3");
ok("string/bigint ids dedupe together",
  dedupeTokenIds(["3", 3n, 4]).join() === "3,4");
ok("empty library stays empty", dedupeTokenIds([]).length === 0);
ok("null-safe", dedupeTokenIds(null).length === 0);

// Tonight's exact send-back: owner=op, sender=op, recipient=pay,
// fee $0.02 (20000), sender USDC balance $0 -> blocked before approval.
const tonight = sendPreflight({ owner: op, account: op, to: pay, usdcBalance: 0n, usdcTotal: 20000n });
ok("send-back with $0 sender USDC blocked pre-approval",
  !tonight.ok && tonight.code === "insufficient-usdc" &&
  tonight.have === 0n && tonight.need === 20000n);
ok("funded sender passes preflight",
  sendPreflight({ owner: op, account: op, to: pay, usdcBalance: 20000n, usdcTotal: 20000n }).ok);
ok("self-send blocked (does not move the copy)",
  sendPreflight({ owner: op, account: op, to: op.toLowerCase(), usdcBalance: 999999n, usdcTotal: 20000n }).code === "self-send");
ok("non-owner connected wallet blocked",
  sendPreflight({ owner: op, account: pay, to: pay, usdcBalance: 999999n, usdcTotal: 10000n }).code === "not-owner");
ok("artist sender $0.01 fee exact balance passes",
  sendPreflight({ owner: pay, account: pay, to: op, usdcBalance: 10000n, usdcTotal: 10000n }).ok);

// Concurrent-load model: newest generation renders atomically, stale
// loads discard — the interleaved-append duplicate cannot recur.
{
  let seq = 0; const grid = [];
  const load = async (ids, delay) => {
    const my = ++seq; const cards = [];
    for (const id of dedupeTokenIds(ids)) {
      await new Promise((r) => setTimeout(r, delay));
      cards.push(id);
      if (my !== seq) return; // stale load discards, never appends
    }
    grid.length = 0; grid.push(...cards);
  };
  await Promise.all([load([3n], 5), load([3n], 1), load([3n, 3n], 0)]);
  ok("overlapping library loads render token 3 exactly once",
    grid.join() === "3");
}

// Static wiring: guards actually used by the live paths.
for (const needle of [
  "let libraryLoadSeq = 0",
  "dedupeTokenIds(ids)",
  "grid.replaceChildren(...cards)",
  "const sendInFlight = new Set()",
  "sendPreflight({ owner, account, to, usdcBalance: bal, usdcTotal: q.total })",
  "const nowOwner = await registry.ownerOf(tokenId)",
  "an approval \" +\n      \"alone does not move anything",
  "Recipient is the connected wallet itself",
])
  ok("app contains: " + needle.slice(0, 48), html.includes(needle));

// Regressions that caused the report must stay gone.
ok("no incremental append into shared library grid",
  !html.includes("grid.appendChild(await libraryCard(tokenId))"));
ok("unlock line removed only after ownerOf verify",
  html.indexOf("const nowOwner = await registry.ownerOf(tokenId)") <
  html.indexOf("removeUnlockLine(tokenId);", html.indexOf("async function sendFile")));

console.log(passed + " passed");
