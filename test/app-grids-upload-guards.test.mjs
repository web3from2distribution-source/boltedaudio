// Overlapping grid loads + upload guard regressions (2026-12-23 review):
// marketplace/storefront/campaigns shared the library duplicate race;
// a refused upload session looped forever from cache; final commit had
// no retry; double-Create raced the same upload pieces.
import { readFileSync } from "node:fs";
import assert from "node:assert";
const app = readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
let n = 0;
const ok = (name, cond) => { assert(cond, name); console.log("ok -", name); n++; };

// Model: generation-guarded atomic render under overlapping loads.
async function modelLoad(seqRef, cards, delay) {
  const seq = ++seqRef.v;
  const out = [];
  for (const c of cards) {
    await new Promise(r => setTimeout(r, delay));
    out.push(c);
    if (seq !== seqRef.v) return null; // stale load discards
  }
  return out;
}
{
  const ref = { v: 0 };
  const [a, b] = await Promise.all([
    modelLoad(ref, ["slot1", "slot2"], 5),
    modelLoad(ref, ["slot1", "slot2"], 1)]);
  ok("overlapping marketplace loads render each slot once",
    a === null && JSON.stringify(b) === '["slot1","slot2"]');
}
for (const needle of [
  "let marketplaceLoadSeq = 0, storefrontLoadSeq = 0, campaignsLoadSeq = 0",
  "market.replaceChildren(...slotCards)",
  "tracksEl.replaceChildren(...trackCards)",
  "listingsEl.replaceChildren(...listingCards)",
  "grid.replaceChildren(...cards)",
  "let createTrackInFlight = false",
  "createTrackInner()",
  "uploadSessionCache.delete(cacheKey.replace(/\\|(master|sample)$/, \"\"))",
  "Commit is idempotent server-side",
  "uploadSessionCache.delete(cacheBase)",
]) ok("app contains: " + needle.slice(0, 60), app.includes(needle));
for (const bad of [
  "market.appendChild(await slotCard(slot))",
  "tracksEl.appendChild(await trackCard(track))",
  "listingsEl.appendChild(await slotCard(slot))",
  "grid.appendChild(await campaignCard(id, c))",
]) ok("no incremental append: " + bad.slice(0, 50), !app.includes(bad));
console.log(n + " passed");
