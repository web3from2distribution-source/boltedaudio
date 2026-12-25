// Worker key-server tests with in-memory D1/KV mocks + mocked chain.
// Run from repo root so noble/ethers resolve:
//   node cloudflare/test/worker.test.mjs
// Cross-compatibility is proven against ../bav-key-server.mjs directly:
// Node-wrapped keys unwrap in the Worker and vice versa; unlock challenge
// and WOTS verification match byte-for-byte.
import assert from "node:assert";
import crypto from "node:crypto";
import { ethers } from "ethers";
import * as nodeServer from "../../bav-key-server.mjs";
import worker, {
  createRoutes, unlockChallenge, wrapTrackKey, unwrapTrackKey,
  parseServerKeypair, sha256Hex, recoverSigner, WRAPPED_KEY_BYTES,
  r2AsKv, STREAM_PIECE_PLAIN_BYTES, parseBoltencV2Header, createChain,
  streamTotalPieces, streamPiecePlainBytes, streamPieceWireBytes
} from "../worker.mjs";
const readStream = async (stream) =>
  Buffer.from(await new Response(stream).arrayBuffer());

let passed = 0;
const ok = (name, cond) => { assert(cond, name); passed++; console.log("ok -", name); };
const rejects = async (name, fn, match) => {
  try { await fn(); } catch (e) {
    assert(match.test(e.message), `${name}: wrong error "${e.message}"`);
    passed++; console.log("ok -", name); return;
  }
  assert.fail(`${name}: did not throw`);
};

// --- in-memory D1 / R2 mocks (same surface the Worker uses) ---
function mockDb() {
  const records = new Map(), nonces = new Set();
  return {
    records, nonces,
    prepare(sql) {
      return {
        bind(...args) {
          return {
            async first() {
              if (sql.startsWith("SELECT * FROM records"))
                return records.get(args[0]) ?? null;
              throw new Error("unmocked first: " + sql);
            },
            async run() {
              if (sql.includes("INSERT INTO nonces")) {
                if (nonces.has(args[0])) throw new Error("UNIQUE constraint failed");
                nonces.add(args[0]); return { success: true };
              }
              if (sql.includes("INSERT OR IGNORE INTO records")) {
                const [content_hash, artist, media_uri, ciphertext_hash,
                  key_hash, wrapped_key, created_at] = args;
                if (!records.has(content_hash)) records.set(content_hash, {
                  content_hash, artist, media_uri, ciphertext_hash, key_hash,
                  wrapped_key, sample_uri: null, sample_hash: null,
                  sample_ciphertext_hash: null, sample_key_hash: null,
                  sample_wrapped_key: null, created_at });
                return { success: true };
              }
              if (sql.includes("UPDATE records")) {
                const [sample_uri, sample_hash, sample_ciphertext_hash,
                  sample_key_hash, sample_wrapped_key, content_hash] = args;
                Object.assign(records.get(content_hash), {
                  sample_uri, sample_hash, sample_ciphertext_hash,
                  sample_key_hash, sample_wrapped_key });
                return { success: true };
              }
              throw new Error("unmocked run: " + sql);
            }
          };
        }
      };
    }
  };
}
function mockKv() {
  const objs = new Map();
  return {
    objs,
    async delete(k) { objs.delete(k); },
    async put(k, v) {
      const bytes = typeof v === "string" ? new TextEncoder().encode(v) : Uint8Array.from(v);
      assert(bytes.length <= 25 * 1024 * 1024, "KV 25 MiB value cap");
      objs.set(k, bytes);
    },
    async get(k, type) {
      const v = objs.get(k);
      if (!v) return null;
      if (type === "json") return JSON.parse(new TextDecoder().decode(v));
      if (type === "arrayBuffer")
        return v.buffer.slice(v.byteOffset, v.byteOffset + v.length);
      return new TextDecoder().decode(v);
    }
  };
}

// --- WOTS line builder (mirrors test/key-server-wots.test.mjs) ---
const NUM_CHAINS = 67;
const chainStep = (x, n) => { let v = x; for (let i = 0; i < n; i++) v = ethers.keccak256(v); return v; };
function nibbles(digestHex) {
  const d = [];
  for (const byte of ethers.getBytes(digestHex)) d.push(byte >> 4, byte & 0x0f);
  let c = 0; for (const n of d) c += 15 - n;
  d.push((c >> 8) & 0x0f, (c >> 4) & 0x0f, c & 0x0f);
  return d;
}
const tokenSeed = (seed, reg, tokenId, trackId) => ethers.keccak256(ethers.solidityPacked(
  ["string", "bytes32", "address", "uint256", "uint256", "uint256"],
  ["BAV-WOTS-TOKEN-SK", seed, reg, tokenId, trackId, 137]));
const secretChain = (tSeed, j) => ethers.keccak256(ethers.solidityPacked(
  ["string", "bytes32", "uint256"], ["BAV-WOTS-TOKEN-CHAIN", tSeed, j]));
function makeLine(seed, reg, wallet, tokenId, trackId) {
  const tSeed = tokenSeed(seed, reg, tokenId, trackId);
  const pk = [], challenge = unlockChallenge(reg, wallet, tokenId, trackId);
  const d = nibbles(challenge), sig = [];
  for (let j = 0; j < NUM_CHAINS; j++) {
    pk.push(chainStep(secretChain(tSeed, j), 15));
    sig.push(chainStep(secretChain(tSeed, j), d[j]));
  }
  return { tokenId, trackId, pkHash: ethers.keccak256(ethers.concat(pk)),
           challenge, signature: ethers.concat(sig) };
}

// --- fixture ---
const registry = "0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd";
const artist = ethers.Wallet.createRandom();
const fan = ethers.Wallet.createRandom();
const stranger = ethers.Wallet.createRandom();
const fanSeed = ethers.keccak256(ethers.toUtf8Bytes("fan-content-seed"));
const master = Buffer.from("PLAINTEXT MASTER AUDIO BYTES ".repeat(64));
const sampleClip = Buffer.from("PLAINTEXT SAMPLE CLIP ".repeat(16));
const masterHash = nodeServer.sha256Hex(master);
const sampleHash = nodeServer.sha256Hex(sampleClip);

const nodeKp = nodeServer.generateServerKeypair();
const serverKeyJson = nodeServer.serializeServerKeypair(nodeKp);
const workerKp = parseServerKeypair(serverKeyJson);

// Cross-compat: challenge, wrap both directions, signer recovery.
ok("unlockChallenge matches Node server",
  unlockChallenge(registry, fan.address, 42, 7) ===
  nodeServer.unlockChallenge(registry, fan.address, 42, 7));
{
  const trackKey = crypto.randomBytes(32);
  const nodeWrapped = nodeServer.wrapTrackKey(nodeKp.publicKey, trackKey, masterHash, false);
  ok("wrapped length", nodeWrapped.length === WRAPPED_KEY_BYTES);
  const out = await unwrapTrackKey(workerKp, new Uint8Array(nodeWrapped), masterHash, false);
  ok("Node-wrapped key unwraps in Worker", Buffer.from(out).equals(trackKey));
  const workerWrapped = await wrapTrackKey(
    new Uint8Array(nodeKp.publicKey), new Uint8Array(trackKey), masterHash, true);
  const back = nodeServer.unwrapTrackKey(nodeKp, Buffer.from(workerWrapped), masterHash, true);
  ok("Worker-wrapped key unwraps in Node server", back.equals(trackKey));
  await rejects("wrong label refuses", () =>
    unwrapTrackKey(workerKp, new Uint8Array(nodeWrapped), sampleHash, false), /./);
}
{
  const message = "BAV|play|42|" + Date.now() + "|abc";
  const sig = await fan.signMessage(message);
  ok("recoverSigner matches ethers", eq(recoverSigner(message, sig), fan.address));
  function eq(a, b) { return a.toLowerCase() === b.toLowerCase(); }
}

const chain = {
  track: null, owner: fan.address, playable: true,
  anchored: makeLine(fanSeed, registry, fan.address, 42, 7).pkHash,
  profiles: new Set([artist, fan].map(w => w.address.toLowerCase())),
  heard: new Set()
};
const bav = {
  async tracks() { return chain.track; },
  async profiles(w) {
    const exists = chain.profiles.has(String(w).toLowerCase());
    return { name: exists ? "fan" : "", metadataURI: "", createdAt: exists ? 1n : 0n, exists };
  },
  async fileTrack(id) { return Number(id) === 42 ? 7n : 0n; },
  async balanceOf(w) {
    return BigInt(chain.owner.toLowerCase() === String(w).toLowerCase() ? 1 : 0);
  },
  async tokenOfOwnerByIndex() { return 42n; },
  async ownerOf() { return chain.owner; },
  async canPlay(id, w) {
    return chain.playable && chain.owner.toLowerCase() === String(w).toLowerCase() &&
      chain.profiles.has(String(w).toLowerCase());
  },
  async tokenWotsPkHash() { return chain.anchored; },
  async hasHeardSample(id, w) { return chain.heard.has(`${id}:${String(w).toLowerCase()}`); },
  async getPlaybackData(id, w) {
    const allowed = await bav.canPlay(id, w); const t = chain.track;
    return { allowed, trackId: 7n, mediaType: t.mediaType, contentHash: t.contentHash,
      imageURI: t.imageURI, mediaURI: allowed ? t.mediaURI : "", description: t.description };
  },
  async getSamplePlayback(id, w) {
    const t = chain.track;
    const unlocked = chain.heard.has(`${id}:${String(w).toLowerCase()}`) ||
      t.artist.toLowerCase() === String(w).toLowerCase();
    return { unlocked, mediaType: t.mediaType, contentHash: t.contentHash,
      imageURI: t.imageURI, sampleURI: unlocked ? t.sampleURI : "" };
  }
};
const db = mockDb(), kv = mockKv();
const routes = createRoutes({
  bav, registry, db, media: kv, mediaChunkBytes: 1024,
  publicBaseUrl: "https://keys.example",
  sessionSecret: "test-session-secret", serverKeyJson
});

ok("serverKey shape", (() => {
  const j = routes.serverKey().json;
  return j.algorithm === nodeServer.WRAP_ALGORITHM &&
    Buffer.from(j.publicKey, "base64").length === 1216 &&
    j.fingerprint === sha256Hex(new Uint8Array(Buffer.from(j.publicKey, "base64")));
})());

// Client-side encryption exactly as the app does (Node reference wrap).
const serverPublicKey = nodeKp.publicKey;
function clientEncrypt(plaintext, labelHash, role) {
  const key = crypto.randomBytes(32);
  const cipher = nodeServer.encryptBoltenc(plaintext, key);
  return {
    ciphertext: cipher.toString("base64"),
    wrappedKey: nodeServer.wrapTrackKey(serverPublicKey, key, labelHash,
      role === "sample").toString("base64"),
    keyHash: nodeServer.sha256Hex(key),
    ciphertextHash: nodeServer.sha256Hex(cipher),
    _key: key
  };
}
let nonce = 0;
async function signed(wallet, action, id, extra = {}) {
  const message = `BAV|${action}|${id}|${Date.now()}|nonce-${++nonce}`;
  return { wallet: wallet.address, message,
    signature: await wallet.signMessage(message), ...extra };
}

// Upload (master + sample), register URIs in mock chain.
const mp = clientEncrypt(master, masterHash, "master");
const sp = clientEncrypt(sampleClip, masterHash, "sample");
const up = await routes.upload(await signed(artist, "upload", 0, {
  trackId: 0, contentHash: masterHash,
  ciphertext: mp.ciphertext, wrappedKey: mp.wrappedKey,
  keyHash: mp.keyHash, ciphertextHash: mp.ciphertextHash,
  sample: { sampleHash, ciphertext: sp.ciphertext, wrappedKey: sp.wrappedKey,
    keyHash: sp.keyHash, ciphertextHash: sp.ciphertextHash }
}));
ok("upload returns media/sample URIs on Worker origin",
  up.json.mediaURI === `https://keys.example/media/${masterHash}.boltenc` &&
  up.json.sampleURI === `https://keys.example/media/${masterHash}.sample.boltenc` &&
  up.json.alreadyStored === false);
ok("ciphertext chunked in KV + manifest, record+wrapped key in D1",
  kv.objs.has(`${masterHash}.boltenc#manifest`) &&
  kv.objs.has(`${masterHash}.boltenc#0`) &&
  kv.objs.has(`${masterHash}.boltenc#1`) && db.records.has(masterHash));
chain.track = {
  artist: artist.address, mediaType: 0, contentHash: masterHash,
  description: "test", imageURI: "ipfs://img", sampleURI: up.json.sampleURI,
  mediaURI: up.json.mediaURI, price: 0n, exists: true
};

// Re-upload same artist: alreadyStored, key does not rotate.
const mp2 = clientEncrypt(master, masterHash, "master");
const up2 = await routes.upload(await signed(artist, "upload", 0, {
  trackId: 0, contentHash: masterHash, ciphertext: mp2.ciphertext,
  wrappedKey: mp2.wrappedKey, keyHash: mp2.keyHash,
  ciphertextHash: mp2.ciphertextHash
}));
ok("re-upload alreadyStored, original key kept",
  up2.json.alreadyStored === true &&
  db.records.get(masterHash).key_hash === mp.keyHash);

// Plaintext + copycat refusals.
await rejects("plaintext upload rejected", async () =>
  routes.upload(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: masterHash, plaintext: "x",
    ciphertext: mp.ciphertext, wrappedKey: mp.wrappedKey,
    keyHash: mp.keyHash, ciphertextHash: mp.ciphertextHash
  })), /plaintext/);
await rejects("copycat artist rejected", async () => {
  chain.profiles.add(stranger.address.toLowerCase());
  return routes.upload(await signed(stranger, "upload", 0, {
    trackId: 0, contentHash: masterHash, ciphertext: mp.ciphertext,
    wrappedKey: mp.wrappedKey, keyHash: mp.keyHash,
    ciphertextHash: mp.ciphertextHash
  }));
}, /upload rejected/);

// Play: full alignment releases the original key.
const line = makeLine(fanSeed, registry, fan.address, 42, 7);
const playBody = await signed(fan, "play", 42, { tokenId: 42, wots: line });
const played = await routes.play(playBody);
ok("play releases original track key + session",
  Buffer.from(played.json.key, "base64").equals(mp._key) &&
  played.json.url === up.json.mediaURI && !!played.json.sessionToken &&
  played.json.format === "boltenc-v1");
const sess = await routes.session({ sessionToken: played.json.sessionToken });
ok("session verifies", sess.json.valid === true && sess.json.scope === "play");
await rejects("replayed nonce refused", () => routes.play(playBody), /replayed/);
await rejects("no WOTS line = plain refusal", async () =>
  routes.play(await signed(fan, "play", 42, { tokenId: 42 })),
  /no key line was presented/);
await rejects("wrong WOTS line = plain refusal", async () =>
  routes.play(await signed(fan, "play", 42, {
    tokenId: 42,
    wots: makeLine(ethers.keccak256(ethers.toUtf8Bytes("other-seed")),
      registry, fan.address, 42, 7)
  })), /does not match this NFT's anchored pattern/);
chain.owner = stranger.address;
await rejects("non-owner = plain refusal", async () =>
  routes.play(await signed(fan, "play", 42, { tokenId: 42, wots: line })),
  /not in your wallet/);
chain.owner = fan.address;
chain.anchored = ethers.ZeroHash;
await rejects("unanchored (transferred) = plain refusal", async () =>
  routes.play(await signed(fan, "play", 42, { tokenId: 42, wots: line })),
  /no anchored key pattern/);
chain.anchored = line.pkHash;

// Sample: entitled fan gets sample key; unentitled refused in plain words.
await rejects("unentitled sample refused", async () =>
  routes.sample(await signed(fan, "sample", 7, { trackId: 7 })),
  /sample is not unlocked for this wallet/);
chain.heard.add(`7:${fan.address.toLowerCase()}`);
const sampled = await routes.sample(await signed(fan, "sample", 7, { trackId: 7 }));
ok("entitled sample releases sample key",
  Buffer.from(sampled.json.key, "base64").equals(sp._key) &&
  sampled.json.sampleHash === sampleHash);

// Media serving + hash-name guard.
const media = await routes.media(`${masterHash}.boltenc`);
ok("media serves ciphertext (streamed)", (await readStream(media.stream)).equals(
  Buffer.from(mp.ciphertext, "base64")) && media.bytes > 0);
await rejects("media rejects non-hash name", () =>
  routes.media("../../etc/passwd"), /not found/);

// KV integrity: missing chunk / tampered manifest fail closed.
{
  const saved = kv.objs.get(`${masterHash}.boltenc#1`);
  kv.objs.delete(`${masterHash}.boltenc#1`);
  await rejects("media missing KV chunk = not found", () =>
    routes.media(`${masterHash}.boltenc`), /not found/);
  await rejects("play missing KV chunk = plain syncing refusal", async () =>
    routes.play(await signed(fan, "play", 42, { tokenId: 42, wots: line })),
    /still syncing/);
  kv.objs.set(`${masterHash}.boltenc#1`, saved);
  const manifest = JSON.parse(new TextDecoder().decode(
    kv.objs.get(`${masterHash}.boltenc#manifest`)));
  manifest.sha256 = "0x" + "00".repeat(32);
  kv.objs.set(`${masterHash}.boltenc#manifest`,
    new TextEncoder().encode(JSON.stringify(manifest)));
  await rejects("media tampered manifest hash = not found", () =>
    routes.media(`${masterHash}.boltenc`), /not found/);
  manifest.sha256 = mp.ciphertextHash;
  kv.objs.set(`${masterHash}.boltenc#manifest`,
    new TextEncoder().encode(JSON.stringify(manifest)));
  const again = await routes.media(`${masterHash}.boltenc`);
  ok("media restored after KV repair", (await readStream(again.stream)).equals(
    Buffer.from(mp.ciphertext, "base64")));
}

// Cover upload: rides signed upload, magic-byte gated, content-addressed.
{
  const png = Buffer.concat([
    Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a]), Buffer.from("cover-bytes")]);
  const coverPart = { data: png.toString("base64"), type: "image/png" };
  const upCover = await routes.upload(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: masterHash, ciphertext: mp.ciphertext,
    wrappedKey: mp.wrappedKey, keyHash: mp.keyHash,
    ciphertextHash: mp.ciphertextHash, cover: coverPart
  }));
  ok("cover rides upload, returns imageURI",
    /^https:\/\/keys\.example\/cover\/[0-9a-f]{64}\.png$/.test(upCover.json.imageURI));
  const name = upCover.json.imageURI.split("/cover/")[1];
  const served = await routes.cover(name);
  ok("cover GET serves exact bytes + type + nosniff/immutable",
    Buffer.from(served.raw).equals(png) && served.type === "image/png" &&
    served.headers["X-Content-Type-Options"] === "nosniff" &&
    /immutable/.test(served.headers["Cache-Control"]));
  const keysBefore = [...kv.objs.keys()].filter(k => k.startsWith("cover/")).length;
  const again = await routes.upload(await signed(artist, "upload", 7, {
    trackId: 7, coverOnly: true, cover: coverPart
  }));
  ok("cover-only replace upload dedupes identical bytes",
    again.json.imageURI === upCover.json.imageURI &&
    [...kv.objs.keys()].filter(k => k.startsWith("cover/")).length === keysBefore);
  await rejects("cover SVG refused by magic bytes", async () =>
    routes.upload(await signed(artist, "upload", 7, {
      trackId: 7, coverOnly: true,
      cover: { data: Buffer.from("<svg onload=alert(1)>").toString("base64"),
        type: "image/png" }
    })), /JPG, PNG, or WebP/);
  await rejects("cover oversize refused", async () =>
    routes.upload(await signed(artist, "upload", 7, {
      trackId: 7, coverOnly: true,
      cover: { data: Buffer.concat([png.subarray(0,8),
        Buffer.alloc(5*1024*1024)]).toString("base64"), type: "image/png" }
    })), /over 5 MB/);
  await rejects("cover-only by non-artist refused", async () =>
    routes.upload(await signed(fan, "upload", 7, {
      trackId: 7, coverOnly: true, cover: coverPart
    })), /not this track's artist/);
  const replayBody = await signed(artist, "upload", 7, {
    trackId: 7, coverOnly: true, cover: coverPart });
  await routes.upload(replayBody);
  await rejects("cover replayed nonce refused", () =>
    routes.upload(replayBody), /replayed/);
  await rejects("cover bad name refused", () =>
    routes.cover("../../etc/passwd"), /not found/);
  const rCover = await worker.fetch(new Request(
    "https://keys.example/cover/" + name), {
      RPC_URL: "https://rpc.example", BAV_ADDRESS: registry,
      DB: db, MEDIA: kv, SESSION_SECRET: "s", SERVER_KEY_JSON: serverKeyJson });
  ok("fetch /cover 200 + image type + nosniff",
    rCover.status === 200 &&
    rCover.headers.get("Content-Type") === "image/png" &&
    rCover.headers.get("X-Content-Type-Options") === "nosniff");
}

// Entry gate: designated track 7, creator = artist. Disabled by default
// above (all prior tests); here configured and enforced on play/upload,
// samples stay open, creator bypasses, config is public.
{
  const gated = createRoutes({
    bav, registry, db, media: kv, mediaChunkBytes: 1024,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    entryTrackId: 7, entryCreatorWallet: artist.address
  });
  const cfg = gated.entryConfig().json;
  ok("entry config public shape (45 min / $0.45 / preview open)",
    cfg.configured === true && cfg.entryTrackId === 7 &&
    cfg.minutes === 45 && cfg.priceUsdc === "0.45" &&
    cfg.previewOpen === true && cfg.creatorWallet === artist.address.toLowerCase());
  const entered = await gated.entry(await signed(fan, "entry", 7,
    { entryWots: line }));
  ok("entry: key owner + aligned WOTS line admitted + session",
    entered.json.allowed === true && entered.json.via === "key" &&
    entered.json.tokenId === 42 && !!entered.json.sessionToken);
  const denied = await gated.entry(await signed(stranger, "entry", 7, {}));
  ok("entry: no key copy denied, invite-only reason, no session",
    denied.json.allowed === false && /invite-only/.test(denied.json.reason) &&
    !denied.json.sessionToken);
  const noLine = await gated.entry(await signed(fan, "entry", 7, {}));
  ok("entry: key without line denied, manual-sync reason",
    noLine.json.allowed === false && /Sync with library/.test(noLine.json.reason));
  const creatorIn = await gated.entry(await signed(artist, "entry", 7, {}));
  ok("entry: creator wallet sole bypass, no WOTS line needed",
    creatorIn.json.allowed === true && creatorIn.json.via === "creator");
  const gatedPlay = await gated.play(await signed(fan, "play", 42,
    { tokenId: 42, wots: line, entryWots: line }));
  ok("gated play releases key for member", !!gatedPlay.json.key);
  await rejects("gated play without entry line refused", async () =>
    gated.play(await signed(fan, "play", 42, { tokenId: 42, wots: line })),
    /entry key required/);
  await rejects("gated upload by non-member refused", async () =>
    gated.upload(await signed(stranger, "upload", 0, {
      trackId: 0, contentHash: masterHash, ciphertext: mp.ciphertext,
      wrappedKey: mp.wrappedKey, keyHash: mp.keyHash,
      ciphertextHash: mp.ciphertextHash
    })), /entry key required/);
  const png = Buffer.concat([
    Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a]), Buffer.from("gated-cover")]);
  const creatorUp = await gated.upload(await signed(artist, "upload", 7, {
    trackId: 7, coverOnly: true,
    cover: { data: png.toString("base64"), type: "image/png" }
  }));
  ok("gated upload: creator bypass passes", !!creatorUp.json.imageURI);
  const openSample = await gated.sample(await signed(fan, "sample", 7,
    { trackId: 7 }));
  ok("gated sample preview stays open (no entry line)",
    !!openSample.json.key);
  assert.throws(() => createRoutes({ bav, registry, db, media: kv,
    sessionSecret: "x", serverKeyJson, entryTrackId: -1 }), /ENTRY_TRACK_ID/);
  passed++; console.log("ok - invalid ENTRY_TRACK_ID fails closed");
  assert.throws(() => createRoutes({ bav, registry, db, media: kv,
    sessionSecret: "x", serverKeyJson, entryCreatorWallet: "nope" }),
    /ENTRY_CREATOR_WALLET/);
  passed++; console.log("ok - invalid ENTRY_CREATOR_WALLET fails closed");
  const rEntry = await worker.fetch(new Request("https://keys.example/entry"), {
    RPC_URL: "https://rpc.example", BAV_ADDRESS: registry,
    DB: db, MEDIA: kv, SESSION_SECRET: "s", SERVER_KEY_JSON: serverKeyJson,
    ENTRY_TRACK_ID: "7", ENTRY_CREATOR_WALLET: artist.address });
  const entryJson = await rEntry.json();
  ok("fetch GET /entry 200 + configured",
    rEntry.status === 200 && entryJson.configured === true &&
    entryJson.entryTrackId === 7);
}

// ---- R2 multipart part sizing: non-trailing parts equal (10048) ----
{
  const P = STREAM_PIECE_PLAIN_BYTES;
  const sizes = (plain) => Array.from(
    { length: streamTotalPieces(plain) },
    (_, i) => streamPieceWireBytes(plain, streamTotalPieces(plain), i));
  for (const plain of [1, P - 64, P - 63, P, 2 * P - 64, 2 * P - 63,
      3 * P, 319 * P + 12345, 2_000_000_000]) {
    const s = sizes(plain);
    ok(`part sizing plain=${plain} pieces=${s.length} non-trailing equal`,
      s.slice(0, -1).every(x => x === P + 16) &&
      s.reduce((a, b) => a + b, 0) === 64 + plain + 16 * s.length &&
      Array.from({ length: s.length },
        (_, i) => streamPiecePlainBytes(plain, i))
        .reduce((a, b) => a + b, 0) === plain);
  }
  const s320 = sizes(319 * P + 12345);
  ok("320-piece upload: parts 1-319 identical, trailing short",
    s320.length === 320 && s320[0] === P + 16 && s320[318] === P + 16 &&
    s320[319] === 12409 + 16);
}

// ---- Streaming v2 + R2 multipart double-back + legacy KV fallback ----
function mockR2() {
  const objs = new Map(), uploads = new Map();
  let seq = 0;
  return {
    objs, uploads,
    async delete(k) { objs.delete(k); }, uploads,
    async delete(k) { objs.delete(k); },
    async put(k, v) {
      objs.set(k, typeof v === "string" ? Buffer.from(v) : Buffer.from(v));
    },
    async get(k, opts) {
      const v = objs.get(k);
      if (!v) return null;
      const body = opts?.range
        ? v.subarray(opts.range.offset, opts.range.offset + opts.range.length)
        : v;
      return { size: v.length, body: new Response(body).body,
        async text() { return body.toString(); },
        async arrayBuffer() {
          return body.buffer.slice(body.byteOffset, body.byteOffset + body.length);
        } };
    },
    async head(k) {
      const v = objs.get(k);
      return v ? { size: v.length } : null;
    },
    async createMultipartUpload(k) {
      const uploadId = "up-" + (++seq);
      uploads.set(uploadId, { key: k, parts: new Map() });
      return { uploadId, key: k };
    },
    resumeMultipartUpload(k, uploadId) {
      const up = uploads.get(uploadId);
      assert(up && up.key === k, "multipart resume key/id");
      return {
        async uploadPart(partNumber, bytes) {
          const buf = Buffer.from(bytes);
          up.parts.set(partNumber, buf);
          return { partNumber, etag: "etag-" + partNumber + "-" + buf.length };
        },
        async complete(parts) {
          const ordered = [...parts].sort((a, b) => a.partNumber - b.partNumber);
          // Real R2: non-trailing parts must all have the same length
          // (and be >= 5 MiB) — error 10048 otherwise. The old mock
          // skipped this, which is how the header-inflated part 1
          // shipped and failed only on a real 320-piece upload.
          const sizes = ordered.map(x => up.parts.get(x.partNumber).length);
          for (let i = 0; i < sizes.length - 1; i++)
            assert(sizes[i] === sizes[0] && sizes[i] >= 5 * 1024 * 1024,
              "completeMultipartUpload: All non-trailing parts must " +
              "have the same length. (10048)");
          objs.set(k, Buffer.concat(ordered.map(x => up.parts.get(x.partNumber))));
          uploads.delete(uploadId);
          return { key: k };
        },
        async abort() { uploads.delete(uploadId); }
      };
    }
  };
}
{
  const r2 = mockR2();
  const db2 = mockDb();
  const legacyKv = mockKv();
  // Legacy cover/ciphertext already in KV must stay readable with R2 on.
  const routes2 = createRoutes({
    bav, registry, db: db2, media: r2AsKv(r2), legacyMedia: legacyKv, r2,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    maxUploadBytes: 2_000_000_000
  });
  // Plaintext just over one piece -> 2 pieces, deterministic pattern.
  const plain = Buffer.alloc(STREAM_PIECE_PLAIN_BYTES + 12345);
  for (let i = 0; i < plain.length; i += 4096) plain[i] = i / 4096 % 251;
  const v2Hash = sha256Hex(new Uint8Array(plain));
  const totalPieces = 2;
  const sess = await routes2.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: v2Hash,
    master: { plainBytes: plain.length, totalPieces }
  }));
  ok("v2 session opens with one signature, R2 multipart",
    sess.json.master.storage === "r2-multipart" &&
    !!sess.json.master.sessionToken && sess.json.piecePlainBytes === STREAM_PIECE_PLAIN_BYTES);
    // Stale-session regression: slow MetaMask approval (4 min) still opens;
    // 6 min is stale; fresh re-sign after stale succeeds (app retry path).
    const signedAt = async (ts) => {
      const message = `BAV|upload|0|${ts}|nonce-${++nonce}`;
      return { wallet: artist.address, message,
        signature: await artist.signMessage(message), trackId: 0,
        contentHash: v2Hash, master: { plainBytes: plain.length, totalPieces } };
    };
    const slow = await routes2.uploadSession(await signedAt(Date.now() - 240_000));
    ok("4-minute-old signature opens session (slow approval/clock skew)",
      !!slow.json.master.sessionToken);
    await rejects("6-minute-old signature is stale", async () =>
      routes2.uploadSession(await signedAt(Date.now() - 360_000)), /stale request/);
    const fresh = await routes2.uploadSession(await signedAt(Date.now()));
    ok("fresh re-sign after stale opens session", !!fresh.json.master.sessionToken);
  await rejects("v2 session over 2 GB cap refused", async () =>
    routes2.uploadSession(await signed(artist, "upload", 0, {
      trackId: 0, contentHash: v2Hash,
      master: { plainBytes: 2_000_000_001, totalPieces: 382 }
    })), /over 2000 MB/);
  // Encrypt pieces exactly as the app does.
  const trackKey = crypto.randomBytes(32);
  const baseIv = crypto.randomBytes(12);
  const header = Buffer.alloc(64);
  header.set([0x42, 0x4f, 0x4c, 0x54, 2, 1, 0, 64], 0);
  baseIv.copy(header, 8);
  header.writeUInt32BE(STREAM_PIECE_PLAIN_BYTES, 20);
  header.writeUInt32BE(totalPieces, 24);
  header.writeBigUInt64BE(BigInt(plain.length), 28);
  ok("v2 header parses", parseBoltencV2Header(new Uint8Array(header))?.plainBytes === plain.length);
  const cipherHash = crypto.createHash("sha256").update(header);
  const parts = [], bakParts = [];
  for (let i = 0; i < totalPieces; i++) {
    const start = i === 0 ? 0
      : (STREAM_PIECE_PLAIN_BYTES - 64) + (i - 1) * STREAM_PIECE_PLAIN_BYTES;
    const slice = plain.subarray(start,
      start + streamPiecePlainBytes(plain.length, i));
    const nonce = Buffer.from(baseIv);
    nonce.writeUInt32BE((nonce.readUInt32BE(8) ^ i) >>> 0, 8);
    const aad = Buffer.alloc(73);
    header.copy(aad, 0); aad.writeUInt32BE(i, 64);
    aad.writeUInt32BE(totalPieces, 68); aad[72] = i === totalPieces - 1 ? 1 : 0;
    const cipher = crypto.createCipheriv("aes-256-gcm", trackKey, nonce);
    cipher.setAAD(aad);
    const body = Buffer.concat([cipher.update(slice), cipher.final(),
      cipher.getAuthTag()]);
    cipherHash.update(body);
    const wire = i === 0 ? Buffer.concat([header, body]) : body;
    const out = await routes2.uploadChunk({
      wallet: artist.address, contentHash: v2Hash, role: "master",
      index: i, total: totalPieces,
      uploadSession: sess.json.master.sessionToken
    }, wire.buffer.slice(wire.byteOffset, wire.byteOffset + wire.length));
    parts.push({ partNumber: i + 1, etag: out.json.etag });
    bakParts.push({ partNumber: i + 1, etag: out.json.bakEtag });
  }
  ok("v2 pieces accepted under session token, etags returned",
    parts.every(x => x.etag) && bakParts.every(x => x.etag));
  await rejects("v2 piece with bad session refused", () =>
    routes2.uploadChunk({ wallet: artist.address, contentHash: v2Hash,
      role: "master", index: 0, total: totalPieces,
      uploadSession: "bad.token" }, new ArrayBuffer(10)), /bad session/);
  // Forced partial commit: a previous final call completed ONLY the
  // primary object, then the response was lost. The retry must complete
  // only the .bak — re-completing the primary errors on its dead
  // multipart and would wedge every retry.
  {
    const state = JSON.parse(r2.objs.get(
      `upload-state/${v2Hash}.master.json`).toString());
    await r2.resumeMultipartUpload(`${v2Hash}.boltenc`, state.uploadId)
      .complete(parts);
  }
  const wrapped = await wrapTrackKey(new Uint8Array(serverPublicKey),
    new Uint8Array(trackKey), v2Hash, false);
  const fin = await routes2.upload({
    wallet: artist.address, trackId: 0, contentHash: v2Hash,
    uploadSession: sess.json.master.sessionToken,
    chunked: { version: 2, total: totalPieces, parts, bakParts },
    wrappedKey: Buffer.from(wrapped).toString("base64"),
    keyHash: sha256Hex(new Uint8Array(trackKey)),
    ciphertextHash: "0x" + cipherHash.digest("hex")
  });
  const objName = `${v2Hash}.boltenc`;
  ok("v2 final commits R2 object + .bak double-back + manifests",
    fin.json.mediaURI === `https://keys.example/media/${objName}` &&
    r2.objs.get(objName).length === 64 + plain.length + 32 &&
    r2.objs.get(`${objName}.bak`).equals(r2.objs.get(objName)) &&
    r2.objs.has(`${objName}#manifest`) && r2.objs.has(`${objName}.bak#manifest`) &&
    db2.records.has(v2Hash));
  const served = await routes2.media(objName);
  const servedBytes = await readStream(served.stream);
  ok("v2 media streams exact container bytes",
    servedBytes.equals(r2.objs.get(objName)) && served.bytes === servedBytes.length);
  // Decrypt streamed container piece by piece (player algorithm).
  {
    const hdr = servedBytes.subarray(0, 64);
    const out = [];
    let off = 64;
    for (let i = 0; i < totalPieces; i++) {
      const plainLen = streamPiecePlainBytes(plain.length, i);
      const body = servedBytes.subarray(off, off + plainLen + 16);
      off += plainLen + 16;
      const nonce = Buffer.from(hdr.subarray(8, 20));
      nonce.writeUInt32BE((nonce.readUInt32BE(8) ^ i) >>> 0, 8);
      const aad = Buffer.alloc(73);
      hdr.copy(aad, 0); aad.writeUInt32BE(i, 64);
      aad.writeUInt32BE(totalPieces, 68); aad[72] = i === totalPieces - 1 ? 1 : 0;
      const decipher = crypto.createDecipheriv("aes-256-gcm", trackKey, nonce);
      decipher.setAAD(aad);
      decipher.setAuthTag(body.subarray(body.length - 16));
      out.push(Buffer.concat([decipher.update(body.subarray(0, body.length - 16)),
        decipher.final()]));
    }
    ok("v2 per-piece decrypt round-trips plaintext + hash",
      Buffer.concat(out).equals(plain) &&
      sha256Hex(new Uint8Array(Buffer.concat(out))) === v2Hash);
  }
  // Re-session same master: alreadyStored, no new multipart, key kept.
  const sess2 = await routes2.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: v2Hash,
    master: { plainBytes: plain.length, totalPieces }
  }));
  ok("v2 re-upload session alreadyStored (key never rotates)",
    sess2.json.master.alreadyStored === true);
}


// ---- Upload resume: same multipart + etags, orphan abort, RPC fallback ----
{
  const r2 = mockR2(), db3 = mockDb();
  const routes3 = createRoutes({
    bav, registry, db: db3, media: r2AsKv(r2), legacyMedia: mockKv(), r2,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    maxUploadBytes: 2_000_000_000
  });
  const plain = Buffer.alloc(STREAM_PIECE_PLAIN_BYTES + 999, 7);
  const hash = sha256Hex(new Uint8Array(plain));
  const open = async () => routes3.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: hash,
    master: { plainBytes: plain.length, totalPieces: 2 } }));
  const s1 = await open();
  const uploadsAfterFirst = r2.uploads.size;
  // Store piece 1, then simulate the dropped-fetch stop.
  const header = Buffer.alloc(64);
  header.set([0x42, 0x4f, 0x4c, 0x54, 2, 1, 0, 64], 0);
  header.writeUInt32BE(STREAM_PIECE_PLAIN_BYTES, 20);
  header.writeUInt32BE(2, 24);
  header.writeBigUInt64BE(BigInt(plain.length), 28);
  const wire0 = Buffer.concat([header,
    Buffer.alloc(STREAM_PIECE_PLAIN_BYTES - 64 + 16, 3)]);
  const piece1 = await routes3.uploadChunk({
    wallet: artist.address, contentHash: hash, role: "master",
    index: 0, total: 2, uploadSession: s1.json.master.sessionToken
  }, wire0.buffer.slice(wire0.byteOffset, wire0.byteOffset + wire0.length));
  // Retry opens a new session: must reuse multipart uploads + etags.
  const s2 = await open();
  ok("resume session reuses same multipart uploads (no orphans)",
    s2.json.master.resumed === true && r2.uploads.size === uploadsAfterFirst);
  ok("resume session returns stored piece etags",
    s2.json.master.storedParts.length === 1 &&
    s2.json.master.storedParts[0].partNumber === 1 &&
    s2.json.master.storedParts[0].etag === piece1.json.etag &&
    s2.json.master.storedParts[0].bakEtag === piece1.json.bakEtag);
  // Stale state (different size) aborts the orphaned multipart uploads.
  const s3 = await routes3.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: hash,
    master: { plainBytes: 12345, totalPieces: 1 } }));
  ok("mismatched retry aborts orphan multipart, opens fresh",
    s3.json.master.resumed === false && r2.uploads.size === 2);
  ok("resume sessionId stable on reuse, changes on replacement",
    s1.json.master.sessionId === s2.json.master.sessionId &&
    s3.json.master.sessionId !== s1.json.master.sessionId &&
    s2.json.master.uploadId === s1.json.master.uploadId);
  await rejects("old multipart token rejected after session replacement",
    () => routes3.uploadChunk({ wallet: artist.address, contentHash: hash,
      role: "master", index: 0, total: 2,
      uploadSession: s1.json.master.sessionToken },
      wire0.buffer.slice(wire0.byteOffset, wire0.byteOffset + wire0.length)),
    /stale multipart session/);
  await rejects("resume token wrong wallet rejected",
    () => routes3.uploadChunk({ wallet: fan.address, contentHash: hash,
      role: "master", index: 0, total: 2,
      uploadSession: s3.json.master.sessionToken },
      wire0.buffer.slice(wire0.byteOffset, wire0.byteOffset + wire0.length)),
    /bad upload session/);
  // Duplicate-tab race: two tabs upload DIFFERENT pieces concurrently
  // under one session; neither part record may erase the other, and a
  // reopened session must return both stored parts. Same-part duplicate
  // (identical bytes) is also safe.
  {
    const plain2 = Buffer.alloc(STREAM_PIECE_PLAIN_BYTES + 4242, 9);
    const hash2 = sha256Hex(new Uint8Array(plain2));
    const open2 = async () => routes3.uploadSession(await signed(artist, "upload", 0, {
      trackId: 0, contentHash: hash2,
      master: { plainBytes: plain2.length, totalPieces: 2 } }));
    const c1 = await open2();
    const hdr2 = Buffer.alloc(64);
    hdr2.set([0x42, 0x4f, 0x4c, 0x54, 2, 1, 0, 64], 0);
    hdr2.writeUInt32BE(STREAM_PIECE_PLAIN_BYTES, 20);
    hdr2.writeUInt32BE(2, 24);
    hdr2.writeBigUInt64BE(BigInt(plain2.length), 28);
    const w0 = Buffer.concat([hdr2,
      Buffer.alloc(STREAM_PIECE_PLAIN_BYTES - 64 + 16, 3)]);
    const w1 = Buffer.alloc(streamPieceWireBytes(plain2.length, 2, 1), 4);
    const chunk = (index, wire) => routes3.uploadChunk({
      wallet: artist.address, contentHash: hash2, role: "master",
      index, total: 2, uploadSession: c1.json.master.sessionToken
    }, wire.buffer.slice(wire.byteOffset, wire.byteOffset + wire.length));
    const [a, b] = await Promise.all([chunk(0, w0), chunk(1, w1)]);
    ok("concurrent duplicate-tab pieces both accepted",
      !!a.json.etag && !!b.json.etag && a.json.partNumber === 1 && b.json.partNumber === 2);
    const [d1, d2] = await Promise.all([chunk(1, w1), chunk(1, w1)]);
    ok("concurrent same-part duplicate is idempotent",
      d1.json.etag === b.json.etag && d2.json.etag === b.json.etag);
    const c2 = await open2();
    ok("resume after concurrent pieces returns BOTH stored parts (no lost update)",
      c2.json.master.resumed === true &&
      c2.json.master.storedParts.length === 2 &&
      c2.json.master.storedParts[0].etag === a.json.etag &&
      c2.json.master.storedParts[1].etag === b.json.etag &&
      c2.json.master.storedParts[0].bakEtag === a.json.bakEtag &&
      c2.json.master.storedParts[1].bakEtag === b.json.bakEtag);
  }
  // RPC fallback: first endpoint down, second answers.
  const profileResult = "0x" + "0".repeat(64 * 4 - 1) + "1";
  let rpcCalls = [];
  const chainRpc = createChain({
    rpcUrl: "https://down.example", rpcUrls: ["https://up.example"],
    registry, rpcRetryDelaysMs: [0],
    fetchFn: async (url) => {
      rpcCalls.push(url);
      if (url.includes("down")) throw new Error("fetch failed");
      return { ok: true, json: async () => ({ result: profileResult }) };
    }
  });
  const prof = await chainRpc.profiles(artist.address);
  ok("RPC fallback answers after primary failure",
    prof.exists === true && rpcCalls[0].includes("down") &&
    rpcCalls.some((u) => u.includes("up")));
  const deadRpc = createChain({
    rpcUrl: "https://down.example", registry, rpcRetryDelaysMs: [0],
    fetchFn: async () => ({ ok: false, json: async () => ({}) })
  });
  await rejects("all RPCs down still fails closed",
    () => deadRpc.profiles(artist.address), /rpc failed/);
}

// Fail-closed secrets.
assert.throws(() => createRoutes({ bav, registry, db, media: kv,
  sessionSecret: "x" }), /SERVER_KEY_JSON/);
passed++; console.log("ok - missing SERVER_KEY_JSON fails closed");

// Fetch handler smoke: /server-key + CORS preflight + 404.
const env = {
  RPC_URL: "https://rpc.example", BAV_ADDRESS: registry,
  DB: db, MEDIA: kv, SESSION_SECRET: "s", SERVER_KEY_JSON: serverKeyJson
};
const r1 = await worker.fetch(new Request("https://keys.example/server-key"), env);
ok("fetch /server-key 200 + shape", r1.status === 200 &&
  (await r1.json()).algorithm === nodeServer.WRAP_ALGORITHM);
const r2 = await worker.fetch(new Request("https://keys.example/play",
  { method: "OPTIONS" }), env);
ok("fetch OPTIONS 204 CORS", r2.status === 204 &&
  r2.headers.get("Access-Control-Allow-Origin") === "*");
const r3 = await worker.fetch(new Request("https://keys.example/nope",
  { method: "POST", body: "{}" }), env);
ok("fetch unknown route 404", r3.status === 404);

// Incident lever is explicit and separate from freeze/pause/delist.
{
  const src = await import("node:fs").then((fs) =>
    fs.readFileSync(new URL("../worker.mjs", import.meta.url), "utf8"));
  ok("incident key-release lever named, freeze never revokes paid copy",
    src.includes("KEY_RELEASE_INCIDENT_PAUSED") &&
    src.includes("pause/freeze/delist never revoke a paid copy") &&
    !src.includes("frozen track, or ownership check"));
}
console.log(`\n${passed} passed`);
