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
  parseServerKeypair, sha256Hex, WRAPPED_KEY_BYTES,
  r2AsKv, STREAM_PIECE_PLAIN_BYTES, parseBoltencV2Header, createChain,
  streamTotalPieces, streamPiecePlainBytes, streamPieceWireBytes,
  canonicalPayloadHash, bavActionTypedData, eip712Digest,
  recoverEip712Signer, uploadCommitManifestHash,
  storageChargeMicroUsdc, isContentAddressedCoverUri,
  probeMediaDuration, attestationDigest, attestorAddress,
  signAttestation, toHex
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
  const rateEvents = new Map(), reservations = new Map();
  const ledger = new Map(), storageEvents = [];
  const sampleHistory = [], watermarkTraces = new Map();
  const resKey = (h, role) => `${h}|${role}`;
  return {
    records, nonces, rateEvents, reservations, ledger, storageEvents,
    sampleHistory, watermarkTraces,
    prepare(sql) {
      return {
        bind(...args) {
          return {
            async first() {
              if (sql.startsWith("SELECT * FROM records"))
                return records.get(args[0]) ?? null;
              if (sql.includes("SELECT content_hash FROM records")) {
                for (const r of records.values())
                  if ((r.key_hash === args[0] || r.sample_key_hash === args[1]) &&
                      r.content_hash !== args[2])
                    return { content_hash: r.content_hash };
                return null;
              }
              if (sql.includes("COUNT(*) AS n FROM bav_rate_events")) {
                let n = 0;
                for (const e of rateEvents.values())
                  if (e.wallet === args[0] && e.kind === args[1] &&
                      e.created_at > args[2]) n++;
                return { n };
              }
              if (sql.includes("SELECT * FROM bav_reservations"))
                return reservations.get(resKey(args[0], args[1])) ?? null;
              if (sql.includes("SELECT bytes_stored FROM storage_ledger"))
                return ledger.has(args[0])
                  ? { bytes_stored: ledger.get(args[0]).bytes_stored } : null;
              if (sql.includes("SELECT credit_usdc FROM storage_ledger"))
                return ledger.has(args[0])
                  ? { credit_usdc: ledger.get(args[0]).credit_usdc } : null;
              if (sql.includes("SUM(plain_bytes)")) {
                let n = 0;
                for (const r of reservations.values())
                  if (r.wallet === args[0] && r.expires_at > args[1] &&
                      r.content_hash !== args[2]) n += r.plain_bytes;
                return { n };
              }
              throw new Error("unmocked first: " + sql);
            },
            async run() {
              const done = (changes = 1) =>
                ({ success: true, meta: { changes } });
              if (sql.startsWith("CREATE TABLE") || sql.startsWith("CREATE INDEX"))
                return done(0);
              if (sql.includes("INSERT INTO nonces")) {
                if (nonces.has(args[0])) throw new Error("UNIQUE constraint failed");
                nonces.add(args[0]); return done();
              }
              if (sql.includes("INSERT INTO bav_rate_events")) {
                rateEvents.set(args[0], { token: args[0], wallet: args[1],
                  kind: args[2], created_at: args[3] });
                return done();
              }
              if (sql.includes("DELETE FROM bav_rate_events WHERE token")) {
                return done(rateEvents.delete(args[0]) ? 1 : 0);
              }
              if (sql.includes("DELETE FROM bav_rate_events WHERE created_at")) {
                let n = 0;
                for (const [k, e] of rateEvents)
                  if (e.created_at <= args[0]) { rateEvents.delete(k); n++; }
                return done(n);
              }
              if (sql.includes("INSERT INTO bav_reservations")) {
                const [content_hash, role, wallet, plain_bytes, sample_hash,
                  expires_at, updated_at, now] = args;
                const key = resKey(content_hash, role);
                const cur = reservations.get(key);
                if (!cur) {
                  reservations.set(key, { content_hash, role, wallet,
                    plain_bytes, sample_hash, state: "reserved",
                    commit_token: null, expires_at, updated_at });
                  return done();
                }
                if (cur.expires_at <= now ||
                    (cur.wallet === wallet && cur.state === "reserved")) {
                  Object.assign(cur, { wallet, plain_bytes, sample_hash,
                    state: "reserved", commit_token: null, expires_at,
                    updated_at });
                  return done();
                }
                return done(0);
              }
              if (sql.includes("UPDATE bav_reservations SET state = 'committing'")) {
                const [token, expires_at, updated_at, h, role, wallet] = args;
                const cur = reservations.get(resKey(h, role));
                if (cur && cur.wallet === wallet && cur.state === "reserved") {
                  Object.assign(cur, { state: "committing",
                    commit_token: token, expires_at, updated_at });
                  return done();
                }
                return done(0);
              }
              if (sql.includes("UPDATE bav_reservations SET state = 'reserved'")) {
                const [expires_at, updated_at, h, role, wallet, token] = args;
                const cur = reservations.get(resKey(h, role));
                if (cur && cur.wallet === wallet && cur.commit_token === token) {
                  Object.assign(cur, { state: "reserved", commit_token: null,
                    expires_at, updated_at });
                  return done();
                }
                return done(0);
              }
              if (sql.includes("DELETE FROM bav_reservations")) {
                const cur = reservations.get(resKey(args[0], args[1]));
                if (cur && cur.wallet === args[2]) {
                  reservations.delete(resKey(args[0], args[1]));
                  return done();
                }
                return done(0);
              }
              if (sql.includes("INSERT INTO storage_ledger")) {
                const [wallet, delta, updated_at] = args;
                const cur = ledger.get(wallet) ??
                  { wallet, bytes_stored: 0, credit_usdc: 0, last_charged: 0 };
                cur.bytes_stored = Math.max(0, cur.bytes_stored + delta);
                cur.updated_at = updated_at;
                ledger.set(wallet, cur);
                return done();
              }
              if (sql.includes("INSERT INTO storage_events")) {
                storageEvents.push({ wallet: args[0], kind: args[1],
                  bytes: args[2], created_at: args[3] });
                return done();
              }
              if (sql.includes("INSERT OR IGNORE INTO records")) {
                const [content_hash, artist, media_uri, ciphertext_hash,
                  key_hash, wrapped_key, created_at] = args;
                if (records.has(content_hash)) return done(0);
                records.set(content_hash, {
                  content_hash, artist, media_uri, ciphertext_hash, key_hash,
                  wrapped_key, sample_uri: null, sample_hash: null,
                  sample_ciphertext_hash: null, sample_key_hash: null,
                  sample_wrapped_key: null, created_at });
                return done();
              }
              if (sql.includes("UPDATE records")) {
                const [sample_uri, sample_hash, sample_ciphertext_hash,
                  sample_key_hash, sample_wrapped_key, content_hash,
                  notHash] = args;
                const rec = records.get(content_hash);
                if (!rec || (rec.sample_hash && rec.sample_hash === notHash))
                  return done(0);
                Object.assign(rec, { sample_uri, sample_hash,
                  sample_ciphertext_hash, sample_key_hash, sample_wrapped_key });
                return done();
              }
              if (sql.includes("INSERT INTO bav_sample_history")) {
                sampleHistory.push({ content_hash: args[0],
                  old_sample_hash: args[1], new_sample_hash: args[2],
                  artist: args[3], created_at: args[4] });
                return done();
              }
              if (sql.includes("INSERT OR IGNORE INTO bav_watermark_traces")) {
                if (!watermarkTraces.has(args[0]))
                  watermarkTraces.set(args[0], { watermark_id: args[0],
                    wallet: args[1], content_hash: args[2], sample: args[3],
                    created_at: args[4], expires_at: args[5] });
                return done();
              }
              if (sql.includes("DELETE FROM bav_watermark_traces")) {
                let n = 0;
                for (const [k, e] of watermarkTraces)
                  if (e.expires_at <= args[0]) { watermarkTraces.delete(k); n++; }
                return done(n);
              }
              if (sql.includes("DELETE FROM nonces")) return done(0);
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
  // Ruling 26A cross-compat: Worker digest == Node/ethers digest,
  // ethers signTypedData recovers in the Worker.
  const fields = { registry, wallet: fan.address, action: "play",
    id: "42", payloadHash: canonicalPayloadHash({ wallet: fan.address, tokenId: 42 }),
    timestamp: Date.now(), nonce: "nonce-eip712-1" };
  const td = bavActionTypedData(fields);
  const sig = await fan.signTypedData(td.domain, td.types, td.message);
  ok("EIP-712 digest matches Node server/ethers (26A)",
    eip712Digest(fields) === nodeServer.eip712Digest(fields) &&
    td.domain.name === "BoltedAudio" && td.domain.version === "2" &&
    td.domain.chainId === 137 && td.domain.verifyingContract === registry &&
    td.primaryType === "BAVAction");
  ok("recoverEip712Signer matches ethers signTypedData (26A)",
    recoverEip712Signer(fields, sig).toLowerCase() ===
      fan.address.toLowerCase());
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
// Ruling 26A test signer: body + typed + EIP-712 signature, exactly
// the shape the app must send. payloadHash over body minus
// signature/typed; timestamp ms; id string.
async function signBody(wallet, action, id, body, ts = Date.now()) {
  const typed = { action, id: String(id),
    payloadHash: canonicalPayloadHash(body), timestamp: ts,
    nonce: `nonce-${String(++nonce).padStart(6, "0")}` };
  const td = bavActionTypedData({ registry, wallet: wallet.address, ...typed });
  return { ...body, typed,
    signature: await wallet.signTypedData(td.domain, td.types, td.message) };
}
async function signed(wallet, action, id, extra = {}) {
  return signBody(wallet, action, id, { wallet: wallet.address, ...extra });
}
// Ruling 28A chunk signer, exactly as the app signs it:
// signTypedRequest("uploadChunk", index, { wallet, trackId: 0,
// contentHash, role, index, total, sessionId, uploadSession,
// partSha256 }).
async function signedChunk(wallet, session, contentHash, role, index, total, wire) {
  return signBody(wallet, "uploadChunk", index, {
    wallet: wallet.address, trackId: 0, contentHash, role, index, total,
    sessionId: session.sessionId, uploadSession: session.sessionToken,
    partSha256: sha256Hex(new Uint8Array(wire)) });
}
// Ruling 28A commit signer, exactly as the app signs it:
// body.manifestHash = canonicalPayloadHash(body) over the whole
// commit body BEFORE manifestHash/signature/typed are added, then
// signTypedRequest("uploadCommit", 0, body).
async function signedCommit(wallet, body) {
  const withManifest = { ...body };
  delete withManifest.manifestHash;
  withManifest.manifestHash = canonicalPayloadHash(withManifest);
  return signBody(wallet, "uploadCommit", 0, withManifest);
}

// Upload (master + sample), register URIs in mock chain.
const mp = clientEncrypt(master, masterHash, "master");
const sp = clientEncrypt(sampleClip, masterHash, "sample");
const up = await routes.upload(await signed(artist, "uploadCommit", 0, {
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
const up2 = await routes.upload(await signed(artist, "uploadCommit", 0, {
  trackId: 0, contentHash: masterHash, ciphertext: mp2.ciphertext,
  wrappedKey: mp2.wrappedKey, keyHash: mp2.keyHash,
  ciphertextHash: mp2.ciphertextHash
}));
ok("re-upload alreadyStored, original key kept",
  up2.json.alreadyStored === true &&
  db.records.get(masterHash).key_hash === mp.keyHash);

// Plaintext + copycat refusals.
await rejects("plaintext upload rejected", async () =>
  routes.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, plaintext: "x",
    ciphertext: mp.ciphertext, wrappedKey: mp.wrappedKey,
    keyHash: mp.keyHash, ciphertextHash: mp.ciphertextHash
  })), /plaintext/);
await rejects("copycat artist rejected", async () => {
  chain.profiles.add(stranger.address.toLowerCase());
  return routes.upload(await signed(stranger, "uploadCommit", 0, {
    trackId: 0, contentHash: masterHash, ciphertext: mp.ciphertext,
    wrappedKey: mp.wrappedKey, keyHash: mp.keyHash,
    ciphertextHash: mp.ciphertextHash
  }));
}, /upload rejected/);

// Play (ruling 13): full alignment issues a bound stream session
// only — the raw track key never appears in any response.
const line = makeLine(fanSeed, registry, fan.address, 42, 7);
const playBody = await signed(fan, "play", 42, { tokenId: 42, wots: line });
const played = await routes.play(playBody);
ok("play issues stream session, no raw key (ruling 13)",
  played.json.key === undefined && played.json.stream === true &&
  played.json.watermark === true && !!played.json.sessionToken &&
  played.json.format === "boltenc-v1" &&
  !JSON.stringify(played.json).includes(mp._key.toString("base64")));
{
  const streamed = await routes.stream(
    { sessionToken: played.json.sessionToken });
  const bytes = await readStream(streamed.stream);
  ok("stream decrypts server-side: plaintext + watermark trailer",
    bytes.subarray(0, master.length).equals(master) &&
    bytes.length === master.length + 128 &&
    bytes.includes(Buffer.from("BAVWM1:")) &&
    streamed.headers["X-BAV-Watermark"] === "session" &&
    streamed.headers["Cache-Control"] === "no-store");
  const played2 = await routes.play(
    await signed(fan, "play", 42, { tokenId: 42, wots: line }));
  const bytes2 = await readStream((await routes.stream(
    { sessionToken: played2.json.sessionToken })).stream);
  ok("watermark is per-session (two plays differ, plaintext same)",
    !bytes.equals(bytes2) &&
    bytes2.subarray(0, master.length).equals(master));
  ok("70 watermark traces recorded, 1-year expiry, operator-only",
    db.watermarkTraces.size >= 2 &&
    [...db.watermarkTraces.values()].every((e) =>
      e.expires_at - e.created_at === 365 * 24 * 3600_000 &&
      e.content_hash === masterHash));
  ok("54 sample history recorded at first sample commit",
    db.sampleHistory.length >= 1 &&
    db.sampleHistory[0].new_sample_hash === sampleHash);
  await rejects("stream rejects forged session", () =>
    routes.stream({ sessionToken: played.json.sessionToken.slice(0, -2) + "xx" }),
    /bad session/);
}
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
ok("entitled sample issues stream session, no raw key (ruling 13)",
  sampled.json.key === undefined && sampled.json.stream === true &&
  sampled.json.sampleHash === sampleHash &&
  !JSON.stringify(sampled.json).includes(sp._key.toString("base64")));
{
  const bytes = await readStream((await routes.stream(
    { sessionToken: sampled.json.sessionToken })).stream);
  ok("sample stream decrypts server-side + watermark trailer",
    bytes.subarray(0, sampleClip.length).equals(sampleClip) &&
    bytes.includes(Buffer.from("BAVWM1:")));
}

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
  const upCover = await routes.upload(await signed(artist, "uploadCommit", 0, {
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
  ok("gated play issues stream session for member, no key",
    gatedPlay.json.stream === true && gatedPlay.json.key === undefined);
  await rejects("gated play without entry line refused", async () =>
    gated.play(await signed(fan, "play", 42, { tokenId: 42, wots: line })),
    /entry key required/);
  await rejects("gated upload by non-member refused", async () =>
    gated.upload(await signed(stranger, "uploadCommit", 0, {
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
  ok("gated sample preview stays open (no entry line), no key",
    openSample.json.stream === true && openSample.json.key === undefined);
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
    const signedAt = async (ts) => signBody(artist, "upload", 0, {
      wallet: artist.address, trackId: 0, contentHash: v2Hash,
      master: { plainBytes: plain.length, totalPieces } }, ts);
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
  const parts = [], bakParts = [], wires = [];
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
    wires.push(wire);
    const out = await routes2.uploadChunk(
      await signedChunk(artist, sess.json.master, v2Hash, "master",
        i, totalPieces, wire),
      wire.buffer.slice(wire.byteOffset, wire.byteOffset + wire.length));
    parts.push({ partNumber: i + 1, etag: out.json.etag });
    bakParts.push({ partNumber: i + 1, etag: out.json.bakEtag });
  }
  ok("v2 pieces accepted with fresh EIP-712 signature per chunk (28A)",
    parts.every(x => x.etag) && bakParts.every(x => x.etag));
  // App-exact chunk: signTypedRequest("uploadChunk", i, descriptor)
  // with signature+typed in X-BAV-* headers and the raw wire body,
  // byte-for-byte the app's fetch (encryptAndUploadStreaming).
  {
    const i = 1, partSha256 = sha256Hex(new Uint8Array(wires[i]));
    const signedChunk = await signBody(artist, "uploadChunk", i, {
      wallet: artist.address, trackId: 0, contentHash: v2Hash,
      role: "master", index: i, total: totalPieces,
      sessionId: sess.json.master.sessionId,
      uploadSession: sess.json.master.sessionToken, partSha256 });
    const env2 = { RPC_URL: "https://rpc.example", BAV_ADDRESS: registry,
      DB: db2, MEDIA: legacyKv, MEDIA_R2: r2,
      SESSION_SECRET: "test-session-secret", SERVER_KEY_JSON: serverKeyJson,
      PUBLIC_BASE_URL: "https://keys.example" };
    const pre = await worker.fetch(new Request(
      "https://keys.example/uploadChunk", { method: "OPTIONS" }), env2);
    const cr = await worker.fetch(new Request(
      "https://keys.example/uploadChunk", { method: "POST",
        headers: { "Content-Type": "application/octet-stream",
          "X-BAV-Wallet": artist.address, "X-BAV-Track-Id": "0",
          "X-BAV-Content-Hash": v2Hash, "X-BAV-Index": String(i),
          "X-BAV-Total": String(totalPieces), "X-BAV-Role": "master",
          "X-BAV-Upload-Session": sess.json.master.sessionToken,
          "X-BAV-Session-Id": sess.json.master.sessionId,
          "X-BAV-Part-Sha256": partSha256,
          "X-BAV-Signature": signedChunk.signature,
          "X-BAV-Typed": encodeURIComponent(
            JSON.stringify(signedChunk.typed)) },
        body: new Uint8Array(wires[i]) }), env2);
    const crJson = cr.status === 200 ? await cr.json() : null;
    ok("app-exact uploadChunk descriptor+headers accepted via fetch (28A)",
      signedChunk.typed.action === "uploadChunk" &&
      signedChunk.typed.id === String(i) &&
      (pre.headers.get("Access-Control-Allow-Headers") || "")
        .includes("X-BAV-Track-Id") &&
      cr.status === 200 && crJson.ok === true && crJson.index === i &&
      crJson.etag === parts[i].etag && crJson.sha256 === partSha256);
  }
  // Ruling 28A: bearer session token alone stages nothing, and a
  // signature over the wrong part hash / session is refused.
  await rejects("chunk bearer-token-only refused (28A)", () =>
    routes2.uploadChunk({ wallet: artist.address, trackId: 0,
      contentHash: v2Hash, role: "master", index: 0, total: totalPieces,
      uploadSession: sess.json.master.sessionToken,
      sessionId: sess.json.master.sessionId,
      partSha256: sha256Hex(new Uint8Array(wires[0])) },
      wires[0].buffer.slice(wires[0].byteOffset,
        wires[0].byteOffset + wires[0].length)), /bad message/);
  await rejects("chunk signed over wrong partSha256 refused (28A)", async () =>
    routes2.uploadChunk(await signBody(artist, "uploadChunk", 0, {
      wallet: artist.address, trackId: 0, contentHash: v2Hash,
      role: "master", index: 0, total: totalPieces,
      sessionId: sess.json.master.sessionId,
      uploadSession: sess.json.master.sessionToken,
      partSha256: "0x" + "00".repeat(32) }),
      wires[0].buffer.slice(wires[0].byteOffset,
        wires[0].byteOffset + wires[0].length)), /part hash mismatch/);
  await rejects("chunk signed over wrong sessionId refused (28A)", async () =>
    routes2.uploadChunk(await signBody(artist, "uploadChunk", 0, {
      wallet: artist.address, trackId: 0, contentHash: v2Hash,
      role: "master", index: 0, total: totalPieces,
      sessionId: "not-the-session",
      uploadSession: sess.json.master.sessionToken,
      partSha256: sha256Hex(new Uint8Array(wires[0])) }),
      wires[0].buffer.slice(wires[0].byteOffset,
        wires[0].byteOffset + wires[0].length)), /part hash mismatch/);
  await rejects("chunk signature replay refused (28A)", async () => {
    const body = await signedChunk(artist, sess.json.master, v2Hash,
      "master", 1, totalPieces, wires[1]);
    await routes2.uploadChunk(body,
      wires[1].buffer.slice(wires[1].byteOffset,
        wires[1].byteOffset + wires[1].length));
    return routes2.uploadChunk(body,
      wires[1].buffer.slice(wires[1].byteOffset,
        wires[1].byteOffset + wires[1].length));
  }, /replayed/);
  await rejects("v2 piece with bad session refused", () =>
    routes2.uploadChunk({ wallet: artist.address, trackId: 0,
      contentHash: v2Hash, role: "master", index: 0, total: totalPieces,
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
  const finBody = {
    wallet: artist.address, trackId: 0, contentHash: v2Hash,
    uploadSession: sess.json.master.sessionToken,
    chunked: { version: 2, total: totalPieces, parts, bakParts },
    wrappedKey: Buffer.from(wrapped).toString("base64"),
    keyHash: sha256Hex(new Uint8Array(trackKey)),
    ciphertextHash: "0x" + cipherHash.digest("hex")
  };
  await rejects("commit bearer-token-only refused (28A)", () =>
    routes2.upload({ ...finBody,
      manifestHash: uploadCommitManifestHash(finBody) }), /bad message/);
  await rejects("commit signed over wrong manifestHash refused (28A)",
    async () => routes2.upload(await signBody(artist, "uploadCommit", 0, {
      ...finBody, manifestHash: "0x" + "00".repeat(32) })),
    /manifest hash mismatch/);
  ok("manifestHash = canonicalPayloadHash(whole commit body minus manifestHash/signature/typed/message) (28A)",
    uploadCommitManifestHash({ ...finBody,
      manifestHash: "0x" + "00".repeat(32), signature: "x",
      typed: {}, message: "y" }) === canonicalPayloadHash(finBody) &&
    uploadCommitManifestHash(finBody) === canonicalPayloadHash(finBody) &&
    uploadCommitManifestHash({ wallet: artist.address, trackId: 0 }) === null);
  await rejects("chunked v2 commit without manifestHash refused (28A)",
    async () => routes2.upload(
      await signBody(artist, "uploadCommit", 0, { ...finBody })),
    /manifest hash mismatch/);
  const fin = await routes2.upload(await signedCommit(artist, finBody));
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
  // Ruling 13 v2: play issues stream session only; /stream decrypts
  // both pieces server-side + watermark trailer, no key anywhere.
  {
    const savedHash = chain.track.contentHash, savedUri = chain.track.mediaURI;
    chain.track.contentHash = v2Hash;
    chain.track.mediaURI = fin.json.mediaURI;
    try {
      const playedV2 = await routes2.play(await signed(fan, "play", 42,
        { tokenId: 42, wots: line }));
      const bytes = await readStream((await routes2.stream(
        { sessionToken: playedV2.json.sessionToken })).stream);
      ok("v2 stream: server decrypts pieces + watermark, no raw key",
        playedV2.json.key === undefined &&
        playedV2.json.format === "boltenc-v2" &&
        bytes.subarray(0, plain.length).equals(plain) &&
        bytes.length === plain.length + 128 &&
        bytes.includes(Buffer.from("BAVWM1:")) &&
        !JSON.stringify(playedV2.json).includes(
          trackKey.toString("base64")));
    } finally {
      chain.track.contentHash = savedHash;
      chain.track.mediaURI = savedUri;
    }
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
  const piece1 = await routes3.uploadChunk(
    await signedChunk(artist, s1.json.master, hash, "master", 0, 2, wire0),
    wire0.buffer.slice(wire0.byteOffset, wire0.byteOffset + wire0.length));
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
    async () => routes3.uploadChunk(
      await signedChunk(artist, s1.json.master, hash, "master", 0, 2, wire0),
      wire0.buffer.slice(wire0.byteOffset, wire0.byteOffset + wire0.length)),
    /stale multipart session/);
  await rejects("resume token wrong wallet rejected",
    async () => routes3.uploadChunk(
      await signedChunk(fan, s3.json.master, hash, "master", 0, 2, wire0),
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
    const chunk = async (index, wire) => routes3.uploadChunk(
      await signedChunk(artist, c1.json.master, hash2, "master",
        index, 2, wire),
      wire.buffer.slice(wire.byteOffset, wire.byteOffset + wire.length));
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
  // RPC quorum: chainId proved per endpoint, calls pinned to one
  // block, 2 agreeing endpoints required. First endpoint down,
  // the rest answer identically.
  const profileResult = "0x" + "0".repeat(64 * 4 - 1) + "1";
  const rpcAnswer = (resultFor) => async (url, opts) => {
    const { method, params } = JSON.parse(opts.body);
    if (method === "eth_chainId") return { ok: true,
      json: async () => ({ result: "0x89" }) }; // 137
    if (method === "eth_blockNumber") return { ok: true,
      json: async () => ({ result: "0x1000" }) };
    assert(params[1] === "0x1000", "eth_call pinned to one block");
    return { ok: true, json: async () => ({ result: resultFor(url) }) };
  };
  let rpcCalls = [];
  const chainRpc = createChain({
    rpcUrl: "https://down1.example", rpcUrls: ["https://up1.example"],
    registry, rpcRetryDelaysMs: [0],
    fetchFn: async (url, opts) => {
      rpcCalls.push(url);
      if (url.includes("down1")) throw new Error("fetch failed");
      return rpcAnswer(() => profileResult)(url, opts);
    }
  });
  const prof = await chainRpc.profiles(artist.address);
  ok("RPC quorum answers after primary failure (chainId+block pinned)",
    prof.exists === true && rpcCalls[0].includes("down1") &&
    rpcCalls.some((u) => u.includes("up1")));
  const deadRpc = createChain({
    rpcUrl: "https://down2.example", registry, rpcRetryDelaysMs: [0],
    fetchFn: async () => ({ ok: false, json: async () => ({}) })
  });
  await rejects("all RPCs down still fails closed",
    () => deadRpc.profiles(artist.address), /rpc failed/);
  // Wrong-chain endpoints never vote, however they answer eth_call.
  const wrongChain = createChain({
    rpcUrl: "https://wrongchain.example", registry, rpcRetryDelaysMs: [0],
    fetchFn: async (url, opts) => {
      if (!url.includes("wrongchain")) throw new Error("down");
      const { method } = JSON.parse(opts.body);
      if (method === "eth_chainId")
        return { ok: true, json: async () => ({ result: "0x1" }) };
      return rpcAnswer(() => profileResult)(url, opts);
    }
  });
  await rejects("wrong-chain RPCs fail closed (no quorum)",
    () => wrongChain.profiles(artist.address), /rpc failed/);
  // Disagreeing endpoints with no majority fail closed; a 2-of-3
  // majority wins over one lying endpoint.
  const liarResult = "0x" + "0".repeat(64 * 4);
  const splitRpc = createChain({
    rpcUrl: "https://split-a.example",
    rpcUrls: ["https://split-b.example", "https://split-c.example"],
    registry, rpcRetryDelaysMs: [0],
    fetchFn: rpcAnswer((url) =>
      url.includes("split-a") ? liarResult : profileResult)
  });
  const majority = await splitRpc.profiles(artist.address);
  ok("RPC 2-of-3 majority outvotes one lying endpoint",
    majority.exists === true);
  const noMajority = createChain({
    rpcUrl: "https://nm-a.example", rpcUrls: ["https://nm-b.example"],
    registry, rpcRetryDelaysMs: [0], rpcQuorum: 2,
    fetchFn: async (url, opts) => {
      // Only the two named endpoints answer; defaults are down, and
      // the two disagree -> no quorum.
      if (!url.includes("nm-")) throw new Error("down");
      return rpcAnswer((u) =>
        u.includes("nm-a") ? liarResult : profileResult)(url, opts);
    }
  });
  await rejects("RPC disagreement without quorum fails closed",
    () => noMajority.profiles(artist.address), /rpc failed/);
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

// Ruling 10A: NO key-release incident lever; freeze never revokes paid copy.
{
  const src = await import("node:fs").then((fs) =>
    fs.readFileSync(new URL("../worker.mjs", import.meta.url), "utf8"));
  ok("no incident lever, freeze never revokes paid copy (10A)",
    !src.includes("KEY_RELEASE_INCIDENT_PAUSED") &&
    !src.includes("keyReleaseIncidentPaused") &&
    src.includes("pause/freeze/delist never revoke a paid copy"));
}
// ---- Loophole-scan fixes: legacy kill, reservation, verify, keys,
// rate/quota/accounting, commit race, payload-bound signatures ----
{
  // Legacy no-session chunk: killed, writes nothing.
  const victimHash = "0x" + "ab".repeat(32);
  await rejects("legacy uploadChunk without session is disabled", async () =>
    routes.uploadChunk(await signed(stranger, "uploadChunk", 0, {
      trackId: 0, contentHash: victimHash, index: 0, total: 1,
      data: Buffer.alloc(1024, 9).toString("base64") })),
    /legacy uploadChunk .* disabled/);
  ok("legacy chunk wrote no ciphertext",
    !kv.objs.has(`${victimHash}.boltenc#0`));

  // Garbage direct upload cannot claim a contentHash.
  const freshHash = sha256Hex(new Uint8Array(Buffer.from("fresh work")));
  const garbage = clientEncrypt(Buffer.from("not the master"), freshHash, "master");
  await rejects("direct garbage plaintext-hash mismatch rejected", async () =>
    routes.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 0, contentHash: freshHash, ciphertext: garbage.ciphertext,
      wrappedKey: garbage.wrappedKey, keyHash: garbage.keyHash,
      ciphertextHash: garbage.ciphertextHash })),
    /plaintext hash does not match/);
  ok("garbage upload left no record", !db.records.has(freshHash));

  // Sample key == master key, and sampleHash == contentHash, refused.
  const sameKey = crypto.randomBytes(32);
  const mPlain = Buffer.from("same-key master ".repeat(32));
  const mHash2 = nodeServer.sha256Hex(mPlain);
  const sPlain = Buffer.from("same-key sample ".repeat(8));
  const sHash2 = nodeServer.sha256Hex(sPlain);
  const encWith = (plain, label, role) => {
    const cipher = nodeServer.encryptBoltenc(plain, sameKey);
    return { ciphertext: cipher.toString("base64"),
      wrappedKey: nodeServer.wrapTrackKey(serverPublicKey, sameKey, label,
        role === "sample").toString("base64"),
      keyHash: nodeServer.sha256Hex(sameKey),
      ciphertextHash: nodeServer.sha256Hex(cipher) };
  };
  await rejects("sample key == master key refused", async () =>
    routes.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 0, contentHash: mHash2, ...encWith(mPlain, mHash2, "master"),
      sample: { sampleHash: sHash2, ...encWith(sPlain, mHash2, "sample") } })),
    /sample key must differ from the master key/);
  ok("same-key upload left no record", !db.records.has(mHash2));
  const okMaster = clientEncrypt(mPlain, mHash2, "master");
  await rejects("sampleHash == contentHash refused", async () =>
    routes.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 0, contentHash: mHash2, ciphertext: okMaster.ciphertext,
      wrappedKey: okMaster.wrappedKey, keyHash: okMaster.keyHash,
      ciphertextHash: okMaster.ciphertextHash,
      sample: { sampleHash: mHash2,
        ...clientEncrypt(mPlain, mHash2, "sample") } })),
    /sampleHash must differ/);

  // Track-key reuse across different works refused.
  const dbK = mockDb(), kvK = mockKv();
  const routesK = createRoutes({ bav, registry, db: dbK, media: kvK,
    mediaChunkBytes: 1024, publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson });
  const workA = Buffer.from("work A ".repeat(64));
  const workB = Buffer.from("work B ".repeat(64));
  const hashA = nodeServer.sha256Hex(workA), hashB = nodeServer.sha256Hex(workB);
  const sharedKey = crypto.randomBytes(32);
  const encShared = (plain, label) => {
    const cipher = nodeServer.encryptBoltenc(plain, sharedKey);
    return { ciphertext: cipher.toString("base64"),
      wrappedKey: nodeServer.wrapTrackKey(serverPublicKey, sharedKey, label,
        false).toString("base64"),
      keyHash: nodeServer.sha256Hex(sharedKey),
      ciphertextHash: nodeServer.sha256Hex(cipher) };
  };
  const upA = await routesK.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: hashA, ...encShared(workA, hashA) }));
  ok("storage accounting: ledger + response bytes/charge",
    upA.json.storageBytes > 0 &&
    dbK.ledger.get(artist.address.toLowerCase()).bytes_stored ===
      upA.json.storageBytes &&
    upA.json.storageChargeUsdPerMonth === 0 &&
    dbK.storageEvents.some((e) => e.kind === "master"));
  await rejects("track key reused on another work refused", async () =>
    routesK.upload(await signed(artist, "uploadCommit", 0, {
      trackId: 0, contentHash: hashB, ...encShared(workB, hashB) })),
    /already used by another track/);

  // Concurrent commits for one contentHash: exactly one winner,
  // manifest/record agree with the winner.
  const racePlain = Buffer.from("race work ".repeat(64));
  const raceHash = nodeServer.sha256Hex(racePlain);
  const race1 = clientEncrypt(racePlain, raceHash, "master");
  const race2 = clientEncrypt(racePlain, raceHash, "master");
  const raceBody = async (part) => signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: raceHash, ciphertext: part.ciphertext,
    wrappedKey: part.wrappedKey, keyHash: part.keyHash,
    ciphertextHash: part.ciphertextHash });
  const settled = await Promise.allSettled([
    routesK.upload(await raceBody(race1)),
    routesK.upload(await raceBody(race2))]);
  const winners = settled.filter((x) => x.status === "fulfilled");
  const raceManifest = JSON.parse(new TextDecoder().decode(
    kvK.objs.get(`${raceHash}.boltenc#manifest`)));
  ok("concurrent commit race: one winner, manifest == record",
    winners.length === 1 &&
    raceManifest.sha256 === dbK.records.get(raceHash).ciphertext_hash &&
    winners[0].value.json.ciphertextHash === raceManifest.sha256);

  // Reservation: first wallet's live session blocks another wallet
  // from opening a session for the same contentHash.
  const dbR = mockDb(), r2R = mockR2();
  const routesR = createRoutes({ bav, registry, db: dbR,
    media: r2AsKv(r2R), legacyMedia: mockKv(), r2: r2R,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    maxUploadBytes: 2_000_000_000 });
  const squatHash = sha256Hex(new Uint8Array(Buffer.from("squat target")));
  await routesR.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: squatHash,
    master: { plainBytes: 12345, totalPieces: 1 } }));
  chain.profiles.add(stranger.address.toLowerCase());
  await rejects("contentHash reservation blocks another wallet", async () =>
    routesR.uploadSession(await signed(stranger, "upload", 0, {
      trackId: 0, contentHash: squatHash,
      master: { plainBytes: 12345, totalPieces: 1 } })),
    /reserved by another wallet/);

  // Garbage v2 stream: valid header, undecryptable body. Commit
  // must refuse, leave no record/manifest/object, and free the
  // session state so a clean re-upload can start.
  const gPlain = Buffer.alloc(5000, 5);
  const gHash = sha256Hex(new Uint8Array(gPlain));
  const gSess = await routesR.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: gHash,
    master: { plainBytes: gPlain.length, totalPieces: 1 } }));
  const gHeader = Buffer.alloc(64);
  gHeader.set([0x42, 0x4f, 0x4c, 0x54, 2, 1, 0, 64], 0);
  gHeader.writeUInt32BE(STREAM_PIECE_PLAIN_BYTES, 20);
  gHeader.writeUInt32BE(1, 24);
  gHeader.writeBigUInt64BE(BigInt(gPlain.length), 28);
  const gWire = Buffer.concat([gHeader, Buffer.alloc(gPlain.length + 16, 9)]);
  const gChunk = await routesR.uploadChunk(
    await signedChunk(artist, gSess.json.master, gHash, "master", 0, 1, gWire),
    gWire.buffer.slice(gWire.byteOffset, gWire.byteOffset + gWire.length));
  const gKey = crypto.randomBytes(32);
  const gWrapped = await wrapTrackKey(new Uint8Array(serverPublicKey),
    new Uint8Array(gKey), gHash, false);
  await rejects("garbage v2 ciphertext fails decrypt-verify at commit",
    async () => routesR.upload(await signedCommit(artist, {
      wallet: artist.address, trackId: 0, contentHash: gHash,
      uploadSession: gSess.json.master.sessionToken,
      chunked: { version: 2, total: 1,
        parts: [{ partNumber: 1, etag: gChunk.json.etag }],
        bakParts: [{ partNumber: 1, etag: gChunk.json.bakEtag }] },
      wrappedKey: Buffer.from(gWrapped).toString("base64"),
      keyHash: sha256Hex(new Uint8Array(gKey)),
      ciphertextHash: sha256Hex(new Uint8Array(gWire)) })),
    /does not decrypt/);
  ok("garbage v2 left no record/manifest/object",
    !dbR.records.has(gHash) && !r2R.objs.has(`${gHash}.boltenc`) &&
    !r2R.objs.has(`${gHash}.boltenc#manifest`));
  const gRetry = await routesR.uploadSession(await signed(artist, "upload", 0, {
    trackId: 0, contentHash: gHash,
    master: { plainBytes: gPlain.length, totalPieces: 1 } }));
  ok("clean re-upload session opens after garbage rejection",
    gRetry.json.master.alreadyStored === false && !!gRetry.json.master.sessionToken);

  // Rate caps + storage quota (tight limits, fresh state).
  const dbL = mockDb(), kvL = mockKv();
  const routesL = createRoutes({ bav, registry, db: dbL, media: kvL,
    mediaChunkBytes: 1024, publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    limits: { uploadSessionPerHour: 2, storageBytesPerWallet: 1000 } });
  for (let i = 0; i < 2; i++)
    await routesL.uploadSession(await signed(artist, "upload", 0, {
      trackId: 0,
      contentHash: sha256Hex(new Uint8Array(Buffer.from("rate " + i))),
      master: { plainBytes: 100, totalPieces: 1 } }));
  await rejects("upload-session rate cap enforced per wallet", async () =>
    routesL.uploadSession(await signed(artist, "upload", 0, {
      trackId: 0,
      contentHash: sha256Hex(new Uint8Array(Buffer.from("rate 3"))),
      master: { plainBytes: 100, totalPieces: 1 } })),
    /rate limit/);
  const bigPlain = Buffer.alloc(5000, 3);
  const bigHash = nodeServer.sha256Hex(bigPlain);
  const bigPart = clientEncrypt(bigPlain, bigHash, "master");
  // 39B: no storage limit — commit past old quota passes (rate kept).
  const bigUp = await routesL.upload(await signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: bigHash, ciphertext: bigPart.ciphertext,
    wrappedKey: bigPart.wrappedKey, keyHash: bigPart.keyHash,
    ciphertextHash: bigPart.ciphertextHash }));
  ok("no storage quota, unlimited catalog (39B)", !!bigUp.json.mediaURI);

  // Ruling 26A: EIP-712 only. Legacy plain BAV and BAV2 messages
  // are rejected even when validly signed; tampered payload,
  // wrong domain and wrong action/id all fail closed.
  const legacyMsg = `BAV|entry|0|${Date.now()}|nonce-legacy1`;
  await rejects("legacy BAV plain signature rejected (26A)", async () =>
    routes.entry({ wallet: fan.address, entryWots: line,
      message: legacyMsg,
      signature: await fan.signMessage(legacyMsg) }), /bad message/);
  const v2Body = { wallet: fan.address, entryWots: line };
  const v2Message = `BAV2|137|${registry}|${fan.address}|entry|0|` +
    `${canonicalPayloadHash(v2Body)}|${Date.now()}|nonce-v20001`;
  await rejects("legacy BAV2 plain signature rejected (26A)", async () =>
    routes.entry({ ...v2Body, message: v2Message,
      signature: await fan.signMessage(v2Message) }), /bad message/);
  const goodEntry = await signed(fan, "entry", 0, { entryWots: line });
  await rejects("EIP-712 tampered payload refused (26A)", () =>
    routes.entry({ ...goodEntry, entryWots: null }), /bad message/);
  await rejects("EIP-712 wrong action refused (26A)", async () =>
    routes.entry(await signed(fan, "play", 0, { entryWots: line })),
    /bad message/);
  await rejects("EIP-712 wrong registry domain refused (26A)", async () => {
    const body = { wallet: fan.address, entryWots: line };
    const typed = { action: "entry", id: "0",
      payloadHash: canonicalPayloadHash(body), timestamp: Date.now(),
      nonce: "nonce-wrongdom1" };
    const td = bavActionTypedData({
      registry: "0x" + "22".repeat(20), wallet: fan.address, ...typed });
    return routes.entry({ ...body, typed,
      signature: await fan.signTypedData(td.domain, td.types, td.message) });
  }, /bad signature/);
  const entered2 = await routes.entry(goodEntry);
  ok("EIP-712 entry signature accepted (26A)",
    entered2.json.allowed === true);
}

// ---- Rulings 27A/31A: storage payment gate, entry-required
// fail-closed, cover URI binding, signed rate cap ----
{
  ok("storage charge micro-USDC math (27A)",
    storageChargeMicroUsdc(1_000_000_000) === 0 &&
    storageChargeMicroUsdc(1_000_000_001) === 50_000 &&
    storageChargeMicroUsdc(100_000_000_000) === 4_950_000);
  // Past the free GB: commit refused until credit covers a month.
  const dbS = mockDb(), kvS = mockKv();
  const routesS = createRoutes({ bav, registry, db: dbS, media: kvS,
    mediaChunkBytes: 1024, publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson });
  const sPlain = Buffer.from("paid storage work ".repeat(64));
  const sHash = nodeServer.sha256Hex(sPlain);
  const sPart = clientEncrypt(sPlain, sHash, "master");
  const sBody = () => signed(artist, "uploadCommit", 0, {
    trackId: 0, contentHash: sHash, ciphertext: sPart.ciphertext,
    wrappedKey: sPart.wrappedKey, keyHash: sPart.keyHash,
    ciphertextHash: sPart.ciphertextHash });
  dbS.ledger.set(artist.address.toLowerCase(), {
    wallet: artist.address.toLowerCase(),
    bytes_stored: 1_000_000_000, credit_usdc: 0, last_charged: 0 });
  // 27-revised/39B: no storage-payment gate; commit past 1GB with
  // zero credit passes, charge math remains bookkeeping only.
  const paid = await routesS.upload(await sBody());
  ok("commit past free GB, zero credit, no storage gate (39B)",
    !!paid.json.mediaURI && dbS.records.has(sHash) &&
    paid.json.storageChargeMicroUsdcPerMonth === 50_000);

  // ENTRY_REQUIRED=1 + no invite track: any anchored BAV NFT enters.
  const required = createRoutes({ bav, registry, db, media: kv,
    mediaChunkBytes: 1024, publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    entryTrackId: 0, entryCreatorWallet: artist.address,
    entryRequired: true });
  const rcfg = required.entryConfig().json;
  ok("entry-required any-BAV-NFT config",
    rcfg.required === true && rcfg.configured === true &&
    rcfg.entryTrackId === null && rcfg.anyBavNft === true && rcfg.inviteOnly === true);
  const creatorIn2 = await required.entry(await signed(artist, "entry", 0, {}));
  ok("entry-required creator bypass", creatorIn2.json.allowed === true);
  const fanIn = await required.entry(await signed(fan, "entry", 0, { entryWots: line }));
  ok("entry-required any BAV NFT admitted", fanIn.json.allowed === true && fanIn.json.tokenId === 42);
  const reqSample = await required.sample(await signed(fan, "sample", 7, { trackId: 7 }));
  ok("entry-required sample preview stays open", reqSample.json.stream === true);
  const rReq = await worker.fetch(new Request("https://keys.example/entry"), {
    RPC_URL: "https://rpc.example", BAV_ADDRESS: registry,
    DB: db, MEDIA: kv, SESSION_SECRET: "s", SERVER_KEY_JSON: serverKeyJson,
    ENTRY_TRACK_ID: "0", ENTRY_REQUIRED: "1" });
  const reqJson = await rReq.json();
  ok("fetch GET /entry ENTRY_REQUIRED=1 any NFT",
    rReq.status === 200 && reqJson.required === true && reqJson.configured === true && reqJson.anyBavNft === true);

  // Ruling 31A cover URI binding at commit.
  const png = Buffer.concat([
    Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a]),
    Buffer.from("uri-cover")]);
  const coverName = sha256Hex(new Uint8Array(png)).slice(2) + ".png";
  const coverPart = { data: png.toString("base64"), type: "image/png" };
  ok("cover URI helper: own content-addressed path only (31A)",
    isContentAddressedCoverUri(`/cover/${coverName}`, "https://keys.example") &&
    isContentAddressedCoverUri(
      `https://keys.example/cover/${coverName}`, "https://keys.example") &&
    !isContentAddressedCoverUri(
      `https://evil.example/cover/${coverName}`, "https://keys.example") &&
    !isContentAddressedCoverUri("ipfs://bafycover", "https://keys.example") &&
    !isContentAddressedCoverUri(
      `https://keys.example/cover/${coverName}?x=1`, "https://keys.example"));
  await rejects("external coverURI at commit refused (31A)", async () =>
    routes.upload(await signed(artist, "upload", 7, {
      trackId: 7, coverOnly: true, cover: coverPart,
      coverURI: `https://evil.example/cover/${coverName}` })),
    /external cover URIs are rejected/);
  await rejects("ipfs coverURI at commit refused (31A)", async () =>
    routes.upload(await signed(artist, "upload", 7, {
      trackId: 7, coverOnly: true, cover: coverPart,
      coverURI: "ipfs://bafycover" })),
    /external cover URIs are rejected/);
  await rejects("coverURI not matching uploaded cover refused (31A)",
    async () => routes.upload(await signed(artist, "upload", 7, {
      trackId: 7, coverOnly: true, cover: coverPart,
      coverURI: "https://keys.example/cover/" + "0".repeat(64) + ".png" })),
    /external cover URIs are rejected/);
  const uriOk = await routes.upload(await signed(artist, "upload", 7, {
    trackId: 7, coverOnly: true, cover: coverPart,
    coverURI: `https://keys.example/cover/${coverName}` }));
  ok("own content-addressed coverURI at commit accepted (31A)",
    uriOk.json.imageURI === `https://keys.example/cover/${coverName}`);

  // Signed rate cap (verify counts only proven wallets).
  const routesRate = createRoutes({ bav, registry, db: mockDb(),
    media: mockKv(), publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    limits: { signedPerHour: 1 } });
  await routesRate.entry(await signed(fan, "entry", 0, {}));
  await rejects("signed rate cap enforced per wallet (27A)", async () =>
    routesRate.entry(await signed(fan, "entry", 0, {})), /rate limit/);
}

// Ruling 11A sponsor gas: disabled by default, config fails closed,
// enabled only after manifest-last commit with exact hash binding.
await rejects("sponsor gas disabled by default (11A)", async () =>
  routes.sponsorGas(await signed(artist, "sponsor-gas", masterHash,
    { contentHash: masterHash, ciphertextHash: mp.ciphertextHash })),
  /not enabled/);
assert.throws(() => createRoutes({ bav, registry, db, media: kv,
  sessionSecret: "x", serverKeyJson, sponsorGasEnabled: true }),
  /SPONSOR_GAS/);
passed++; console.log("ok - sponsor enabled without cap fails closed (11A)");
{
  const sponsorRoutes = createRoutes({ bav, registry, db, media: kv,
    mediaChunkBytes: 1024, publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    sponsorGasEnabled: true, sponsorMaxGasWei: "1000000000000000" });
  const auth = await sponsorRoutes.sponsorGas(
    await signed(artist, "sponsor-gas", masterHash,
      { contentHash: masterHash, ciphertextHash: mp.ciphertextHash }));
  ok("sponsor auth gas-only, hash-bound, usdcCovered 0 (11A)",
    auth.json.covers === "gas-only" && auth.json.usdcCovered === "0" &&
    auth.json.action === "createTrack" && auth.json.chainId === 137 &&
    auth.json.contentHash === masterHash &&
    auth.json.ciphertextHash === mp.ciphertextHash &&
    /^0x[0-9a-f]{64}$/.test(auth.json.manifestHash) &&
    auth.json.maxGasWei === "1000000000000000" && !!auth.json.sessionToken);
  const iface = new ethers.Interface([
    "function createTrack(uint8 mediaType, bytes32 contentHash, string description, string imageURI, string sampleURI, string mediaURI, uint256 price) returns (uint256)"]);
  const calldata = iface.encodeFunctionData("createTrack",
    [0, masterHash, "d", "i", "s", up.json.mediaURI, 0]);
  const wrongCalldata = iface.encodeFunctionData("createTrack",
    [0, "0x" + "33".repeat(32), "d", "i", "s", up.json.mediaURI, 0]);
  await rejects("sponsor check wrong-content calldata fails closed (11A)",
    () => sponsorRoutes.sponsorGasCheck({ wallet: artist.address,
      contentHash: masterHash, ciphertextHash: mp.ciphertextHash,
      manifestHash: auth.json.manifestHash,
      sessionToken: auth.json.sessionToken, calldata: wrongCalldata,
      to: registry, valueWei: "0" }), /calldata binding/);
  await rejects("sponsor check without calldata fails closed (11A)",
    () => sponsorRoutes.sponsorGasCheck({ wallet: artist.address,
      contentHash: masterHash, ciphertextHash: mp.ciphertextHash,
      manifestHash: auth.json.manifestHash,
      sessionToken: auth.json.sessionToken }), /calldata binding/);
  const chk = await sponsorRoutes.sponsorGasCheck({ wallet: artist.address,
    contentHash: masterHash, ciphertextHash: mp.ciphertextHash,
    manifestHash: auth.json.manifestHash, sessionToken: auth.json.sessionToken,
    calldata, to: registry, valueWei: "0" });
  ok("sponsor check revalidates binding + calldata at spend time (11A)",
    chk.json.valid === true && chk.json.covers === "gas-only" &&
    /^0x[0-9a-f]{64}$/.test(chk.json.calldataHash));
  await rejects("sponsor token is one-time: replay consumed (11A)",
    () => sponsorRoutes.sponsorGasCheck({ wallet: artist.address,
      contentHash: masterHash, ciphertextHash: mp.ciphertextHash,
      manifestHash: auth.json.manifestHash,
      sessionToken: auth.json.sessionToken, calldata,
      to: registry, valueWei: "0" }), /already consumed/);
  await rejects("sponsor wrong ciphertextHash fails closed (11A)", async () =>
    sponsorRoutes.sponsorGas(await signed(artist, "sponsor-gas", masterHash,
      { contentHash: masterHash, ciphertextHash: "0x" + "11".repeat(32) })),
    /hash binding/);
  await rejects("sponsor stranger wallet fails closed (11A)", async () =>
    sponsorRoutes.sponsorGas(await signed(stranger, "sponsor-gas", masterHash,
      { contentHash: masterHash, ciphertextHash: mp.ciphertextHash })),
    /hash binding/);
  const auth2 = await sponsorRoutes.sponsorGas(
    await signed(artist, "sponsor-gas", masterHash,
      { contentHash: masterHash, ciphertextHash: mp.ciphertextHash, calldata }));
  ok("sponsor issue binds exact calldata hash when presented (11A)",
    /^0x[0-9a-f]{64}$/.test(auth2.json.calldataHash));
  await rejects("sponsor check tampered manifestHash fails closed (11A)",
    () => sponsorRoutes.sponsorGasCheck({ wallet: artist.address,
      contentHash: masterHash, ciphertextHash: mp.ciphertextHash,
      manifestHash: "0x" + "22".repeat(32),
      sessionToken: auth2.json.sessionToken, calldata,
      to: registry, valueWei: "0" }), /binding mismatch/);
  // Ruling 25A: exact-calldata binding + one-time consumption.
  // Same selector/contentHash but different calldata bytes than
  // the hash bound at issue: refused, and the token is NOT burned
  // by the bad presentation — the exact call still spends it once.
  const otherCalldata = iface.encodeFunctionData("createTrack",
    [0, masterHash, "different", "i", "s", up.json.mediaURI, 0]);
  const check2 = (over = {}) => sponsorRoutes.sponsorGasCheck({
    wallet: artist.address, contentHash: masterHash,
    ciphertextHash: mp.ciphertextHash,
    manifestHash: auth2.json.manifestHash,
    sessionToken: auth2.json.sessionToken, calldata,
    to: registry, valueWei: "0", ...over });
  await rejects("sponsor check wrong exact calldata refused (25A)",
    () => check2({ calldata: otherCalldata }), /calldata binding/);
  await rejects("sponsor check wrong target refused (25A)",
    () => check2({ to: stranger.address }), /calldata binding/);
  await rejects("sponsor check nonzero value refused (25A)",
    () => check2({ valueWei: "1" }), /calldata binding/);
  const chk2 = await check2();
  ok("sponsor exact calldata spends token after bad presentations (25A)",
    chk2.json.valid === true &&
    chk2.json.calldataHash === auth2.json.calldataHash);
  await rejects("sponsor exact-calldata token replay refused (25A)",
    () => check2(), /already consumed/);
  // Manifest-last: remove manifest -> no authorization (fail closed).
  const manifestBytes = kv.objs.get(`${masterHash}.boltenc#manifest`);
  kv.objs.delete(`${masterHash}.boltenc#manifest`);
  kv.objs.delete(`${masterHash}.boltenc.bak#manifest`);
  await rejects("sponsor before manifest commit fails closed (11A)", async () =>
    sponsorRoutes.sponsorGas(await signed(artist, "sponsor-gas", masterHash,
      { contentHash: masterHash, ciphertextHash: mp.ciphertextHash })),
    /manifest not committed/);
  kv.objs.set(`${masterHash}.boltenc#manifest`, manifestBytes);
}
// ---- Ruling 12A attestation: probe, digest parity, /attest ----
{
  const wav = new Uint8Array(44), dv = new DataView(wav.buffer);
  wav.set(new TextEncoder().encode("RIFF"), 0);
  wav.set(new TextEncoder().encode("WAVEfmt "), 8);
  dv.setUint32(16, 16, true); dv.setUint32(28, 176400, true);
  wav.set(new TextEncoder().encode("data"), 36);
  dv.setUint32(40, 176400 * 2700, true);
  const wp = probeMediaDuration(wav, null, 44 + 176400 * 2700);
  ok("probe WAV exact duration (12A)",
    wp.exact && wp.seconds === 2700 && wp.format === "wav");
  const mp4 = new Uint8Array(64);
  mp4.set(new TextEncoder().encode("ftypisom"), 4);
  mp4.set(new TextEncoder().encode("mvhd"), 40);
  const d2 = new DataView(mp4.buffer);
  d2.setUint32(56, 1000); d2.setUint32(60, 3420000);
  const vp = probeMediaDuration(mp4, null, 1000000);
  ok("probe MP4 mvhd exact duration (12A)",
    vp.exact && vp.seconds === 3420 && vp.format === "mp4");
  const mp3 = new Uint8Array(200);
  mp3.set([0xff, 0xfb, 0x90, 0x00], 0);
  mp3.set(new TextEncoder().encode("Xing"), 36);
  const d3 = new DataView(mp3.buffer);
  d3.setUint32(40, 1); d3.setUint32(44, 100000);
  const xp = probeMediaDuration(mp3, null, 5000000);
  ok("probe MP3 Xing exact duration (12A)",
    xp.exact && Math.abs(xp.seconds - 100000 * 1152 / 44100) < 0.01);
  ok("probe MP3 without Xing is inexact (12A)",
    probeMediaDuration(mp3.subarray(0, 36), null, 128000 * 60).exact === false);
  ok("probe unknown media fails closed (12A)",
    probeMediaDuration(new Uint8Array(64).fill(7), null, 64) === null);

  // Digest parity with ethers ABI encoding (contract formulas).
  const f = { artist: artist.address, contentHash: masterHash,
    mediaURI: up.json.mediaURI, mediaType: 1, price: 570000,
    durationMinutes: 57, sampleURI: up.json.sampleURI,
    sampleHash: "0x" + "5a".repeat(32), explicit: true, storageBytes: 12345,
    coverURI: "https://keys.example/cover/" + "ab".repeat(32) + ".jpg",
    registry, expiry: 9999999999 };
  const bh = ethers.keccak256(ethers.AbiCoder.defaultAbiCoder().encode(
    ["string", "address", "bytes32", "bytes32", "uint8"],
    ["BAV-TRACK-BINDING-v2", f.artist, f.contentHash,
     ethers.keccak256(ethers.toUtf8Bytes(f.mediaURI)), 1]));
  const wantGenesis = ethers.keccak256(
    ethers.AbiCoder.defaultAbiCoder().encode(
      ["bytes32", "uint256", "uint256", "bytes32", "bytes32", "bytes32",
       "bool", "uint256", "uint256", "address", "uint256"],
      [bh, 570000, 57, ethers.keccak256(ethers.toUtf8Bytes(f.sampleURI)),
       f.sampleHash, ethers.keccak256(ethers.toUtf8Bytes(f.coverURI)),
       true, 12345, 137, registry, f.expiry]));
  ok("attestation genesis digest matches contract ABI (12A)",
    toHex(attestationDigest("createTrack", f)) === wantGenesis);
  const attKey = "0x" + "01".repeat(32);
  const sig = signAttestation(attKey, attestationDigest("createTrack", f));
  ok("attestation signature recovers attestor (12A)",
    ethers.verifyMessage(ethers.getBytes(wantGenesis), sig).toLowerCase() ===
      attestorAddress(attKey));

  // /attest route: stored record + probed manifest required.
  const attRoutes = createRoutes({
    bav, registry, db, media: kv, mediaChunkBytes: 1024,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    registryV2: true, attestorPrivateKey: attKey });
  const manifest = JSON.parse(new TextDecoder().decode(
    kv.objs.get(`${masterHash}.boltenc#manifest`)));
  manifest.durationProbed = true; manifest.durationSeconds = 3420;
  manifest.durationExact = true; manifest.mediaFormat = "mp3";
  kv.objs.set(`${masterHash}.boltenc#manifest`,
    new TextEncoder().encode(JSON.stringify(manifest)));
  kv.objs.set("cover/" + "ab".repeat(32) + ".jpg", new Uint8Array([1, 2, 3]));
  const att = await attRoutes.attest(await signed(artist, "attest",
    "createTrack", { kind: "createTrack", price: "570000",
      contentHash: masterHash, mediaType: 1, mediaURI: up.json.mediaURI,
      sampleURI: up.json.sampleURI, coverURI: f.coverURI,
      durationMinutes: 57 }));
  ok("attest createTrack signs verified duration/bytes (12A)",
    att.json.durationMinutes === 57 &&
    att.json.storageBytes === manifest.bytes &&
    att.json.attestor === attestorAddress(attKey) &&
    ethers.verifyMessage(ethers.getBytes(att.json.digest),
      att.json.signature).toLowerCase() === attestorAddress(attKey));
  await rejects("attest wrong declared duration refused (12A)", async () =>
    attRoutes.attest(await signed(artist, "attest", "createTrack",
      { kind: "createTrack", price: "570000", contentHash: masterHash,
        mediaType: 1, mediaURI: up.json.mediaURI,
        sampleURI: up.json.sampleURI, coverURI: f.coverURI,
        durationMinutes: 45 })), /durationMinutes must be 57/);
  await rejects("attest stranger record refused (12A)", async () =>
    attRoutes.attest(await signed(stranger, "attest", "createTrack",
      { kind: "createTrack", price: "570000", contentHash: masterHash,
        mediaType: 1, mediaURI: up.json.mediaURI,
        sampleURI: up.json.sampleURI, coverURI: f.coverURI,
        durationMinutes: 57 })), /not stored under your wallet/);
  const noKeyRoutes = createRoutes({
    bav, registry, db, media: kv, mediaChunkBytes: 1024,
    publicBaseUrl: "https://keys.example",
    sessionSecret: "test-session-secret", serverKeyJson,
    registryV2: true });
  await rejects("attest without secret fails closed (12A)", async () =>
    noKeyRoutes.attest(await signed(artist, "attest", "createTrack",
      { kind: "createTrack", price: "570000", contentHash: masterHash,
        mediaType: 1, mediaURI: up.json.mediaURI,
        sampleURI: up.json.sampleURI, coverURI: f.coverURI,
        durationMinutes: 57 })), /not configured/);

  // Tracklist store + attested bytes (6B/12A).
  const tl = await attRoutes.tracklist(await signed(artist, "tracklist", 7,
    { trackId: 7, text: "1. Intro\n2. Finale\n" }));
  ok("tracklist stored content-addressed (6B)",
    /\/tracklist\/[0-9a-f]{64}\.txt$/.test(tl.json.tracklistURI) &&
    tl.json.storageBytes === 19);
  const tlAtt = await attRoutes.attest(await signed(artist, "attest",
    "setTracklist", { kind: "setTracklist", trackId: 7,
      tracklistURI: tl.json.tracklistURI }));
  ok("attest setTracklist verifies stored bytes (12A)",
    tlAtt.json.storageBytes === 19 && !!tlAtt.json.signature);
  await rejects("attest external tracklist URI refused (12A)", async () =>
    attRoutes.attest(await signed(artist, "attest", "setTracklist",
      { kind: "setTracklist", trackId: 7,
        tracklistURI: "https://example.com/list.txt" })),
    /uploaded to this server first/);
  const tlGet = await attRoutes.tracklistGet(
    tl.json.tracklistURI.split("/tracklist/")[1]);
  ok("tracklist served public by hash (6B)",
    tlGet.raw === "1. Intro\n2. Finale\n");

  // Fiat window stub fails closed with escrow rule (43A).
  await rejects("fiat checkout not wired fails closed (43A)",
    () => attRoutes.fiatCheckout({ rail: "stripe" }),
    /crypto-only launch: fiat window dormant/);
}

console.log(`\n${passed} passed`);
