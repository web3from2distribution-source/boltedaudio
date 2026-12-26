// Residuals 52/54/70 sealed on autopilot — cross-reference every
// surface (worker, node, schema, app, terms, policy) agrees.
import assert from "node:assert";
import fs from "node:fs";
import { DEFAULT_LIMITS } from "../cloudflare/worker.mjs";

let passed = 0;
const ok = (n, c) => { assert(c, n); passed++; console.log("ok -", n); };
const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");
const worker = read("../cloudflare/worker.mjs");
const node = read("../bav-key-server.mjs");
const schema = read("../cloudflare/schema.sql");
const app = read("../app/index.html");
const terms = read("../docs/TERMS.md");
const policy = read("../docs/POLICY-UNDECIDED.md");

// 52: public ciphertext + per-IP egress cap, both servers.
ok("52 mediaPerHour limit exists", DEFAULT_LIMITS.mediaPerHour === 600);
ok("52 worker media rate-caps per IP",
  worker.includes('rateLimit(`ip:${String(ip).slice(0, 64)}`, "media", lim.mediaPerHour)') &&
  worker.includes("cf-connecting-ip"));
ok("52 node media rate-caps per IP",
  node.includes("mediaHits") && node.includes("too many media requests"));
ok("52 ciphertext stays public + immutable cache",
  worker.includes('"Cache-Control": "public, max-age=31536000, immutable"'));

// 54: sample locks at registration, history before, both servers.
ok("54 worker sample lock + history table",
  worker.includes("sample is locked at registration") &&
  worker.includes("bav_sample_history"));
ok("54 node sample lock + history",
  node.includes("sample is locked at registration") &&
  node.includes("sampleHistory"));
ok("54 schema sample history", schema.includes("bav_sample_history"));

// 70: watermark trace only, 1-year, operator-only, no history endpoint.
ok("70 worker trace table + prune",
  worker.includes("bav_watermark_traces") &&
  worker.includes("365 * 24 * 3600_000") &&
  worker.includes("DELETE FROM bav_watermark_traces"));
ok("70 node trace file + prune",
  node.includes("watermark-traces.jsonl") &&
  node.includes("365 * 24 * 3600_000"));
ok("70 schema trace table", schema.includes("bav_watermark_traces"));
ok("70 disclosed terms + app + policy",
  terms.includes("kept one year") && app.includes("kept one year") &&
  policy.includes("70 DECIDED"));
ok("52/54 disclosed policy",
  policy.includes("52 DECIDED") && policy.includes("54 DECIDED"));
ok("no stale storage-payment gate in schema",
  !schema.includes("requires credit_usdc") &&
  schema.includes("no storage-payment gate"));

console.log(`residuals-52-54-70: ${passed} passed`);
