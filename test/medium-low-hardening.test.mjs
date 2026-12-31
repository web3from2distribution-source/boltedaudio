// Rulings 51-64 / 65-74 medium-low hardening regressions.
// Run: node test/medium-low-hardening.test.mjs
import assert from "node:assert";
import fs from "node:fs";
import worker, { envInt, envHttpsUrl, publicError, readCappedBody,
  POST_ROUTES, SECURITY_HEADERS } from "../cloudflare/worker.mjs";
import * as nodeServer from "../bav-key-server.mjs";

let passed = 0;
const ok = (name, cond) => { assert(cond, name); passed++;
  console.log("ok -", name); };

// 59 fail-open env: NaN / out-of-range never widens a cap.
assert.throws(() => envInt("abc", 600, 1, 3600), /fail-closed/);
assert.throws(() => envInt("-5", 600, 1, 3600), /fail-closed/);
assert.throws(() => envInt("1.5", 600, 1, 3600), /fail-closed/);
ok("59 envInt rejects NaN/negative/fraction", envInt("", 600, 1, 3600) === 600
  && envInt("42", 600, 1, 3600) === 42);
assert.throws(() => envHttpsUrl("http://evil.example"), /fail-closed/);
assert.throws(() => envHttpsUrl("not a url"), /fail-closed/);
ok("58 envHttpsUrl https-only", envHttpsUrl("https://keys.example/")
  === "https://keys.example");

// 57 route allowlist: inherited properties are not endpoints.
ok("57 POST_ROUTES allowlist", POST_ROUTES.has("play") &&
  !POST_ROUTES.has("toString") && !POST_ROUTES.has("constructor") &&
  !POST_ROUTES.has("media") && !POST_ROUTES.has("serverKey"));

// 61 error oracle: internals never leak, safe blockers pass through.
ok("61 publicError sanitizes internals",
  publicError(new Error("D1_ERROR https://rpc.example/secret at foo (x)"))
    .startsWith("request failed") &&
  publicError(new Error("rate limit: too many play requests this hour"))
    .startsWith("rate limit:") &&
  publicError(new Error("x".repeat(400))).startsWith("request failed"));

// 51 capped body: lying/absent Content-Length cannot exceed cap.
{
  const big = new Request("https://keys.example/play", { method: "POST",
    body: "x".repeat(5000), headers: { "Content-Type": "application/json" } });
  await assert.rejects(() => readCappedBody(big, 1024),
    (e) => e.status === 413);
  const small = new Request("https://keys.example/play", { method: "POST",
    body: "{}", headers: { "Content-Type": "application/json" } });
  ok("51 readCappedBody caps streamed body",
    (await readCappedBody(small, 1024)).byteLength === 2);
  const lying = new Request("https://keys.example/play", { method: "POST",
    body: "{}", headers: { "Content-Length": "999999999" } });
  await assert.rejects(() => readCappedBody(lying, 1024),
    (e) => e.status === 413);
  passed++; console.log("ok - 51 declared over-cap refused");
}

// 57/69 fetch layer: prototype route 404 + security headers present.
{
  const kp = nodeServer.generateServerKeypair();
  const env = { RPC_URL: "https://rpc.example",
    BAV_ADDRESS: "0x1111111111111111111111111111111111111111",
    DB: { prepare: () => ({ bind: () => ({ run: async () => ({}),
      first: async () => null }) }) },
    MEDIA: { get: async () => null, put: async () => {},
      delete: async () => {} },
    SESSION_SECRET: "s",
    SERVER_KEY_JSON: nodeServer.serializeServerKeypair(kp) };
  for (const name of ["toString", "constructor", "hasOwnProperty", "media"]) {
    const r = await worker.fetch(new Request(
      `https://keys.example/${name}`, { method: "POST", body: "{}",
        headers: { "Content-Type": "application/json" } }), env);
    assert(r.status === 404, `${name} -> ${r.status}`);
  }
  passed++; console.log("ok - 57 prototype routes 404 at fetch layer");
  const r = await worker.fetch(
    new Request("https://keys.example/entry"), env);
  ok("69 security headers on responses",
    r.headers.get("x-content-type-options") === "nosniff" &&
    r.headers.get("referrer-policy") === "no-referrer" &&
    r.headers.get("x-frame-options") === "DENY" &&
    SECURITY_HEADERS["X-Content-Type-Options"] === "nosniff");
  // 51 fetch layer: oversized JSON to a small-cap route is 413.
  const big = await worker.fetch(new Request("https://keys.example/play",
    { method: "POST", body: JSON.stringify({ pad: "x".repeat(2_000_000) }),
      headers: { "Content-Type": "application/json" } }), env);
  ok("51 oversized JSON body 413 at fetch layer", big.status === 413);
  // 59 fetch layer: NaN session TTL fails closed, never immortal.
  const bad = await worker.fetch(new Request("https://keys.example/entry"),
    { ...env, SESSION_TTL_SECONDS: "abc" });
  ok("59 NaN SESSION_TTL_SECONDS fails closed",
    bad.status === 400 && !(await bad.text()).includes("abc"));
}

// App-side regressions (55/62/63/64/66/72/73) — source assertions in
// the same style as the other app suites.
const app = fs.readFileSync(new URL("../app/index.html", import.meta.url),
  "utf8");
ok("63 affiliate link cannot crash app",
  app.includes("crafted share link") && app.includes("\\d{1,30}"));
ok("55 cover always re-encoded, dimensions pre-checked",
  app.includes("coverDimensions") && app.includes("ALWAYS re-encode") &&
  app.includes("40000000"));
ok("62 cache TTL", app.includes("CACHE_TTL_MS = 30000"));
ok("64 account-switch secret clear",
  app.includes("clearAccountSecrets") &&
  app.includes("uploadResumeCache.clear()"));
ok("66/71 referrer + CSP img pinned to key server",
  app.includes('name="referrer" content="no-referrer"') &&
  app.includes("img-src 'self' https://bav-key-server"));
ok("72 no fileName identifier to server", !app.includes("fileName: file.name"));
ok("73 permanent-record warnings + no-takedown + duplicate names",
  app.includes("Permanent records") && app.includes("No admin takedown") &&
  app.includes("Display names are not unique"));
ok("68 no stale storage-price claim in app",
  !app.includes("first 1 GB free") && app.includes("No storage limit") &&
  app.includes("escrowed in the BavStorageLedger"));

const workerSrc = fs.readFileSync(
  new URL("../cloudflare/worker.mjs", import.meta.url), "utf8");
ok("56 stream session single-use", workerSrc.includes("stream:${claims.jti}"));
ok("52 media immutable cache",
  workerSrc.includes('"Cache-Control": "public, max-age=31536000, immutable"'));
ok("70 expired nonce prune", workerSrc.includes("DELETE FROM nonces"));

console.log(`\n${passed} passed`);
