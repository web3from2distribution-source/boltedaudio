// Standalone key-server tests. NOT a Hardhat test:
//   npm install && node test/key-server-wots.test.mjs
// Chain reads are mocked with the REAL BoltedAudioValueRegistry shapes:
//   tracks(id)        -> {artist, mediaType, contentHash, description,
//                         imageURI, sampleURI, mediaURI, price, exists}
//   profiles(wallet)  -> {name, metadataURI, createdAt, exists}
//   getPlaybackData   -> {allowed, trackId, mediaType, contentHash,
//                         imageURI, mediaURI, description}
//   getSamplePlayback -> {unlocked, mediaType, contentHash, imageURI,
//                         sampleURI}
//   fileTrack / ownerOf / canPlay / tokenWotsPkHash / hasHeardSample
// The WOTS derivation/signing mirrors test/wots.test.js (w=16, Keccak-256,
// per-token pattern, BAV-UNLOCK-v1 challenge). The fixture runs the real
// flow: artist encrypts LOCALLY (client-side, as the app does) -> /upload
// ciphertext + wrapped key -> URIs "registered" in the mock chain ->
// owner /play, entitled /sample. The server never receives plaintext.
import assert from "node:assert";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { ethers } from "ethers";
import crypto from "node:crypto";
import {
  createRoutes, unlockChallenge, decryptBoltenc, encryptBoltenc, sha256Hex,
  wrapTrackKey, unwrapTrackKey, generateServerKeypair, parseServerKeypair,
  serializeServerKeypair, WRAP_ALGORITHM, WRAPPED_KEY_BYTES, ABI,
  canonicalPayloadHash, bavActionTypedData, eip712Digest
} from "../bav-key-server.mjs";
import { ml_kem768 } from "@noble/post-quantum/ml-kem.js";
import { x25519 } from "@noble/curves/ed25519.js";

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
const registry = "0x1111111111111111111111111111111111111111";
const artist = ethers.Wallet.createRandom();
const fan = ethers.Wallet.createRandom();       // owner of token 42
const buyer = ethers.Wallet.createRandom();     // ex-owner test: next owner
const stranger = ethers.Wallet.createRandom();  // never owned anything
const fanSeed = ethers.keccak256(ethers.toUtf8Bytes("fan-content-seed"));
const buyerSeed = ethers.keccak256(ethers.toUtf8Bytes("buyer-content-seed"));
const master = Buffer.from("PLAINTEXT MASTER AUDIO BYTES ".repeat(64));
const sampleClip = Buffer.from("PLAINTEXT SAMPLE CLIP ".repeat(16));
const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), "bav-key-test-"));

// Mutable mock chain state, real registry tuple shapes.
const chain = {
  track: null, // filled after upload, as createTrack would store it
  owner: fan.address,
  playable: true,
  anchored: makeLine(fanSeed, registry, fan.address, 42, 7).pkHash,
  profiles: new Set([artist.address, fan.address, buyer.address].map(a => a.toLowerCase())),
  heard: new Set() // `${trackId}:${wallet}` hasHeardSample records
};
const bav = {
  async tracks() { return chain.track; },
  async profiles(wallet) {
    const exists = chain.profiles.has(String(wallet).toLowerCase());
    return { name: exists ? "fan" : "", metadataURI: "", createdAt: exists ? 1n : 0n, exists };
  },
  async fileTrack(tokenId) { return Number(tokenId) === 42 ? 7n : 0n; },
  async ownerOf() { return chain.owner; },
  async canPlay(tokenId, wallet) {
    return chain.playable &&
      chain.owner.toLowerCase() === String(wallet).toLowerCase() &&
      chain.profiles.has(String(wallet).toLowerCase());
  },
  async tokenWotsPkHash() { return chain.anchored; },
  async hasHeardSample(trackId, wallet) {
    return chain.heard.has(`${trackId}:${String(wallet).toLowerCase()}`);
  },
  async getPlaybackData(tokenId, wallet) {
    const allowed = await bav.canPlay(tokenId, wallet);
    const t = chain.track;
    return { allowed, trackId: 7n, mediaType: t.mediaType, contentHash: t.contentHash,
             imageURI: t.imageURI, mediaURI: allowed ? t.mediaURI : "",
             description: t.description };
  },
  async getSamplePlayback(trackId, wallet) {
    const t = chain.track;
    const unlocked = chain.heard.has(`${trackId}:${String(wallet).toLowerCase()}`) ||
      t.artist.toLowerCase() === String(wallet).toLowerCase();
    return { unlocked, mediaType: t.mediaType, contentHash: t.contentHash,
             imageURI: t.imageURI, sampleURI: unlocked ? t.sampleURI : "" };
  }
};
let pinCount = 0;
const routes = createRoutes({
  bav, registry, dataDir,
  pinataGateway: "https://gw.example",
  sessionSecret: "test-session-secret",
  pinFn: async () => `bafyTEST${++pinCount}` // mock Pinata: returns a CID
});

// Client-side encryption exactly as app/index.html does it: per-track
// AES-256-GCM key, .boltenc container, track key hybrid-wrapped
// (ML-KEM-768 + X25519, wrap v2) to the server public key, label
// BAV-KEY-WRAP-v2|<contentHash>|<role>.
const serverPublicKey = Buffer.from(routes.serverKey().json.publicKey, "base64");
function clientEncrypt(plaintext, contentHash, role) {
  const key = crypto.randomBytes(32);
  const cipher = encryptBoltenc(plaintext, key);
  return {
    ciphertext: cipher.toString("base64"),
    wrappedKey: wrapTrackKey(serverPublicKey, key, contentHash,
      role === "sample").toString("base64"),
    keyHash: sha256Hex(key),
    ciphertextHash: sha256Hex(cipher)
  };
}
const masterHash = sha256Hex(master);
const sampleHash = sha256Hex(sampleClip);
const masterPart = () => clientEncrypt(master, masterHash, "master");
const samplePart = () => ({ sampleHash, ...clientEncrypt(sampleClip, masterHash, "sample") });

let nonce = 0;
// Ruling 26A: EIP-712 only, same body shape as the Worker.
async function signed(wallet, action, id, extra = {}) {
  const body = { wallet: wallet.address, ...extra };
  const typed = { action, id: String(id),
    payloadHash: canonicalPayloadHash(body), timestamp: Date.now(),
    nonce: `nonce-${String(++nonce).padStart(6, "0")}` };
  const td = bavActionTypedData({ registry, wallet: wallet.address, ...typed });
  assert.equal(eip712Digest({ registry, wallet: wallet.address, ...typed }),
    ethers.TypedDataEncoder.hash(td.domain, td.types, td.message));
  return { ...body, typed,
    signature: await wallet.signTypedData(td.domain, td.types, td.message) };
}
// /upload commits sign uploadCommit/0 (cover-only would be
// upload/<trackId>); play/sample unchanged.
const playBody = (wallet, wots) => signed(wallet, "play", 42, { tokenId: 42, wots });
const sampleBody = (wallet) => signed(wallet, "sample", 7, { trackId: 7 });
const fanLine = () => makeLine(fanSeed, registry, fan.address, 42, 7);

let passed = 0;
async function ok(name, fn) { await fn(); passed++; console.log("  ok -", name); }
async function rejects(name, fn, pattern) {
  await assert.rejects(fn, pattern, name);
  passed++; console.log("  ok -", name);
}

// --- ABI sanity: real shapes, no invented fields ---
await ok("ABI uses real registry shapes (mediaURI/sampleURI, no cid/setContentCid)", async () => {
  const all = ABI.join("\n");
  assert.match(all, /string sampleURI,string mediaURI/);
  assert.match(all, /getPlaybackData\(uint256,address\) view returns \(bool allowed/);
  assert.match(all, /hasHeardSample\(uint256,address\)/);
  assert.match(all, /profiles\(address\)/);
  assert.doesNotMatch(all, /\bcid\b|setContentCid|SampleHeard/);
});

// --- upload flow: artist encrypts locally, server stores ciphertext ---
let uploaded;
await ok("GET /server-key serves ML-KEM-768+X25519 hybrid wrapping key + fingerprint", async () => {
  const info = routes.serverKey().json;
  assert.equal(info.algorithm, WRAP_ALGORITHM);
  assert.equal(Buffer.from(info.publicKey, "base64").length, 1216);
  assert.equal(info.fingerprint,
    sha256Hex(Buffer.from(info.publicKey, "base64")));
});

await ok("hybrid wrap round-trips; wrong label and tampering fail; RSA-sized wrap rejected", async () => {
  const kp = generateServerKeypair();
  const trackKey = crypto.randomBytes(32);
  const wrapped = wrapTrackKey(kp.publicKey, trackKey, masterHash, false);
  assert.equal(wrapped.length, WRAPPED_KEY_BYTES);
  assert.equal(wrapped[0], 2);
  assert.ok(unwrapTrackKey(kp, wrapped, masterHash, false).equals(trackKey));
  assert.throws(() => unwrapTrackKey(kp, wrapped, sampleHash, false));
  assert.throws(() => unwrapTrackKey(kp, wrapped, masterHash, true));
  const tampered = Buffer.from(wrapped); tampered[100] ^= 1;
  assert.throws(() => unwrapTrackKey(kp, tampered, masterHash, false));
  // Serialized server keypair reloads to the same public key and unwraps.
  const kp2 = parseServerKeypair(serializeServerKeypair(kp));
  assert.ok(kp2.publicKey.equals(kp.publicKey));
  assert.ok(unwrapTrackKey(kp2, wrapped, masterHash, false).equals(trackKey));
  // Legacy RSA-era key material is refused, not silently accepted.
  assert.throws(() => parseServerKeypair(JSON.stringify({ version: 1 })), /not a v2/);
});

await ok("app hybridWrapTrackKey code path interops with server unwrap", async () => {
  // Extract the exact function from app/index.html and run it with the
  // same pinned noble libraries the app loads from CDN, so the browser
  // encapsulate path is proven against the server decapsulate path.
  const html = fs.readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
  const start = html.indexOf("async function hybridWrapTrackKey");
  const end = html.indexOf("/* Streaming v2:", start);
  assert.ok(start > 0 && end > start, "hybridWrapTrackKey not found in app");
  const src = html.slice(start, end)
    .replace("const { ml_kem768, x25519 } = await loadWrapLibs();", "");
  const hybridWrapTrackKey = new Function("ml_kem768", "x25519",
    `${src}; return hybridWrapTrackKey;`)(ml_kem768, x25519);
  const kp = generateServerKeypair();
  const trackKey = crypto.randomBytes(32);
  const wrapped = await hybridWrapTrackKey(
    new Uint8Array(kp.publicKey), new Uint8Array(trackKey), masterHash, "master");
  assert.equal(wrapped.length, WRAPPED_KEY_BYTES);
  assert.ok(unwrapTrackKey(kp, Buffer.from(wrapped), masterHash, false).equals(trackKey));
});

await rejects("plaintext master upload rejected outright",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, plaintext: master.toString("base64")
  })), /plaintext uploads are rejected/);

await rejects("plaintext sample upload rejected outright",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    sample: sampleClip.toString("base64")
  })), /plaintext uploads are rejected/);

await rejects("non-container ciphertext rejected",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    ciphertext: Buffer.from("not a boltenc container at all.....").toString("base64")
  })), /not a .boltenc v1 container/);

await rejects("ciphertextHash mismatch rejected",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    ciphertextHash: sha256Hex(Buffer.from("other"))
  })), /ciphertextHash does not match/);

await rejects("unwrapped/raw track key rejected (wrappedKey wrong size)",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    wrappedKey: crypto.randomBytes(32).toString("base64")
  })), /wrappedKey must be/);

await rejects("garbage wrapped key (right size, wrong wrap) rejected at upload",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    wrappedKey: (() => { const g = crypto.randomBytes(WRAPPED_KEY_BYTES); g[0] = 2; return g.toString("base64"); })()
  })), /does not unwrap|does not match keyHash/);

await rejects("legacy RSA-sized wrapped key rejected at upload (no RSA compat)",
  async () => routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    wrappedKey: crypto.randomBytes(384).toString("base64")
  })), /hybrid-wrapped|RSA wraps are rejected/);

await rejects("wrapped key for a different track rejected at upload (label binding)",
  async () => {
    const otherHash = sha256Hex(Buffer.from("other master"));
    return routes.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 0, contentHash: masterHash,
      ...clientEncrypt(master, otherHash, "master")
    }));
  }, /does not unwrap|does not match keyHash/);

await ok("artist upload (pre-registration) of ciphertext returns contentHash + URIs", async () => {
  const out = await routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart(),
    sample: samplePart()
  }));
  uploaded = out.json;
  assert.equal(uploaded.contentHash, sha256Hex(master)); // SHA-256 of PLAINTEXT
  assert.match(uploaded.mediaURI, /^ipfs:\/\/bafyTEST\d+\?filename=0x[0-9a-f]{64}\.boltenc$/);
  assert.match(uploaded.sampleURI, /\.sample\.boltenc$/);
  assert.equal(uploaded.alreadyStored, false);
  // Stored ciphertext is a .boltenc container, not the plaintext.
  const cipher = fs.readFileSync(`${dataDir}/media/${uploaded.contentHash}.boltenc`);
  assert.equal(cipher.toString("ascii", 0, 4), "BOLT");
  assert.ok(!cipher.includes(master.subarray(0, 32)));
  // "Register" exactly what createTrack would store.
  chain.track = {
    artist: artist.address, mediaType: 0, contentHash: uploaded.contentHash,
    description: "test track", imageURI: "", sampleURI: uploaded.sampleURI,
    mediaURI: uploaded.mediaURI, price: 1000000n, exists: true
  };
});

await ok("re-upload by same artist returns existing record, key not rotated", async () => {
  const keyBefore = fs.readFileSync(`${dataDir}/keys/${uploaded.contentHash}.wrapped.key`, "utf8");
  // Even a fresh client encryption (new key/container) must not rotate.
  const out = await routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 7, contentHash: masterHash, ...masterPart()
  }));
  assert.equal(out.json.alreadyStored, true);
  assert.equal(out.json.mediaURI, uploaded.mediaURI);
  assert.equal(fs.readFileSync(`${dataDir}/keys/${uploaded.contentHash}.wrapped.key`, "utf8"), keyBefore);
  assert.ok(!fs.existsSync(`${dataDir}/keys/${uploaded.contentHash}.key`),
    "no raw track key stored");
});

await rejects("upload claiming different contentHash for existing track rejected",
  async () => {
    const other = Buffer.from("swapped master");
    const otherHash = sha256Hex(other);
    return routes.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 7, contentHash: otherHash,
      ...clientEncrypt(other, otherHash, "master")
    }));
  }, /does not match on-chain contentHash/);

await rejects("upload by non-artist for existing track rejected",
  async () => routes.upload(await signed(stranger, "uploadCommit", 0, {
    trackId: 7, contentHash: masterHash, ...masterPart()
  })), /no on-chain profile|not this track's artist/);

await rejects("same master uploaded by a different artist rejected",
  async () => routes.upload(await signed(fan, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ...masterPart()
  })), /upload rejected/);

// --- /play alignment gate ---
await ok("valid owner + WOTS line + canPlay: stream session only, server decrypts + watermarks (ruling 13)", async () => {
  const out = await routes.play(await playBody(fan, fanLine()));
  assert.equal(out.json.key, undefined);
  assert.equal(out.json.stream, true);
  assert.equal(out.json.watermark, true);
  assert.equal(out.json.contentHash, uploaded.contentHash);
  assert.equal(out.json.format, "boltenc-v1");
  assert.ok(out.json.sessionToken && out.json.expiresInSeconds === 600);
  const streamed = await routes.stream({ sessionToken: out.json.sessionToken });
  assert.deepEqual(streamed.raw.subarray(0, master.length), master);
  assert.equal(streamed.raw.length, master.length + 128);
  assert.ok(streamed.raw.includes(Buffer.from("BAVWM1:")));
  assert.equal(streamed.headers["X-BAV-Watermark"], "session");
  const out2 = await routes.play(await playBody(fan, fanLine()));
  const streamed2 = await routes.stream({ sessionToken: out2.json.sessionToken });
  assert.notDeepEqual(streamed2.raw, streamed.raw); // per-session watermark
  await assert.rejects(
    () => routes.stream({ sessionToken: out.json.sessionToken.slice(0, -2) + "xx" }),
    /bad session/);
  const s = await routes.session({ sessionToken: out.json.sessionToken });
  assert.equal(s.json.valid, true);
  assert.equal(s.json.scope, "play");
});

await rejects("copycat track registration cannot obtain stream (artist binding)",
  async () => {
    const realArtist = chain.track.artist;
    chain.track.artist = stranger.address; // copycat re-registers same URI/hash
    try { return await routes.play(await playBody(fan, fanLine())); }
    finally { chain.track.artist = realArtist; }
  }, /unlock alignment failed/);

await rejects("missing WOTS line rejected (ECDSA-only request)",
  async () => routes.play(await playBody(fan, undefined)), /unlock alignment failed/);

await rejects("wrong-token WOTS signature rejected",
  async () => routes.play(await playBody(fan, makeLine(fanSeed, registry, fan.address, 43, 7))),
  /unlock alignment failed/);

await rejects("line derived for another wallet rejected",
  async () => routes.play(await playBody(fan, makeLine(fanSeed, registry, stranger.address, 42, 7))),
  /unlock alignment failed/);

await rejects("non-owner rejected even presenting the owner's line",
  async () => routes.play(await playBody(stranger, fanLine())), /unlock alignment failed/);

await ok("zero anchored pattern hard-fails (unanchored / cleared on transfer)", async () => {
  const saved = chain.anchored;
  chain.anchored = ethers.ZeroHash;
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  chain.anchored = saved;
});

await ok("canPlay false rejected (frozen / paused / no profile)", async () => {
  chain.playable = false;
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  chain.playable = true;
});

await ok("ex-owner rejected after transfer; new owner with own line plays", async () => {
  chain.owner = buyer.address;
  chain.anchored = makeLine(buyerSeed, registry, buyer.address, 42, 7).pkHash;
  // Ex-owner's copied .bolt line + fresh signature: nothing.
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  const out = await routes.play(await playBody(
    buyer, makeLine(buyerSeed, registry, buyer.address, 42, 7)));
  assert.equal(out.json.stream, true);
  assert.equal(out.json.key, undefined);
  chain.owner = fan.address;
  chain.anchored = fanLine().pkHash;
});

await ok("artist mediaURI swap after sales rejected (URI binding)", async () => {
  const saved = chain.track.mediaURI;
  chain.track.mediaURI = "ipfs://bafySWAPPED?filename=evil.boltenc";
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  chain.track.mediaURI = saved;
});

await ok("tampered wrapped key issues no stream (unwrap/keyHash binding)", async () => {
  const p = `${dataDir}/keys/${uploaded.contentHash}.wrapped.key`;
  const wrapped = fs.readFileSync(p, "utf8");
  const bad = Buffer.from(wrapped, "base64"); bad[10] ^= 0xff;
  fs.writeFileSync(p, bad.toString("base64"));
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  fs.writeFileSync(p, wrapped);
});

await ok("hash mismatch rejected: tampered stored ciphertext releases nothing", async () => {
  const p = `${dataDir}/media/${uploaded.contentHash}.boltenc`;
  const cipher = fs.readFileSync(p);
  const tampered = Buffer.from(cipher);
  tampered[30] ^= 0xff;
  fs.writeFileSync(p, tampered);
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  fs.writeFileSync(p, cipher);
});

await ok("hash mismatch rejected: on-chain contentHash with no stored record", async () => {
  const saved = chain.track.contentHash;
  chain.track.contentHash = sha256Hex(Buffer.from("some other master"));
  await assert.rejects(async () => routes.play(await playBody(fan, fanLine())),
    /unlock alignment failed/);
  chain.track.contentHash = saved;
});

await ok("replayed wallet signature rejected", async () => {
  const body = await playBody(fan, fanLine());
  await routes.play(body);
  await assert.rejects(() => routes.play(body), /replayed/);
});

await rejects("legacy BAV plain signature rejected (26A)", async () => {
  const message = `BAV|play|42|${Date.now()}|nonce-legacy1`;
  return routes.play({ wallet: fan.address, tokenId: 42,
    wots: fanLine(), message,
    signature: await fan.signMessage(message) });
}, /bad message/);

await rejects("legacy BAV2 plain signature rejected (26A)", async () => {
  const body = { wallet: fan.address, tokenId: 42, wots: fanLine() };
  const message = `BAV2|137|${registry}|${fan.address}|play|42|` +
    `${canonicalPayloadHash(body)}|${Date.now()}|nonce-v20001`;
  return routes.play({ ...body, message,
    signature: await fan.signMessage(message) });
}, /bad message/);

await rejects("EIP-712 tampered payload rejected (26A)", async () => {
  const body = await playBody(fan, fanLine());
  return routes.play({ ...body, tokenId: 43 });
}, /bad message/);

// --- /sample entitlement gate ---
await rejects("sample without on-chain entitlement rejected",
  async () => routes.sample(await sampleBody(fan)), /sample alignment failed/);

await rejects("sample without profile rejected even if entitled",
  async () => {
    chain.heard.add(`7:${stranger.address.toLowerCase()}`);
    try { return await routes.sample(await sampleBody(stranger)); }
    finally { chain.heard.delete(`7:${stranger.address.toLowerCase()}`); }
  }, /sample alignment failed/);

await ok("sample with hasHeardSample entitlement: stream session, no key (ruling 13)", async () => {
  chain.heard.add(`7:${fan.address.toLowerCase()}`); // hearSample paid once
  const out = await routes.sample(await sampleBody(fan));
  assert.equal(out.json.format, "boltenc-v1");
  assert.equal(out.json.sampleHash, sampleHash);
  assert.equal(out.json.key, undefined);
  assert.equal(out.json.stream, true);
  const streamed = await routes.stream({ sessionToken: out.json.sessionToken });
  assert.deepEqual(streamed.raw.subarray(0, sampleClip.length), sampleClip);
  assert.ok(streamed.raw.includes(Buffer.from("BAVWM1:")));
  // Once entitled, always entitled: repeat listen still streams,
  // with a fresh per-session watermark.
  const again = await routes.sample(await sampleBody(fan));
  const streamed2 = await routes.stream({ sessionToken: again.json.sessionToken });
  assert.notDeepEqual(streamed2.raw, streamed.raw);
});

await ok("artist hears own sample without payment record", async () => {
  const out = await routes.sample(await sampleBody(artist));
  assert.equal(out.json.stream, true);
  assert.equal(out.json.key, undefined);
});

await ok("tampered session token rejected", async () => {
  const out = await routes.play(await playBody(fan, fanLine()));
  const bad = out.json.sessionToken.slice(0, -2) + "xx";
  await assert.rejects(() => routes.session({ sessionToken: bad }), /bad session/);
});

await ok("public ciphertext route serves .boltenc, rejects traversal", async () => {
  const out = routes.media(`${uploaded.contentHash}.boltenc`);
  assert.equal(out.raw.toString("ascii", 0, 4), "BOLT");
  assert.throws(() => routes.media("../keys/x.key"), /not found/);
  assert.throws(() => routes.media("0x1234.boltenc"), /not found/);
});

fs.rmSync(dataDir, { recursive: true, force: true });
console.log(`\nkey-server alignment + client-side encryption: ${passed}/${passed} passed`);
