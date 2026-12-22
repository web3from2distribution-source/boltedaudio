// BAV key server — Cloudflare Worker adaptation of ../bav-key-server.mjs.
// Same endpoints, same request/response shapes the app calls:
//   GET  /server-key   POST /upload   POST /play   POST /sample
//   POST /session      GET  /media/<contentHash>[.sample].boltenc
//   GET  /cover/<sha256>.<jpg|png|webp>  (public cover art, content-addressed)
//   GET  /entry        (public entry-gate config)  POST /entry (signed check)
//
// Entry gate (BAV app only; dbprecept.us stays open): when ENTRY_TRACK_ID
// is set (>0), member actions (play key release, upload) require current
// ownership of a copy of that designated 45-minute entry track plus its
// WOTS key-file line aligned with the anchored pattern, checked fresh on
// every such request. ENTRY_CREATOR_WALLET is the sole bypass. Samples
// and the storefront stay open. ENTRY_TRACK_ID unset/0 = gate not yet
// activated (deploy-safe before the entry work is registered/minted);
// no contract change either way.
//
// Storage: D1 holds track records + wrapped keys + used nonces (persistent,
// no expiry); Workers KV (binding MEDIA) holds ciphertext, served back
// through GET /media/*. KV chosen because R2 enablement requires a
// subscription/payment method on file, which the operator declined; KV is
// on the Workers free plan with no card. KV values cap at 25 MiB, so
// ciphertext is chunked (16 MiB chunks + a manifest key written last as
// the commit point). mediaURI stays an https URL on this Worker's own
// origin, which uriMatchesIssued binds by path exactly as the Node server
// did. Ciphertext is useless without the key, so public serving is fine.
// KV is eventually consistent: a just-uploaded object can take up to ~60s
// to be readable everywhere; reads fail closed until it appears.
//
// Crypto preserved byte-for-byte: ML-KEM-768 + X25519 hybrid wrap
// (BAV-KEY-WRAP-v2 labels), AES-256-GCM .boltenc v1, WOTS w=16 alignment
// gate (wallet signature + token WOTS line vs anchored pattern + ownership
// + canPlay), generic refusal. Artist-side encryption unchanged; this
// Worker never receives plaintext and rejects plaintext uploads.
//
// Custody, honestly: SERVER_KEY_JSON and SESSION_SECRET are Worker secrets.
// Whoever holds the server private key plus public ciphertext could unwrap
// a track key. Cloudflare is the infrastructure landlord; the split
// (wrapped keys in D1, ciphertext in KV, server key in secrets, offline
// backup with the operator) limits any single compromise. Own box before
// other artists' masters. Fail-closed: missing secrets = 500, no key
// generation inside the Worker (generate offline, see README).
//
// No ethers, no Node APIs: @noble/* + WebCrypto + raw JSON-RPC eth_call,
// so the Worker runs on the standard runtime (no nodejs_compat needed).

import { ml_kem768 } from "@noble/post-quantum/ml-kem.js";
import { x25519 } from "@noble/curves/ed25519.js";
import { secp256k1 } from "@noble/curves/secp256k1.js";
import { keccak_256 } from "@noble/hashes/sha3.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { hmac } from "@noble/hashes/hmac.js";

const CHAIN_ID = 137;
const NUM_CHAINS = 67;
const GENERIC_PLAY = "unlock alignment failed";
const GENERIC_SAMPLE = "sample alignment failed";
export const MAX_COVER_BYTES = 5 * 1024 * 1024;
export const ENTRY_MINUTES = 45;          // minimum content standard
export const ENTRY_PRICE_USDC = "0.45";   // 1 penny/minute x 45 minutes
export const WRAP_ALGORITHM = "ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM";
export const SERVER_PUBLIC_KEY_BYTES = 1184 + 32;
export const WRAPPED_KEY_BYTES = 1 + 1088 + 32 + 12 + 32 + 16;
export const BOLTENC_HEADER_LEN = 20;
const ZERO_HASH = "0x" + "00".repeat(32);

// ---- byte helpers ----
const enc = new TextEncoder();
const dec = new TextDecoder();
export const toHex = (b) => "0x" + [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
export const fromHex = (h) => {
  const s = String(h).startsWith("0x") ? String(h).slice(2) : String(h);
  if (s.length % 2 || /[^0-9a-fA-F]/.test(s)) throw new Error("bad hex");
  return Uint8Array.from(s.match(/../g) ?? [], (x) => parseInt(x, 16));
};
export const b64 = (b) => btoa(String.fromCharCode(...b));
export const fromB64 = (s) => Uint8Array.from(atob(String(s ?? "")), (c) => c.charCodeAt(0));
const b64url = (b) => b64(b).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
const fromB64url = (s) => fromB64(String(s).replaceAll("-", "+").replaceAll("_", "/"));
const concat = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0; for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
};
const eq = (a, b) => String(a).toLowerCase() === String(b).toLowerCase();
export const sha256Hex = (buf) => toHex(sha256(buf));
const keccakHex = (buf) => toHex(keccak_256(buf));
const randomBytes = (n) => crypto.getRandomValues(new Uint8Array(n));

// ---- .boltenc v1 (shape validation only; server has no plaintext) ----
export function isBoltencContainer(buf) {
  return buf instanceof Uint8Array && buf.length >= BOLTENC_HEADER_LEN + 16 &&
    dec.decode(buf.subarray(0, 4)) === "BOLT" && buf[4] === 1 && buf[5] === 0 &&
    ((buf[6] << 8) | buf[7]) === BOLTENC_HEADER_LEN;
}

// ---- ML-KEM-768 + X25519 hybrid wrap (identical bytes to Node server) ----
export const keyWrapLabel = (contentHash, sample) =>
  enc.encode(`BAV-KEY-WRAP-v2|${String(contentHash).toLowerCase()}|${sample ? "sample" : "master"}`);

function deriveKek(mlkemSS, x25519SS, serverPublicKey, label) {
  if (x25519SS.every((x) => x === 0)) throw new Error("bad wrap");
  return hkdf(sha256, concat(mlkemSS, x25519SS), sha256(serverPublicKey), label, 32);
}

async function aesGcmEncrypt(key, iv, aad, plain) {
  const k = await crypto.subtle.importKey("raw", key, { name: "AES-GCM" }, false, ["encrypt"]);
  return new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: aad }, k, plain));
}
async function aesGcmDecrypt(key, iv, aad, bodyWithTag) {
  const k = await crypto.subtle.importKey("raw", key, { name: "AES-GCM" }, false, ["decrypt"]);
  return new Uint8Array(await crypto.subtle.decrypt(
    { name: "AES-GCM", iv, additionalData: aad }, k, bodyWithTag));
}

export function parseServerKeypair(json) {
  const o = typeof json === "string" ? JSON.parse(json) : json;
  if (!o || o.version !== 2 || o.algorithm !== WRAP_ALGORITHM)
    throw new Error("server key is not a v2 ML-KEM-768+X25519 key");
  const mlkemSecretKey = fromB64(o.mlkemSecretKey);
  const x25519SecretKey = fromB64(o.x25519SecretKey);
  if (mlkemSecretKey.length !== 2400 || x25519SecretKey.length !== 32)
    throw new Error("server key material has wrong length");
  const publicKey = concat(
    ml_kem768.getPublicKey(mlkemSecretKey), x25519.getPublicKey(x25519SecretKey));
  return { mlkemSecretKey, x25519SecretKey, publicKey };
}

export async function wrapTrackKey(serverPublicKey, trackKey, contentHash, sample) {
  if (serverPublicKey.length !== SERVER_PUBLIC_KEY_BYTES) throw new Error("bad server public key");
  const { cipherText, sharedSecret } = ml_kem768.encapsulate(serverPublicKey.subarray(0, 1184));
  const ephSecret = x25519.utils.randomSecretKey();
  const ephPublic = x25519.getPublicKey(ephSecret);
  const xSS = x25519.getSharedSecret(ephSecret, serverPublicKey.subarray(1184));
  const label = keyWrapLabel(contentHash, sample);
  const kek = deriveKek(sharedSecret, xSS, serverPublicKey, label);
  const iv = randomBytes(12);
  const body = await aesGcmEncrypt(kek, iv, concat(label, cipherText, ephPublic), trackKey);
  kek.fill(0);
  return concat(new Uint8Array([2]), cipherText, ephPublic, iv, body);
}

export async function unwrapTrackKey(serverKeypair, wrapped, contentHash, sample) {
  const w = wrapped;
  if (w.length !== WRAPPED_KEY_BYTES || w[0] !== 2) throw new Error("bad wrap");
  const mlkemCt = w.subarray(1, 1 + 1088);
  const ephPublic = w.subarray(1 + 1088, 1 + 1088 + 32);
  const iv = w.subarray(1 + 1088 + 32, 1 + 1088 + 32 + 12);
  const body = w.subarray(1 + 1088 + 32 + 12);
  const mlkemSS = ml_kem768.decapsulate(mlkemCt, serverKeypair.mlkemSecretKey);
  const xSS = x25519.getSharedSecret(serverKeypair.x25519SecretKey, ephPublic);
  const label = keyWrapLabel(contentHash, sample);
  const kek = deriveKek(mlkemSS, xSS, serverKeypair.publicKey, label);
  try {
    return await aesGcmDecrypt(kek, iv, concat(label, mlkemCt, ephPublic), body);
  } finally { kek.fill(0); }
}

// ---- WOTS verification (w=16, Keccak-256) ----
function chainStep(x, steps) {
  let v = x;
  for (let i = 0; i < steps; i++) v = keccak_256(v);
  return v;
}
function nibbles(digest) {
  const d = [];
  for (const byte of digest) { d.push(byte >> 4, byte & 0x0f); }
  let checksum = 0;
  for (const n of d) checksum += 15 - n;
  d.push((checksum >> 8) & 0x0f, (checksum >> 4) & 0x0f, checksum & 0x0f);
  return d;
}
const word = (v) => fromHex(BigInt(v).toString(16).padStart(64, "0"));
export function unlockChallenge(registry, wallet, tokenId, trackId) {
  return keccakHex(concat(
    enc.encode("BAV-UNLOCK-v1"), fromHex(registry), fromHex(wallet),
    word(tokenId), word(trackId), word(CHAIN_ID)));
}
export function wotsVerifyPkHash(signatureHex, challengeHex) {
  let sig;
  try { sig = fromHex(signatureHex); } catch { return null; }
  if (sig.length !== NUM_CHAINS * 32) return null;
  const d = nibbles(fromHex(challengeHex));
  const pk = [];
  for (let j = 0; j < NUM_CHAINS; j++)
    pk.push(chainStep(sig.subarray(j * 32, j * 32 + 32), 15 - d[j]));
  return keccakHex(concat(...pk));
}
export function verifyWotsLine({ registry, wallet, tokenId, trackId, anchoredPkHash, line }) {
  const fail = (why) => { throw new Error(`${GENERIC_PLAY}: ${why}`); };
  if (!line || typeof line !== "object")
    fail("no key line was presented — load your .bolt key file and Sync with library");
  if (String(line.tokenId) !== String(tokenId) || String(line.trackId) !== String(trackId))
    fail("the key line presented is for a different NFT — Sync with library to reprint your key file");
  if (!anchoredPkHash || eq(anchoredPkHash, ZERO_HASH))
    fail("this NFT has no anchored key pattern yet — Sync with library to anchor yours");
  if (line.pkHash && !eq(line.pkHash, anchoredPkHash))
    fail("your key line does not match this NFT's anchored pattern — Sync with library (you sync it yourself; nothing auto-syncs)");
  const challenge = unlockChallenge(registry, wallet, tokenId, trackId);
  if (line.challenge && !eq(line.challenge, challenge))
    fail("your key line is stale for this NFT — Sync with library to reprint it");
  const recovered = wotsVerifyPkHash(line.signature, challenge);
  if (!recovered || !eq(recovered, anchoredPkHash))
    fail("your key line did not verify for this NFT — Sync with library, then try again");
}

// ---- EIP-191 wallet signature recovery ----
export function recoverSigner(message, signatureHex) {
  const msg = enc.encode(message);
  const prefix = enc.encode(`\x19Ethereum Signed Message:\n${msg.length}`);
  const hash = keccak_256(concat(prefix, msg));
  const sig = fromHex(signatureHex);
  if (sig.length !== 65) throw new Error("bad signature");
  const v = sig[64];
  const recovery = v >= 27 ? v - 27 : v;
  if (recovery !== 0 && recovery !== 1) throw new Error("bad signature");
  // noble-curves 2.5 "recovered" format: recovery byte first, then r||s.
  const recovered = concat(new Uint8Array([recovery]), sig.subarray(0, 64));
  const pubCompressed = secp256k1.recoverPublicKey(recovered, hash,
    { prehash: false, format: "recovered" });
  const pub = secp256k1.Point.fromBytes(pubCompressed).toBytes(false);
  return toHex(keccak_256(pub.subarray(1)).subarray(12));
}

// ---- URI binding (identical semantics to Node server) ----
export function resolveUri(uri, pinataGateway = "https://gateway.pinata.cloud") {
  if (typeof uri !== "string") return uri;
  if (uri.startsWith("ipfs://"))
    return `${pinataGateway.replace(/\/$/, "")}/ipfs/${uri.slice("ipfs://".length)}`;
  return uri;
}
export function uriMatchesIssued(onChainUri, issuedUri) {
  if (!issuedUri) return true;
  if (!onChainUri) return false;
  const cidOf = (u) => {
    const m = String(u).match(/(?:ipfs:\/\/|\/ipfs\/)([A-Za-z0-9]+)/);
    return m ? m[1] : null;
  };
  const [a, b] = [cidOf(onChainUri), cidOf(issuedUri)];
  if (a || b) return !!a && a === b;
  const pathOf = (u) => {
    try { return new URL(u).pathname; } catch { return String(u).split("?")[0]; }
  };
  return pathOf(onChainUri) === pathOf(issuedUri);
}

// ---- Registry reads via raw JSON-RPC eth_call (real ABI, same as Node) ----
const SELECTORS = {};
for (const sig of [
  "tracks(uint256)", "profiles(address)", "fileTrack(uint256)",
  "ownerOf(uint256)", "canPlay(uint256,address)", "tokenWotsPkHash(uint256)",
  "hasHeardSample(uint256,address)", "getPlaybackData(uint256,address)",
  "getSamplePlayback(uint256,address)", "balanceOf(address)",
  "tokenOfOwnerByIndex(address,uint256)"
]) SELECTORS[sig] = toHex(keccak_256(enc.encode(sig)).subarray(0, 4));

const encUint = (v) => BigInt(v).toString(16).padStart(64, "0");
const encAddr = (a) => String(a).toLowerCase().replace(/^0x/, "").padStart(64, "0");

function decodeWords(hex) {
  const b = fromHex(hex);
  const words = [];
  for (let i = 0; i + 32 <= b.length; i += 32) words.push(b.subarray(i, i + 32));
  return { b, words };
}
const asUint = (w) => BigInt(toHex(w));
const asBool = (w) => asUint(w) !== 0n;
const asAddr = (w) => toHex(w.subarray(12));
const asHash = (w) => toHex(w);
function asString(b, w) {
  const off = Number(asUint(w));
  const len = Number(BigInt(toHex(b.subarray(off, off + 32))));
  return dec.decode(b.subarray(off + 32, off + 32 + len));
}

export function createChain({ rpcUrl, registry, fetchFn = fetch }) {
  async function call(sig, argsHex) {
    const r = await fetchFn(rpcUrl, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        jsonrpc: "2.0", id: 1, method: "eth_call",
        params: [{ to: registry, data: SELECTORS[sig] + argsHex }, "latest"]
      })
    });
    if (!r.ok) throw new Error("rpc failed");
    const out = await r.json();
    if (!out.result || out.result === "0x") throw new Error("rpc revert");
    return decodeWords(out.result);
  }
  return {
    async tracks(id) {
      const { b, words: w } = await call("tracks(uint256)", encUint(id));
      return { artist: asAddr(w[0]), mediaType: Number(asUint(w[1])),
        contentHash: asHash(w[2]), description: asString(b, w[3]),
        imageURI: asString(b, w[4]), sampleURI: asString(b, w[5]),
        mediaURI: asString(b, w[6]), price: asUint(w[7]), exists: asBool(w[8]) };
    },
    async profiles(addr) {
      const { b, words: w } = await call("profiles(address)", encAddr(addr));
      return { name: asString(b, w[0]), metadataURI: asString(b, w[1]),
        createdAt: asUint(w[2]), exists: asBool(w[3]) };
    },
    async fileTrack(id) {
      const { words: w } = await call("fileTrack(uint256)", encUint(id));
      return asUint(w[0]);
    },
    async ownerOf(id) {
      const { words: w } = await call("ownerOf(uint256)", encUint(id));
      return asAddr(w[0]);
    },
    async canPlay(id, addr) {
      const { words: w } = await call("canPlay(uint256,address)", encUint(id) + encAddr(addr));
      return asBool(w[0]);
    },
    async tokenWotsPkHash(id) {
      const { words: w } = await call("tokenWotsPkHash(uint256)", encUint(id));
      return asHash(w[0]);
    },
    async hasHeardSample(id, addr) {
      const { words: w } = await call("hasHeardSample(uint256,address)", encUint(id) + encAddr(addr));
      return asBool(w[0]);
    },
    async getPlaybackData(id, addr) {
      const { b, words: w } = await call("getPlaybackData(uint256,address)", encUint(id) + encAddr(addr));
      return { allowed: asBool(w[0]), trackId: asUint(w[1]),
        mediaType: Number(asUint(w[2])), contentHash: asHash(w[3]),
        imageURI: asString(b, w[4]), mediaURI: asString(b, w[5]),
        description: asString(b, w[6]) };
    },
    async balanceOf(addr) {
      const { words: w } = await call("balanceOf(address)", encAddr(addr));
      return asUint(w[0]);
    },
    async tokenOfOwnerByIndex(addr, index) {
      const { words: w } = await call("tokenOfOwnerByIndex(address,uint256)",
        encAddr(addr) + encUint(index));
      return asUint(w[0]);
    },
    async getSamplePlayback(id, addr) {
      const { b, words: w } = await call("getSamplePlayback(uint256,address)", encUint(id) + encAddr(addr));
      return { unlocked: asBool(w[0]), mediaType: Number(asUint(w[1])),
        contentHash: asHash(w[2]), imageURI: asString(b, w[3]),
        sampleURI: asString(b, w[4]) };
    }
  };
}

// R2 adapter: presents KV get/put interface over R2 bucket (video-sized ciphertext).
export function r2AsKv(bucket){return{
 async get(key,type){const o=await bucket.get(key);if(!o)return null;
  if(type==="json")return JSON.parse(await o.text());
  if(type==="arrayBuffer")return await o.arrayBuffer();
  return await o.text();},
 async put(key,value){await bucket.put(key,value);}
};}
export const STORAGE_USD_PER_GB_MONTH=0.05; // triple ~0.015 cost, fair scale SET 2026-12-21
export function storageChargeUsd(bytes){const gb=bytes/1e9;return Math.max(0,Math.ceil(gb-1))*STORAGE_USD_PER_GB_MONTH;} // 100GB=$4.95
// ---- KV ciphertext store (chunked; manifest written last) ----
export const KV_CHUNK_BYTES = 16 * 1024 * 1024; // under KV's 25 MiB value cap
const manifestKey = (name) => `${name}#manifest`;
const chunkKey = (name, i) => `${name}#${i}`;

export async function kvPutCipher(media, name, cipher, sha256, chunkBytes = KV_CHUNK_BYTES) {
  const existing = await media.get(manifestKey(name), "json").catch(() => null);
  if (existing && existing.sha256 === sha256 && existing.bytes === cipher.length)
    return existing; // idempotent re-upload; never rewrite identical bytes
  const chunks = Math.max(1, Math.ceil(cipher.length / chunkBytes));
  for (let i = 0; i < chunks; i++)
    await media.put(chunkKey(name, i), cipher.subarray(i * chunkBytes, (i + 1) * chunkBytes));
  const manifest = { v: 1, chunks, bytes: cipher.length, sha256 };
  await media.put(manifestKey(name), JSON.stringify(manifest));
  return manifest;
}

export async function kvGetCipher(media, name) {
  const manifest = await media.get(manifestKey(name), "json").catch(() => null);
  if (!manifest || manifest.v !== 1 || !Number.isInteger(manifest.chunks) ||
      manifest.chunks < 1 || !Number.isInteger(manifest.bytes) || manifest.bytes < 1)
    return null;
  const parts = [];
  let total = 0;
  for (let i = 0; i < manifest.chunks; i++) {
    const buf = await media.get(chunkKey(name, i), "arrayBuffer");
    if (!buf) return null; // missing chunk: fail closed, never serve partial
    const part = new Uint8Array(buf);
    parts.push(part); total += part.length;
  }
  if (total !== manifest.bytes) return null;
  const out = concat(...parts);
  if (manifest.sha256 && !eq(sha256Hex(out), manifest.sha256)) return null;
  return out;
}

// ---- Cover art (public, content-addressed; magic bytes decide type) ----
export function coverKind(bytes) {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff)
    return { ext: "jpg", type: "image/jpeg" };
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e &&
      bytes[3] === 0x47 && bytes[4] === 0x0d && bytes[5] === 0x0a &&
      bytes[6] === 0x1a && bytes[7] === 0x0a)
    return { ext: "png", type: "image/png" };
  if (bytes.length >= 12 && dec.decode(bytes.subarray(0, 4)) === "RIFF" &&
      dec.decode(bytes.subarray(8, 12)) === "WEBP")
    return { ext: "webp", type: "image/webp" };
  return null; // SVG and everything else: refused (script-carrying / unknown)
}
export function validateCover(part) {
  if (!part || typeof part !== "object" || typeof part.data !== "string")
    throw new Error("cover image data required (base64 JPG, PNG, or WebP)");
  let bytes;
  try { bytes = fromB64(part.data); } catch { bytes = new Uint8Array(0); }
  if (!bytes.length) throw new Error("cover image is empty or not valid base64");
  if (bytes.length > MAX_COVER_BYTES)
    throw new Error("cover image is over 5 MB — downscale it and retry");
  const kind = coverKind(bytes);
  if (!kind)
    throw new Error("cover image must be JPG, PNG, or WebP (checked by file contents, not name)");
  const hash = sha256Hex(bytes).slice(2);
  return { bytes, ...kind, name: `${hash}.${kind.ext}` };
}

// ---- Routes (storage: D1 records/wrapped keys/nonces, KV ciphertext) ----
// deps injectable for tests: { bav, registry, db, media, publicBaseUrl,
//   sessionSecret, sessionTtlSeconds, maxUploadBytes, serverKeyJson,
//   pinataGateway }
export function createRoutes({
  bav, registry, db, media, bucket, publicBaseUrl = "",
  sessionSecret, sessionTtlSeconds = 600, maxUploadBytes = 100e6,
  serverKeyJson, pinataGateway = "https://gateway.pinata.cloud",
  mediaChunkBytes = KV_CHUNK_BYTES,
  entryTrackId = 0, entryCreatorWallet = ""
}) {
  media = media ?? bucket; // `bucket` accepted as legacy alias for MEDIA
  if (!serverKeyJson) throw new Error("SERVER_KEY_JSON secret not set (fail-closed)");
  if (!sessionSecret) throw new Error("SESSION_SECRET secret not set (fail-closed)");
  if (!db) throw new Error("DB (D1) binding not set (fail-closed)");
  if (!media) throw new Error("MEDIA (KV) binding not set (fail-closed)");
  // Entry-gate config: designated track + sole creator bypass. Invalid
  // config fails closed at construction, never silently opens the gate.
  const entryTrack = Number(entryTrackId ?? 0);
  if (!Number.isInteger(entryTrack) || entryTrack < 0)
    throw new Error("ENTRY_TRACK_ID must be a non-negative integer (fail-closed)");
  const entryCreator = String(entryCreatorWallet ?? "").trim().toLowerCase();
  if (entryCreator && !/^0x[0-9a-f]{40}$/.test(entryCreator))
    throw new Error("ENTRY_CREATOR_WALLET must be one wallet address (fail-closed)");
  const gateConfigured = entryTrack > 0;
  const serverKeypair = parseServerKeypair(serverKeyJson);
  const serverPublicKey = serverKeypair.publicKey;
  const mediaName = (h, sample) => sample ? `${h}.sample.boltenc` : `${h}.boltenc`;

  async function readRecord(h) {
    const row = await db.prepare("SELECT * FROM records WHERE content_hash = ?")
      .bind(h).first();
    if (!row) return null;
    return {
      contentHash: row.content_hash, artist: row.artist,
      mediaURI: row.media_uri, ciphertextHash: row.ciphertext_hash,
      keyHash: row.key_hash, wrappedKey: row.wrapped_key,
      sampleURI: row.sample_uri, sampleHash: row.sample_hash,
      sampleCiphertextHash: row.sample_ciphertext_hash,
      sampleKeyHash: row.sample_key_hash, sampleWrappedKey: row.sample_wrapped_key,
      createdAt: row.created_at
    };
  }

  async function verify(b, action, id) {
    const [tag, act, mid, ts, nonce] = String(b?.message ?? "").split("|");
    if (tag !== "BAV" || act !== action || mid !== String(id) || !nonce || !b.wallet || !b.signature)
      throw new Error("bad message");
    if (!/^\d+$/.test(ts ?? "") || Math.abs(Date.now() - Number(ts)) > 60_000)
      throw new Error("stale request");
    let signer;
    try { signer = recoverSigner(b.message, b.signature); }
    catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    // Single-use nonce in D1: primary-key insert fails on replay, across
    // every Worker instance (stronger than the Node server's memory set).
    try {
      await db.prepare("INSERT INTO nonces (nonce, expires_at) VALUES (?, ?)")
        .bind(nonce, Date.now() + 120_000).run();
    } catch { throw new Error("replayed request"); }
  }

  function makeSession(scope, wallet, id) {
    const exp = Math.floor(Date.now() / 1000) + sessionTtlSeconds;
    const payload = b64url(enc.encode(JSON.stringify({
      scope, wallet: String(wallet).toLowerCase(), id: String(id),
      exp, jti: toHex(randomBytes(8)).slice(2)
    })));
    const sig = b64url(hmac(sha256, enc.encode(sessionSecret), enc.encode(payload)));
    return { sessionToken: `${payload}.${sig}`,
      expiresAt: new Date(exp * 1000).toISOString(),
      expiresInSeconds: sessionTtlSeconds };
  }

  function verifySession(token) {
    const [payload, sig] = String(token ?? "").split(".");
    if (!payload || !sig) throw new Error("bad session");
    const want = b64url(hmac(sha256, enc.encode(sessionSecret), enc.encode(payload)));
    const [a, b] = [enc.encode(sig), enc.encode(want)];
    if (a.length !== b.length) throw new Error("bad session");
    let diff = 0;
    for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
    if (diff !== 0) throw new Error("bad session");
    const claims = JSON.parse(dec.decode(fromB64url(payload)));
    if (claims.exp <= Math.floor(Date.now() / 1000)) throw new Error("session expired");
    return claims;
  }

  async function releaseKey(contentHash, record, sample) {
    const cipher = await kvGetCipher(media, mediaName(contentHash, sample));
    if (!cipher) throw new Error("ciphertext unavailable");
    const want = sample ? record.sampleCiphertextHash : record.ciphertextHash;
    if (want && !eq(sha256Hex(cipher), want)) throw new Error("ciphertext mismatch");
    const wrappedB64 = sample ? record.sampleWrappedKey : record.wrappedKey;
    if (!wrappedB64) throw new Error("no stored key");
    const key = await unwrapTrackKey(serverKeypair, fromB64(wrappedB64), contentHash, sample);
    if (key.length !== 32) throw new Error("bad stored key");
    const wantKeyHash = sample ? record.sampleKeyHash : record.keyHash;
    if (wantKeyHash && !eq(sha256Hex(key), wantKeyHash)) throw new Error("key mismatch");
    return b64(key);
  }

  async function validateCipherPart(part, plainHash, label, labelHash = plainHash) {
    if (!part || typeof part !== "object") throw new Error(`${label} ciphertext required`);
    if (part.plaintext !== undefined)
      throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
    let cipher;
    try { cipher = fromB64(part.ciphertext); } catch { cipher = new Uint8Array(0); }
    if (!isBoltencContainer(cipher))
      throw new Error(`${label} is not a .boltenc v1 container — encrypt in the app before upload`);
    if (cipher.length > maxUploadBytes + 36)
      throw new Error(`${label} is over ${Math.floor(maxUploadBytes / 1e6)} MB (upload limit)`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(plainHash ?? ""))
      throw new Error(`${label} plaintext hash (0x + 64 hex) required`);
    const ciphertextHash = sha256Hex(cipher);
    if (!eq(part.ciphertextHash ?? "", ciphertextHash))
      throw new Error(`${label} ciphertextHash does not match the uploaded ciphertext`);
    let wrapped;
    try { wrapped = fromB64(part.wrappedKey); } catch { wrapped = new Uint8Array(0); }
    if (wrapped.length !== WRAPPED_KEY_BYTES || wrapped[0] !== 2)
      throw new Error(`${label} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM}); RSA wraps are rejected`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part.keyHash ?? ""))
      throw new Error(`${label} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    let unwrapped;
    try {
      unwrapped = await unwrapTrackKey(serverKeypair, wrapped, labelHash, label === "sample");
    } catch {
      throw new Error(`${label} wrappedKey does not unwrap under the BAV-KEY-WRAP-v2 label for this contentHash`);
    }
    const wrapOk = unwrapped.length === 32 && eq(sha256Hex(unwrapped), part.keyHash);
    unwrapped.fill(0);
    if (!wrapOk) throw new Error(`${label} wrappedKey does not match keyHash`);
    return { cipher, ciphertextHash, wrapped, keyHash: String(part.keyHash).toLowerCase() };
  }

  // Entry check, fresh from chain every call: creator bypass, else the
  // wallet must currently own a copy of the designated entry track AND
  // present that copy's WOTS line aligned with its anchored pattern
  // (same machinery as play). Manual sync only — a missing/stale line
  // says so plainly; nothing auto-syncs.
  async function checkEntry(wallet, wotsLine) {
    if (!gateConfigured)
      return { allowed: true, configured: false, via: "disabled" };
    if (entryCreator && eq(wallet, entryCreator))
      return { allowed: true, configured: true, via: "creator" };
    let balance;
    try { balance = Number(await bav.balanceOf(wallet)); }
    catch { return { allowed: false, configured: true,
      reason: "the chain read failed or is still syncing — wait a minute and try again" }; }
    const scan = Math.min(balance, 1000); // app SCAN_LIMIT parity
    const ownedEntry = [];
    try {
      for (let i = 0; i < scan; i++) {
        const tokenId = await bav.tokenOfOwnerByIndex(wallet, i);
        if (Number(await bav.fileTrack(tokenId)) === entryTrack)
          ownedEntry.push(tokenId);
      }
    } catch { return { allowed: false, configured: true,
      reason: "the chain read failed or is still syncing — wait a minute and try again" }; }
    if (!ownedEntry.length)
      return { allowed: false, configured: true,
        reason: "no entry key in this wallet — Bolted is invite-only and entry is a key copy a member gifts you (it carries the 45-minute work with it); samples and the storefront stay open" };
    if (!wotsLine || typeof wotsLine !== "object")
      return { allowed: false, configured: true,
        reason: "your entry key is in this wallet, but no key line was presented — load your .bolt key file and Sync with library (you sync it yourself; nothing auto-syncs)" };
    let lastWhy = "your entry key line did not verify — Sync with library, then try again";
    for (const tokenId of ownedEntry) {
      if (String(wotsLine.tokenId) !== String(tokenId)) continue;
      try {
        const [owner, playable, anchoredPkHash] = await Promise.all([
          bav.ownerOf(tokenId), bav.canPlay(tokenId, wallet),
          bav.tokenWotsPkHash(tokenId)
        ]);
        if (!eq(owner, wallet)) { lastWhy = "the entry key is not in this wallet anymore — a member can gift you back in"; continue; }
        if (!playable) { lastWhy = "entry playback is not open for this wallet yet (profile, frozen track, or ownership check)"; continue; }
        verifyWotsLine({ registry, wallet, tokenId,
          trackId: entryTrack, anchoredPkHash, line: wotsLine });
        return { allowed: true, configured: true, via: "key",
          tokenId: Number(tokenId) };
      } catch (e) {
        lastWhy = String(e.message || e).replace(/^unlock alignment failed: /, "");
      }
    }
    if (!ownedEntry.some((t) => String(t) === String(wotsLine.tokenId)))
      lastWhy = "the key line presented is not for your entry key — Sync with library to reprint your key file";
    return { allowed: false, configured: true, reason: lastWhy };
  }
  async function requireEntry(b) {
    const gate = await checkEntry(b.wallet, b.entryWots);
    if (!gate.allowed)
      throw new Error(`entry key required: ${gate.reason}`);
    return gate;
  }

  return {
    entryConfig() {
      return { json: {
        configured: gateConfigured,
        entryTrackId: gateConfigured ? entryTrack : null,
        minutes: ENTRY_MINUTES,
        priceUsdc: ENTRY_PRICE_USDC,
        creatorWallet: entryCreator || null,
        inviteOnly: gateConfigured,
        previewOpen: true
      } };
    },

    // Signed entry check / session renewal: ownership + WOTS fresh.
    async entry(b) {
      await verify(b, "entry", gateConfigured ? entryTrack : 0);
      const gate = await checkEntry(b.wallet, b.entryWots ?? b.wots);
      return { json: {
        ...gate,
        entryTrackId: gateConfigured ? entryTrack : null,
        minutes: ENTRY_MINUTES,
        priceUsdc: ENTRY_PRICE_USDC,
        ...(gate.allowed ? makeSession("entry", b.wallet, entryTrack) : {})
      } };
    },

    serverKey() {
      return { json: {
        algorithm: WRAP_ALGORITHM,
        publicKey: b64(serverPublicKey),
        fingerprint: sha256Hex(serverPublicKey),
        wrapLabel: "BAV-KEY-WRAP-v2|<contentHash>|master (sample: |sample)"
      } };
    },

    async uploadChunk(b, raw) {
      await verify(b, "upload", b.trackId ?? 0);
      const h=String(b.contentHash??"").toLowerCase();
      if(!/^0x[0-9a-f]{64}$/.test(h)) throw new Error("bad contentHash");
      const i=Number(b.index), total=Number(b.total);
      if(!Number.isInteger(i)||!Number.isInteger(total)||i<0||i>=total||total>5000) throw new Error("bad chunk");
      let bytes; try{bytes=raw?new Uint8Array(raw):fromB64(b.data);}catch{bytes=new Uint8Array(0);}
      if(!bytes.length||bytes.length>20*1024*1024) throw new Error("chunk size");
      await media.put(`${mediaName(h,false)}#${i}`, bytes); await media.put(`${mediaName(h,false)}.bak#${i}`, bytes);
      return {json:{ok:true,index:i,total,backup:true}};
    },
    async upload(b) {
      const trackId = b.trackId ?? 0;
      await verify(b, "upload", trackId);
      await requireEntry(b); // member action; creator bypass inside
      if (b.plaintext !== undefined || b.fileBase64 !== undefined ||
          (b.sample && typeof b.sample === "string"))
        throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
      const base = publicBaseUrl.replace(/\/$/, "");
      const cover = b.cover ? validateCover(b.cover) : null;
      const storeCover = async () => {
        if (!cover) return null;
        const key = `cover/${cover.name}`;
        const existing = await media.get(key, "arrayBuffer").catch(() => null);
        if (!existing) await media.put(key, cover.bytes); // dedupe: content-addressed
        return `${base}/cover/${cover.name}`;
      };
      // Cover-only upload (replace-cover path): signed + profile + artist
      // checks identical to a master upload; no ciphertext involved.
      if (b.coverOnly) {
        if (!cover) throw new Error("cover image data required (base64 JPG, PNG, or WebP)");
        const profile = await bav.profiles(b.wallet);
        if (!profile.exists) throw new Error("no on-chain profile for this wallet");
        if (Number(trackId) !== 0) {
          const t = await bav.tracks(trackId);
          if (!t.exists || !eq(t.artist, b.wallet)) throw new Error("not this track's artist");
        }
        return { json: { imageURI: await storeCover() } };
      }
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      let chunkedMaster=null;
      if (b.chunked) {
        const total=Number(b.chunked.total);
        let seen=0, first=null;
        for(let i=0;i<total;i++){const buf=await media.get(`${mediaName(contentHash,false)}#${i}`,"arrayBuffer").catch(()=>null);
          if(!buf) throw new Error(`missing chunk ${i} — resume upload`); if(i===0)first=buf; seen+=buf.byteLength;}
        if(seen!==Number(b.chunked.bytes)) throw new Error("chunk bytes mismatch — resume upload");
        const head=new Uint8Array(first).subarray(0,64);
        if(!isBoltencContainer(head)) throw new Error("master is not a .boltenc v1 container");
        const _uw=await unwrapTrackKey(serverKeypair,fromB64(b.wrappedKey),contentHash,false).catch(()=>null);
        if(!_uw||_uw.length!==32||!eq(sha256Hex(_uw),b.keyHash)) throw new Error("wrappedKey does not match keyHash");
        _uw.fill(0);
        // manifest commit: pieces already storage, no assembly in memory
        await media.put(`${mediaName(contentHash,false)}#manifest`, JSON.stringify({v:1,chunks:total,bytes:Number(b.chunked.bytes||0),sha256:b.ciphertextHash})); await media.put(`${mediaName(contentHash,false)}.bak#manifest`, JSON.stringify({v:1,chunks:total,bytes:Number(b.chunked.bytes||0),sha256:b.ciphertextHash}));
        chunkedMaster={cipher:new Uint8Array(0),ciphertextHash:String(b.ciphertextHash).toLowerCase(),
          wrapped:fromB64(b.wrappedKey),keyHash:String(b.keyHash).toLowerCase()};
      }
      const master = chunkedMaster ?? await validateCipherPart(b, contentHash, "master");
      const sample = b.sample
        ? { ...await validateCipherPart(b.sample, b.sample.sampleHash, "sample", contentHash),
            sampleHash: String(b.sample.sampleHash).toLowerCase() }
        : null;

      const profile = await bav.profiles(b.wallet);
      if (!profile.exists) throw new Error("no on-chain profile for this wallet");

      if (Number(trackId) !== 0) {
        const t = await bav.tracks(trackId);
        if (!t.exists || !eq(t.artist, b.wallet)) throw new Error("not this track's artist");
        if (!eq(t.contentHash, contentHash))
          throw new Error("contentHash does not match on-chain contentHash");
      }

      let record = await readRecord(contentHash);
      if (record && !eq(record.artist, b.wallet))
        throw new Error("upload rejected");
      const alreadyStored = !!record;

      if (!record) {
        // Ciphertext to KV first (manifest last); D1 record insert is the
        // commit point. If the insert races a duplicate, the existing
        // record wins (key never rotates — copies already sold must stay
        // decryptable).
        if(!chunkedMaster) await kvPutCipher(media, mediaName(contentHash, false), master.cipher, master.ciphertextHash, mediaChunkBytes);
        const mediaURI = `${base}/media/${mediaName(contentHash, false)}`;
        await db.prepare(
          `INSERT OR IGNORE INTO records
           (content_hash, artist, media_uri, ciphertext_hash, key_hash,
            wrapped_key, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?)`)
          .bind(contentHash, String(b.wallet).toLowerCase(), mediaURI,
            master.ciphertextHash, master.keyHash, b64(master.wrapped),
            new Date().toISOString()).run();
        record = await readRecord(contentHash);
        if (!record || !eq(record.artist, b.wallet)) throw new Error("upload rejected");
      }
      if (sample && !eq(record.sampleHash ?? "", sample.sampleHash)) {
        await kvPutCipher(media, mediaName(contentHash, true),
          sample.cipher, sample.ciphertextHash, mediaChunkBytes);
        const sampleURI = `${base}/media/${mediaName(contentHash, true)}`;
        await db.prepare(
          `UPDATE records SET sample_uri = ?, sample_hash = ?,
             sample_ciphertext_hash = ?, sample_key_hash = ?,
             sample_wrapped_key = ? WHERE content_hash = ?`)
          .bind(sampleURI, sample.sampleHash, sample.ciphertextHash,
            sample.keyHash, b64(sample.wrapped), contentHash).run();
        record = await readRecord(contentHash);
      }
      return { json: {
        contentHash,
        imageURI: await storeCover(),
        mediaURI: record.mediaURI,
        sampleURI: record.sampleURI,
        sampleHash: record.sampleHash,
        alreadyStored,
        nextStep: Number(trackId) === 0
          ? "register with createTrack(mediaType, contentHash, description, imageURI, sampleURI, mediaURI, price)"
          : "if these URIs differ from the track's, record them with updateTrackURIs(trackId, imageURI, sampleURI, mediaURI)"
      } };
    },

    async play(b) {
      await verify(b, "play", b.tokenId);
      await requireEntry(b); // every entry/session renewal, fresh
      const fail = (why) => { throw new Error(why ? `${GENERIC_PLAY}: ${why}` : GENERIC_PLAY); };
      if (!b.wots)
        fail("no key line was presented — load your .bolt key file and Sync with library");
      let data, owner, playable, anchoredPkHash, trackId;
      try {
        [data, owner, playable, anchoredPkHash, trackId] = await Promise.all([
          bav.getPlaybackData(b.tokenId, b.wallet),
          bav.ownerOf(b.tokenId),
          bav.canPlay(b.tokenId, b.wallet),
          bav.tokenWotsPkHash(b.tokenId),
          bav.fileTrack(b.tokenId)
        ]);
      } catch { fail("the chain read failed or is still syncing — wait a minute and try again"); }
      if (!trackId || String(trackId) === "0" || String(data.trackId) !== String(trackId))
        fail("this NFT is not linked to a track here");
      if (!eq(owner, b.wallet))
        fail("this NFT is not in your wallet — only the current owner can play it");
      if (!data.allowed || !playable)
        fail("playback is not open for this wallet yet (profile, frozen track, or ownership check)");
      if (!data.mediaURI || !data.contentHash || eq(data.contentHash, ZERO_HASH))
        fail("this track has no locked media registered");
      verifyWotsLine({
        registry, wallet: b.wallet, tokenId: b.tokenId,
        trackId, anchoredPkHash, line: b.wots
      });
      const contentHash = String(data.contentHash).toLowerCase();
      const record = await readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash))
        fail("the locked media is still syncing to the key server — wait a minute and try again");
      let track;
      try { track = await bav.tracks(trackId); }
      catch { fail("the chain read failed or is still syncing — wait a minute and try again"); }
      if (!track.exists || !eq(track.artist, record.artist) ||
          !eq(track.contentHash, contentHash) ||
          !uriMatchesIssued(data.mediaURI, record.mediaURI))
        fail("the track's registered media does not match the key server record");
      let key;
      try { key = await releaseKey(contentHash, record, false); }
      catch { fail("the locked media is still syncing to the key server — wait a minute and try again"); }
      return { json: {
        key,
        url: resolveUri(data.mediaURI, pinataGateway),
        mediaURI: data.mediaURI,
        contentHash,
        trackId: Number(trackId),
        tokenId: Number(b.tokenId),
        mediaType: Number(data.mediaType),
        format: "boltenc-v1",
        ...makeSession("play", b.wallet, b.tokenId)
      } };
    },

    async sample(b) {
      await verify(b, "sample", b.trackId);
      const fail = (why) => { throw new Error(why ? `${GENERIC_SAMPLE}: ${why}` : GENERIC_SAMPLE); };
      let t, profile, heard, playback;
      try {
        [t, profile, heard, playback] = await Promise.all([
          bav.tracks(b.trackId),
          bav.profiles(b.wallet),
          bav.hasHeardSample(b.trackId, b.wallet),
          bav.getSamplePlayback(b.trackId, b.wallet)
        ]);
      } catch { fail("the chain read failed or is still syncing — wait a minute and try again"); }
      if (!t.exists) fail("this track was not found on-chain yet — it may still be syncing");
      if (!profile.exists) fail("no on-chain profile for this wallet yet");
      const entitled = heard || eq(t.artist, b.wallet);
      if (!entitled || !playback.unlocked)
        fail("the sample is not unlocked for this wallet yet (artist, or the one-time sample fee)");
      if (!playback.sampleURI) fail("this track has no sample registered");
      if (!eq(playback.contentHash, t.contentHash))
        fail("the track's registered sample does not match the key server record");

      const contentHash = String(t.contentHash).toLowerCase();
      const record = await readRecord(contentHash);
      let key = null;
      if (/\.boltenc($|\?)/i.test(playback.sampleURI) && !record?.sampleURI)
        fail("the sample is still syncing to the key server — wait a minute and try again");
      if (record?.sampleURI && /\.boltenc($|\?)/i.test(playback.sampleURI)) {
        if (!eq(t.artist, record.artist) ||
            !uriMatchesIssued(playback.sampleURI, record.sampleURI))
          fail("the track's registered sample does not match the key server record");
        try { key = await releaseKey(contentHash, record, true); }
        catch { fail("the sample is still syncing to the key server — wait a minute and try again"); }
      }
      return { json: {
        key,
        url: resolveUri(playback.sampleURI, pinataGateway),
        sampleURI: playback.sampleURI,
        trackId: Number(b.trackId),
        mediaType: Number(playback.mediaType),
        contentHash,
        sampleHash: record?.sampleHash ?? null,
        format: key ? "boltenc-v1" : "plain",
        ...makeSession("sample", b.wallet, b.trackId)
      } };
    },

    async session(b) {
      const claims = verifySession(b.sessionToken);
      return { json: {
        valid: true, scope: claims.scope, wallet: claims.wallet, id: claims.id,
        expiresAt: new Date(claims.exp * 1000).toISOString()
      } };
    },

    async cover(name) {
      const m = String(name).match(/^([0-9a-f]{64})\.(jpg|png|webp)$/);
      if (!m) throw new Error("not found");
      const buf = await media.get(`cover/${m[1]}.${m[2]}`, "arrayBuffer");
      if (!buf) throw new Error("not found");
      const raw = new Uint8Array(buf);
      const kind = coverKind(raw);
      if (!kind || kind.ext !== m[2] || !eq(sha256Hex(raw).slice(2), m[1]))
        throw new Error("not found"); // stored bytes must match their address
      return { raw, type: kind.type, headers: {
        "X-Content-Type-Options": "nosniff",
        "Cache-Control": "public, max-age=31536000, immutable"
      } };
    },

    async media(name) {
      const m = String(name).match(/^(0x[0-9a-fA-F]{64})(\.sample)?\.boltenc$/);
      if (!m) throw new Error("not found");
      const raw = await kvGetCipher(media, mediaName(m[1].toLowerCase(), !!m[2]));
      if (!raw) throw new Error("not found");
      return { raw, type: "application/octet-stream" };
    }
  };
}

// ---- Worker entry ----
export default {
  async fetch(request, env) {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "Content-Type, X-BAV-Wallet, X-BAV-Track-Id, X-BAV-Content-Hash, X-BAV-Index, X-BAV-Total, X-BAV-Message, X-BAV-Signature",
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS"
    };
    const end = (code, body, type = "text/plain", extraHeaders = {}) =>
      new Response(body, { status: code,
        headers: { ...cors, "Content-Type": type, ...extraHeaders } });
    try {
      if (request.method === "OPTIONS")
        return new Response(null, { status: 204, headers: cors });
      const url = new URL(request.url);
      const routes = createRoutes({
        bav: createChain({ rpcUrl: env.RPC_URL, registry: env.BAV_ADDRESS }),
        registry: env.BAV_ADDRESS,
        db: env.DB, media: env.MEDIA_R2 ? r2AsKv(env.MEDIA_R2) : env.MEDIA,
        publicBaseUrl: env.PUBLIC_BASE_URL || url.origin,
        sessionSecret: env.SESSION_SECRET,
        sessionTtlSeconds: Number(env.SESSION_TTL_SECONDS || 600),
        maxUploadBytes: Number(env.MAX_UPLOAD_BYTES || 2e9),
        serverKeyJson: env.SERVER_KEY_JSON,
        pinataGateway: env.PINATA_GATEWAY || "https://gateway.pinata.cloud",
        entryTrackId: env.ENTRY_TRACK_ID || 0,
        entryCreatorWallet: env.ENTRY_CREATOR_WALLET || ""
      });
      if (request.method === "GET" && url.pathname === "/entry")
        return end(200, JSON.stringify(routes.entryConfig().json), "application/json");
      if (request.method === "GET" && url.pathname === "/server-key")
        return end(200, JSON.stringify(routes.serverKey().json), "application/json");
      if (request.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = await routes.media(decodeURIComponent(url.pathname.slice("/media/".length)));
        return end(200, out.raw, out.type, out.headers);
      }
      if (request.method === "GET" && url.pathname.startsWith("/cover/")) {
        const out = await routes.cover(decodeURIComponent(url.pathname.slice("/cover/".length)));
        return end(200, out.raw, out.type, out.headers);
      }
      const name = url.pathname.slice(1);
      if (request.method !== "POST" || !routes[name] ||
          name === "media" || name === "cover" || name === "serverKey" ||
          name === "entryConfig")
        return end(404, "not found");
      const isRawChunk = name === "uploadChunk" && (request.headers.get("content-type") || "").includes("application/octet-stream"); const hdr = (n) => request.headers.get(n) || ""; let rawMsg = hdr("x-bav-message"); try { rawMsg = decodeURIComponent(rawMsg); } catch {} const body = isRawChunk ? { wallet: hdr("x-bav-wallet"), trackId: hdr("x-bav-track-id"), contentHash: hdr("x-bav-content-hash"), index: hdr("x-bav-index"), total: hdr("x-bav-total"), message: rawMsg, signature: hdr("x-bav-signature") } : await request.json(); const out = await routes[name](body, isRawChunk ? await request.arrayBuffer() : undefined);
      // raw octet-stream chunk dispatched above; JSON routes unchanged
      return out.json
        ? end(200, JSON.stringify(out.json), "application/json")
        : end(200, out.raw, out.type, out.headers);
    } catch (e) {
      return end(400, e.message || "error");
    }
  }
};
