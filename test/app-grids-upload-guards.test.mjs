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
// Rulings 26A/28A: EIP-712 typed requests, exercised with a real wallet.
{
  const { ethers } = await import("ethers");
  const { createHash } = await import("node:crypto");
  const sha256HexOf = async (bytes) =>
    "0x" + createHash("sha256").update(bytes).digest("hex");
  const start = app.indexOf("/* ---- EIP-712 typed server requests (rulings 26A/28A) ----");
  const end = app.indexOf("/* ---- end EIP-712 typed server requests ---- */", start);
  assert(start > 0 && end > start, "typed block extractable");
  const wallet = new ethers.Wallet("0x" + "11".repeat(32));
  const registry = "0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd";
  const typed = new Function(
    "ethers", "signer", "account", "CONTRACT_ADDRESS", "POLYGON_CHAIN_ID",
    "sameAddress", "sha256HexOf",
    app.slice(start, end) +
    "; return { BAV_TYPED_DOMAIN, BAV_ACTION_TYPES, canonicalPayload," +
    " canonicalPayloadHash, signTypedRequest };"
  )(ethers, wallet, wallet.address, registry, 137,
    (a, b) => !!a && !!b && String(a).toLowerCase() === String(b).toLowerCase(),
    sha256HexOf);
  assert.deepEqual(typed.BAV_TYPED_DOMAIN,
    { name: "BoltedAudio", version: "2", chainId: 137, verifyingContract: registry });
  ok("typed domain exact", true);
  assert.deepEqual(typed.BAV_ACTION_TYPES.BAVAction.map((f) => f.name + ":" + f.type),
    ["wallet:address", "action:string", "id:string", "payloadHash:bytes32",
     "timestamp:uint64", "nonce:string"]);
  ok("BAVAction types exact", true);
  const body = { wallet: wallet.address, tokenId: 9,
    wots: { signature: "0xabc", tokenId: 9 }, signature: "0xdead", typed: { x: 1 } };
  assert.equal(typed.canonicalPayload(body),
    JSON.stringify({ tokenId: 9, wallet: wallet.address,
      wots: { signature: "0xabc", tokenId: 9 } }));
  ok("canonical payload sorted, top-strip only, nested signature bound", true);
  const signed = await typed.signTypedRequest("play", 9,
    { wallet: wallet.address, tokenId: 9, wots: { signature: "0xabc" } });
  assert.deepEqual(Object.keys(signed.typed).sort(),
    ["action", "id", "nonce", "payloadHash", "timestamp"]);
  assert.equal(signed.typed.action, "play"); assert.equal(signed.typed.id, "9");
  assert.match(signed.typed.nonce, /^[0-9a-f]{32}$/);
  assert.equal(signed.typed.payloadHash,
    await typed.canonicalPayloadHash(signed), "hash excludes signature/typed");
  const recovered = ethers.verifyTypedData(typed.BAV_TYPED_DOMAIN,
    typed.BAV_ACTION_TYPES, { wallet: wallet.address, ...signed.typed },
    signed.signature);
  assert.equal(recovered, wallet.address);
  ok("typed signature recovers signer, payloadHash binds body", true);
  const tamperedHash = await typed.canonicalPayloadHash(
    { ...signed, tokenId: 10 });
  assert.notEqual(tamperedHash, signed.typed.payloadHash);
  ok("tampered payload changes payloadHash", true);
  const signed2 = await typed.signTypedRequest("play", 9,
    { wallet: wallet.address, tokenId: 9, wots: { signature: "0xabc" } });
  assert.notEqual(signed2.typed.nonce, signed.typed.nonce);
  ok("fresh nonce per signed request", true);
  await assert.rejects(
    () => typed.signTypedRequest("play", 9, { wallet: registry, tokenId: 9 }),
    /not the connected wallet/);
  ok("refuses to sign for another wallet", true);
  for (const needle of [
    'signTypedRequest("uploadChunk", i, {',
    "index: i, total: totalPieces, sessionId: session.sessionId",
    "uploadSession: session.sessionToken, partSha256",
    'signTypedRequest("uploadCommit", 0, body)',
    "body.manifestHash = await canonicalPayloadHash(body)",
    'signTypedRequest("upload", 0, {',
    'signTypedRequest("upload", trackId, {',
    'signTypedRequest("sample", track.trackId,',
    'signTypedRequest("play", tokenId, {',
  ]) ok("signed call site: " + needle.slice(0, 48), app.includes(needle));
  ok("no blind message signing in app", !app.includes("signMessage("));
}

// Ruling 31A: covers uploaded only, worker-returned URI guard.
{
  const start = app.indexOf("/* ---- worker cover URI guard (31A) ----");
  const end = app.indexOf("/* ---- end worker cover URI guard ---- */", start);
  assert(start > 0 && end > start, "cover guard extractable");
  const { isWorkerCoverUri, assertWorkerCoverUri } = new Function(
    "KEY_SERVER_URL",
    app.slice(start, end) + "; return { isWorkerCoverUri, assertWorkerCoverUri };"
  )("https://bav-key-server.web3from2distribution.workers.dev");
  const h = "a".repeat(64);
  const good = "https://bav-key-server.web3from2distribution.workers.dev/cover/" + h + ".jpg";
  assert.equal(assertWorkerCoverUri(good), good);
  ok("worker /cover/<sha256>.jpg accepted", true);
  for (const bad of [
    "https://evil.example/cover/" + h + ".jpg",
    "ipfs://" + h + ".jpg",
    "https://bav-key-server.web3from2distribution.workers.dev/cover/" + h + ".svg",
    "https://bav-key-server.web3from2distribution.workers.dev/cover/" + h.toUpperCase() + ".jpg",
    good + "?x=1", good + "#frag",
    "https://bav-key-server.web3from2distribution.workers.dev/media/" + h + ".jpg",
    "", null, undefined,
  ]) assert.equal(isWorkerCoverUri(bad), false, "reject " + bad);
  ok("external/malformed cover URIs rejected client-side", true);
  ok("no external cover input remains", !app.includes('id="imageURI"'));
  ok("createTrack registers only worker cover return",
    app.includes("imageURI = assertWorkerCoverUri(uploaded.imageURI)"));
  ok("setCover path asserts worker cover return",
    app.includes("const imageURI = assertWorkerCoverUri("));
}

// Ruling 24B: batch send quote is one flat fee total, never per copy.
// The app computes no batch-send quote (ABI only); display text is flat.
ok("batch send flat total text",
  app.includes("Batch send is $0.02 flat total up to 100") &&
  app.includes("one fee for the whole batch, not per copy"));
ok("no per-copy batch send fee computation",
  !/transferBatch|sendBatch/.test(app.replace(/"function (transferBatch|sendBatch)[^"]*"/g, "")));
console.log(n + " passed");
