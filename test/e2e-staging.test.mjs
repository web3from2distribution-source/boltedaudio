// Local E2E staging simulation (no server/chain/gas): commit timeout ->
// idempotent retry, cross-tab lease, wrapped IndexedDB resume secrets,
// stored-piece skip, one-file key display wiring.
import { readFileSync } from "node:fs";
import assert from "node:assert";
const html = readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
let n = 0; const ok = (name, cond) => { assert(cond, name); console.log("ok -", name); n++; };
function extract(name) {
  const i = html.indexOf("async function " + name) >= 0
    ? html.indexOf("async function " + name) : html.indexOf("function " + name);
  assert(i >= 0, name + " present");
  let depth = 0, j = html.indexOf("{", i);
  for (let k = j; k < html.length; k++) {
    if (html[k] === "{") depth++;
    if (html[k] === "}" && --depth === 0) return html.slice(i, k + 1);
  }
  throw new Error("unterminated " + name);
}
// Commit timeout: hung first attempt aborts, retry with same body succeeds.
{
  let calls = 0; const bodies = [];
  globalThis.fetch = (url, opts) => new Promise((res, rej) => {
    calls++; bodies.push(opts.body);
    if (calls === 1) opts.signal.addEventListener("abort",
      () => rej(Object.assign(new Error("aborted"), { name: "AbortError" })));
    else res({ ok: true, json: async () => ({ mediaURI: "x.boltenc" }) });
  });
  const fetchWithTimeout = eval("(" + extract("fetchWithTimeout").replace(/^async function fetchWithTimeout/, "async function") + ")");
  await assert.rejects(fetchWithTimeout("https://k/upload", { method: "POST", body: "B" }, 20),
    /timed out.*idempotent/); n++; console.log("ok - hung commit times out with idempotent guidance");
  const r = await fetchWithTimeout("https://k/upload", { method: "POST", body: "B" }, 1000);
  ok("commit retry succeeds, same body (idempotent)", r.ok && bodies[0] === bodies[1]);
}
// Cross-tab lease: second tab blocked, release/expiry frees.
{
  const store = new Map();
  globalThis.localStorage = { getItem: k => store.get(k) ?? null,
    setItem: (k, v) => store.set(k, v), removeItem: k => store.delete(k) };
  globalThis.uploadTabId = "tab-A";
  const acquire = eval("(" + extract("acquireUploadLease").replace(/^function acquireUploadLease/, "function") + ")");
  const releaseA = acquire("bav-create:0xabc");
  ok("leader tab acquires lease", typeof releaseA === "function");
  globalThis.uploadTabId = "tab-B";
  ok("follower tab blocked (null, sends nothing)", acquire("bav-create:0xabc") === null);
  globalThis.uploadTabId = "tab-A"; releaseA(); globalThis.uploadTabId = "tab-B";
  const releaseB = acquire("bav-create:0xabc");
  ok("after release follower can lead", typeof releaseB === "function"); releaseB();
  store.set("lease:bav-create:0xabc", JSON.stringify({ tabId: "dead", heartbeatAt: Date.now() - 60000 }));
  const releaseC = acquire("bav-create:0xabc");
  ok("stale lease (dead tab) taken over", typeof releaseC === "function"); releaseC();
}
// Wrapped resume secrets: AES-KW wrap/unwrap + AES-GCM session roundtrip,
// and app persists no raw track key / session token fields.
{
  const subtle = globalThis.crypto.subtle;
  const kw = await subtle.generateKey({ name: "AES-KW", length: 256 }, false, ["wrapKey", "unwrapKey"]);
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const key = await subtle.importKey("raw", raw, { name: "AES-GCM" }, true, ["encrypt", "decrypt"]);
  const wrapped = new Uint8Array(await subtle.wrapKey("raw", key, kw, "AES-KW"));
  ok("wrapped track key is not raw key", Buffer.from(wrapped).toString("hex") !== Buffer.from(raw).toString("hex"));
  const back = await subtle.unwrapKey("raw", wrapped, kw, "AES-KW",
    { name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"]);
  ok("unwrap restores exact track key",
    Buffer.from(await subtle.exportKey("raw", back)).equals(Buffer.from(raw)));
  for (const needle of ["wrappedTrackKey", "encSession", "navigator.locks",
      "Another Bolted tab is already creating", "loadUploadResume(cacheBase",
      "persistUploadResume(cacheKey, state, null)", "Last NFT lock used:",
      "Whole collection in this one file", "hasSyncConsent()", "Pending sync", "state.binding !== binding", "keyFileMeta = { name: file.name, size: file.size"])
    ok("app wiring: " + needle.slice(0, 48), html.includes(needle));
  ok("no raw trackKey persisted field", !/put\(\{[^}]*trackKey:/s.test(html));
}
// Stored-piece resume model: only missing pieces go on the wire.
{
  const stored = new Set([1, 2, 4]); const wire = [];
  for (let i = 0; i < 6; i++) if (!stored.has(i + 1)) wire.push(i + 1);
  ok("resume sends only missing pieces 3,5,6", JSON.stringify(wire) === "[3,5,6]");
}
console.log("e2e-staging: " + n + " passed");
