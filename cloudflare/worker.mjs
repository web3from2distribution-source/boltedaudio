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
// no expiry). New ciphertext goes to R2 (binding MEDIA_R2, bucket
// bav-media-r2) as one multipart object plus a .bak double-back object,
// with a small manifest written last as the commit point; GET /media/*
// streams the object body, never assembling it in the isolate. Legacy
// ciphertext/covers already in KV (binding MEDIA) stay readable through
// the KV fallback, so enabling R2 orphans nothing. mediaURI stays an
// https URL on this Worker's own origin, which uriMatchesIssued binds by
// path exactly as the Node server did. Ciphertext is useless without the
// key, so public serving is fine.
//
// Crypto preserved byte-for-byte: ML-KEM-768 + X25519 hybrid wrap
// (BAV-KEY-WRAP-v2 labels), AES-256-GCM .boltenc v1 (legacy, readable)
// and v2 (per-piece GCM, streaming; docs/encryption-format.md), WOTS w=16 alignment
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
export const BOLTENC_V2_HEADER_LEN = 64;
export const STREAM_PIECE_PLAIN_BYTES = 5 * 1024 * 1024;
export const MAX_SAMPLE_BYTES = 100_000_000;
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

// ---- .boltenc containers (shape validation only; server has no plaintext) ----
// v1: 20-byte header, one whole-file GCM body (legacy, still playable).
// v2: 64-byte header, then per-piece GCM bodies. Header layout:
//   0 magic "BOLT" | 4 version=2 | 5 reserved | 6 headerLen u16BE=64
//   8 baseIV(12) | 20 piecePlainBytes u32BE | 24 totalPieces u32BE
//   28 plainBytes u64BE | 36 reserved zeros(28)
// Piece i nonce = baseIV with last u32 XOR i; AAD = header || u32BE(i)
// || u32BE(totalPieces) || finalFlag(0|1). Piece 0 on the wire/storage
// is header || cipher0; later pieces are cipher only (plain+16 tag).
// R2 multipart requires every non-trailing part to have the SAME length
// (error 10048 otherwise), so sizing flag header[5]=1 shortens piece 0's
// plaintext by the 64-byte header: every non-trailing part is then
// piecePlainBytes+16. Flag 0 is the legacy equal-plaintext sizing
// (readable, but its part 1 was 64 bytes longer and R2 refused to
// complete any upload of 3+ pieces).
export function isBoltencContainer(buf) {
  return buf instanceof Uint8Array && buf.length >= BOLTENC_HEADER_LEN + 16 &&
    dec.decode(buf.subarray(0, 4)) === "BOLT" &&
    ((buf[4] === 1 && buf[5] === 0 && ((buf[6] << 8) | buf[7]) === BOLTENC_HEADER_LEN) ||
     (buf[4] === 2 && (buf[5] === 0 || buf[5] === 1) &&
      ((buf[6] << 8) | buf[7]) === BOLTENC_V2_HEADER_LEN));
}
const u32be = (b, o) => ((b[o] << 24) >>> 0) + (b[o + 1] << 16) + (b[o + 2] << 8) + b[o + 3];
export const streamTotalPieces = (plainBytes) =>
  plainBytes <= STREAM_PIECE_PLAIN_BYTES - BOLTENC_V2_HEADER_LEN ? 1
    : 1 + Math.ceil((plainBytes -
        (STREAM_PIECE_PLAIN_BYTES - BOLTENC_V2_HEADER_LEN)) /
        STREAM_PIECE_PLAIN_BYTES);
export const streamPiecePlainBytes = (plainBytes, i) => i === 0
  ? Math.min(STREAM_PIECE_PLAIN_BYTES - BOLTENC_V2_HEADER_LEN, plainBytes)
  : Math.min(STREAM_PIECE_PLAIN_BYTES, plainBytes -
      (STREAM_PIECE_PLAIN_BYTES - BOLTENC_V2_HEADER_LEN) -
      (i - 1) * STREAM_PIECE_PLAIN_BYTES);
export function parseBoltencV2Header(buf) {
  if (!(buf instanceof Uint8Array) || buf.length < BOLTENC_V2_HEADER_LEN ||
      dec.decode(buf.subarray(0, 4)) !== "BOLT" || buf[4] !== 2 ||
      (buf[5] !== 0 && buf[5] !== 1) ||
      ((buf[6] << 8) | buf[7]) !== BOLTENC_V2_HEADER_LEN)
    return null;
  const piecePlainBytes = u32be(buf, 20), totalPieces = u32be(buf, 24);
  const plainBytes = Number((BigInt(u32be(buf, 28)) << 32n) | BigInt(u32be(buf, 32)));
  const sizing = buf[5];
  const wantTotal = sizing === 1 ? streamTotalPieces(plainBytes)
    : Math.ceil(plainBytes / piecePlainBytes);
  if (piecePlainBytes !== STREAM_PIECE_PLAIN_BYTES || totalPieces < 1 ||
      !Number.isSafeInteger(plainBytes) || plainBytes < 1 ||
      totalPieces !== wantTotal)
    return null;
  return { piecePlainBytes, totalPieces, plainBytes, sizing,
    containerBytes: BOLTENC_V2_HEADER_LEN + plainBytes + 16 * totalPieces };
}
// New uploads only (sizing 1): every non-trailing part is exactly
// STREAM_PIECE_PLAIN_BYTES + 16, satisfying R2 multipart.
export const streamPieceWireBytes = (plainBytes, totalPieces, i) =>
  streamPiecePlainBytes(plainBytes, i) + 16 +
  (i === 0 ? BOLTENC_V2_HEADER_LEN : 0);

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

export const DEFAULT_RPC_URLS = [
  "https://polygon-bor-rpc.publicnode.com",
  "https://polygon-rpc.com",
  "https://polygon.llamarpc.com"
];
export function createChain({ rpcUrl, rpcUrls, registry, fetchFn = fetch,
  rpcRetryDelaysMs = [300, 900] }) {
  // One throttled/down public RPC must not block an upload session
  // ("rpc failed" killed a retry 2026-12-22): try every configured
  // endpoint, then retry the list with backoff. Still fail-closed —
  // a result is only accepted from a real eth_call response.
  const urls = [...new Set([rpcUrl, ...(rpcUrls ?? []),
    ...DEFAULT_RPC_URLS].filter(Boolean))];
  async function call(sig, argsHex) {
    let lastErr = new Error("rpc failed");
    for (let round = 0; round <= rpcRetryDelaysMs.length; round++) {
      for (const url of urls) {
        try {
          const r = await fetchFn(url, {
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
        } catch (e) { lastErr = e; }
      }
      if (round < rpcRetryDelaysMs.length && rpcRetryDelaysMs[round] > 0)
        await new Promise((res) => setTimeout(res, rpcRetryDelaysMs[round]));
    }
    throw lastErr;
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
 async put(key,value){await bucket.put(key,value);},
 async delete(key){await bucket.delete(key);}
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
  for (let i = 0; i < chunks; i++) {
    const part = cipher.subarray(i * chunkBytes, (i + 1) * chunkBytes);
    await media.put(chunkKey(name, i), part);
    await media.put(`${name}.bak#${i}`, part); // double-back copy
  }
  const manifest = { v: 1, chunks, bytes: cipher.length, sha256 };
  await media.put(manifestKey(name), JSON.stringify(manifest));
  await media.put(`${name}.bak#manifest`, JSON.stringify(manifest));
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

// Manifest lookup across primary (R2) then legacy (KV), incl. .bak slot.
// Returns { manifest, store, bak } or null; never reads ciphertext.
export async function readManifest(primary, legacy, name) {
  for (const store of [primary, legacy]) {
    if (!store) continue;
    for (const bak of [false, true]) {
      const m = await store.get(bak ? `${name}.bak#manifest` : manifestKey(name), "json")
        .catch(() => null);
      if (m && (m.v === 1 || m.v === 2) && Number.isInteger(m.bytes) && m.bytes > 0)
        return { manifest: m, store, bak };
    }
  }
  return null;
}
// Stream ciphertext without assembling it: v2 = one R2 object body;
// v1 legacy = sequential KV/R2 chunks pulled one at a time. A missing
// chunk errors the stream (fail closed, never a silent partial file —
// the player's per-piece GCM tags + plaintext hash also refuse it).
export async function streamCipher(primary, legacy, r2, name) {
  const found = await readManifest(primary, legacy, name);
  if (!found) return null;
  const { manifest, store, bak } = found;
  if (manifest.v === 2) {
    if (!r2) return null;
    const obj = await r2.get(bak ? `${name}.bak` : name).catch(() => null) ??
      await r2.get(bak ? name : `${name}.bak`).catch(() => null);
    if (!obj || obj.size !== manifest.bytes) return null;
    return { stream: obj.body, bytes: manifest.bytes, manifest };
  }
  if (!Number.isInteger(manifest.chunks) || manifest.chunks < 1) return null;
  if (manifest.bytes <= 32 * 1024 * 1024) {
    // Legacy beta-sized v1: whole-verify (missing chunk / tampered
    // manifest hash fail closed) before serving a byte.
    const raw = await kvGetCipher(store, bak ? `${name}.bak` : name);
    if (!raw) return null;
    return { stream: new Response(raw).body, bytes: raw.length, manifest };
  }
  let i = 0, seen = 0;
  const stream = new ReadableStream({
    async pull(controller) {
      if (i >= manifest.chunks) {
        if (seen !== manifest.bytes) controller.error(new Error("ciphertext truncated"));
        else controller.close();
        return;
      }
      const buf = await store.get(bak ? `${name}.bak#${i}` : chunkKey(name, i), "arrayBuffer")
        .catch(() => null);
      if (!buf) { controller.error(new Error("ciphertext chunk missing")); return; }
      i++; seen += buf.byteLength;
      controller.enqueue(new Uint8Array(buf));
    }
  });
  return { stream, bytes: manifest.bytes, manifest };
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
  bav, registry, db, media, legacyMedia = null, r2 = null, bucket, publicBaseUrl = "",
  sessionSecret, sessionTtlSeconds = 600, maxUploadBytes = 100e6,
  serverKeyJson, pinataGateway = "https://gateway.pinata.cloud",
  mediaChunkBytes = KV_CHUNK_BYTES,
  entryTrackId = 0, entryCreatorWallet = "", keyReleaseIncidentPaused = false
}) {
  media = media ?? bucket; // `bucket` accepted as legacy alias for MEDIA
  if (!serverKeyJson) throw new Error("SERVER_KEY_JSON secret not set (fail-closed)");
  if (!sessionSecret) throw new Error("SESSION_SECRET secret not set (fail-closed)");
  if (!db) throw new Error("DB (D1) binding not set (fail-closed)");
  if (!media) throw new Error("MEDIA_R2/MEDIA binding not set (fail-closed)");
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
  const storeGet = async (key, type) =>
    await media.get(key, type).catch(() => null) ??
    (legacyMedia ? await legacyMedia.get(key, type).catch(() => null) : null);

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
    if (!/^\d+$/.test(ts ?? "") || Math.abs(Date.now() - Number(ts)) > 300_000)
      throw new Error("stale request");
    let signer;
    try { signer = recoverSigner(b.message, b.signature); }
    catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    // Single-use nonce in D1: primary-key insert fails on replay, across
    // every Worker instance (stronger than the Node server's memory set).
    try {
      await db.prepare("INSERT INTO nonces (nonce, expires_at) VALUES (?, ?)")
        .bind(nonce, Date.now() + 600_000).run();
    } catch { throw new Error("replayed request"); }
  }

  function makeSession(scope, wallet, id, extra = {}, ttl = sessionTtlSeconds) {
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const payload = b64url(enc.encode(JSON.stringify({
      scope, wallet: String(wallet).toLowerCase(), id: String(id),
      exp, jti: toHex(randomBytes(8)).slice(2), ...extra
    })));
    const sig = b64url(hmac(sha256, enc.encode(sessionSecret), enc.encode(payload)));
    return { sessionToken: `${payload}.${sig}`,
      expiresAt: new Date(exp * 1000).toISOString(),
      expiresInSeconds: ttl };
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

  // Named incident lever (Exodus re-review item 1): a key-server/contract
  // exploit pause is this explicit operator switch, never track freeze.
  // Freeze/pause/delist stop new commerce and never revoke paid playback;
  // this switch stops ALL key release until the operator clears it.
  async function releaseKey(contentHash, record, sample) {
    if (keyReleaseIncidentPaused)
      throw new Error("key release paused for a security incident — owned copies are not revoked; try again after the incident clears");
    // Existence + manifest binding only: ciphertext may be 1.55 GB and is
    // never assembled here. Integrity is enforced by the player's
    // per-piece GCM tags and plaintext-hash check before playback.
    const found = await readManifest(media, legacyMedia, mediaName(contentHash, sample));
    if (!found) throw new Error("ciphertext unavailable");
    const want = sample ? record.sampleCiphertextHash : record.ciphertextHash;
    if (want && found.manifest.sha256 && !eq(found.manifest.sha256, want))
      throw new Error("ciphertext mismatch");
    if (found.manifest.v === 1 && found.manifest.bytes <= 32 * 1024 * 1024) {
      const raw = await kvGetCipher(found.store,
        found.bak ? `${mediaName(contentHash, sample)}.bak` : mediaName(contentHash, sample));
      if (!raw) throw new Error("ciphertext unavailable");
      if (want && !eq(sha256Hex(raw), want)) throw new Error("ciphertext mismatch");
    }
    if (found.manifest.v === 2 && r2) {
      const name = mediaName(contentHash, sample);
      const head = await r2.head(name).catch(() => null) ??
        await r2.head(`${name}.bak`).catch(() => null);
      if (!head || head.size !== found.manifest.bytes)
        throw new Error("ciphertext unavailable");
    }
    const wrappedB64 = sample ? record.sampleWrappedKey : record.wrappedKey;
    if (!wrappedB64) throw new Error("no stored key");
    const key = await unwrapTrackKey(serverKeypair, fromB64(wrappedB64), contentHash, sample);
    if (key.length !== 32) throw new Error("bad stored key");
    const wantKeyHash = sample ? record.sampleKeyHash : record.keyHash;
    if (wantKeyHash && !eq(sha256Hex(key), wantKeyHash)) throw new Error("key mismatch");
    return { key: b64(key), format: found.manifest.v === 2 ? "boltenc-v2" : "boltenc-v1" };
  }

  async function validateCipherPart(part, plainHash, label, labelHash = plainHash) {
    if (!part || typeof part !== "object") throw new Error(`${label} ciphertext required`);
    if (part.plaintext !== undefined)
      throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
    let cipher;
    try { cipher = fromB64(part.ciphertext); } catch { cipher = new Uint8Array(0); }
    if (!isBoltencContainer(cipher) || cipher[4] !== 1)
      throw new Error(`${label} is not a .boltenc v1 container — encrypt in the app before upload (v2 uses the streaming session)`);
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
        if (!playable) { lastWhy = "entry playback is not open for this wallet yet (profile, anchor, or ownership check; pause/freeze/delist never revoke a paid key)"; continue; }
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

  // ---- Streaming v2 upload (one wallet signature per upload session) ----
  const UPLOAD_SESSION_TTL = 6 * 3600; // a 1.55 GB upload may take a while
  function checkStreamDescriptor(d, role) {
    const plainBytes = Number(d?.plainBytes), totalPieces = Number(d?.totalPieces);
    const cap = role === "sample" ? MAX_SAMPLE_BYTES : maxUploadBytes;
    if (!Number.isSafeInteger(plainBytes) || plainBytes < 1 || plainBytes > cap)
      throw new Error(`${role} is over ${Math.floor(cap / 1e6)} MB (upload limit)`);
    if (totalPieces !== streamTotalPieces(plainBytes))
      throw new Error("bad piece count");
    return { plainBytes, totalPieces };
  }
  // Partial-upload state (multipart IDs + stored etags) persisted
  // server-side so a retry reuses the SAME R2 multipart uploads
  // instead of orphaning the stored pieces and starting over.
  const uploadStateKey = (contentHash, role) =>
    `upload-state/${contentHash}.${role}.json`;
  async function readUploadState(contentHash, role) {
    return await media.get(uploadStateKey(contentHash, role), "json")
      .catch(() => null);
  }
  async function writeUploadState(contentHash, role, state) {
    await media.put(uploadStateKey(contentHash, role), JSON.stringify(state))
      .catch(() => {});
  }
  // Duplicate-tab race fix (Exodus residual): part etags are recorded
  // under ONE KEY PER PART, never by read-modify-write of a shared parts
  // array. Two tabs uploading different pieces concurrently write
  // different keys, so neither can erase the other's record — across
  // isolates too, where an in-memory lock cannot reach. Same-part
  // duplicates carry identical bytes under one session, hence identical
  // etags. Legacy bound.parts (pre-fix in-flight uploads) are merged
  // read-only; per-part records win.
  const uploadPartKey = (contentHash, role, sessionId, partNumber) =>
    `upload-part/${contentHash}.${role}/${sessionId}/${partNumber}.json`;
  async function readUploadParts(contentHash, role, sessionId, totalPieces, legacyParts) {
    const byNumber = new Map();
    for (const x of Array.isArray(legacyParts) ? legacyParts : [])
      if (Number.isInteger(x?.partNumber) && x.etag) byNumber.set(x.partNumber, x);
    if (sessionId) {
      const recs = await Promise.all(Array.from({ length: totalPieces }, (_, i) =>
        media.get(uploadPartKey(contentHash, role, sessionId, i + 1), "json")
          .catch(() => null)));
      for (const rec of recs)
        if (rec && Number.isInteger(rec.partNumber) && rec.etag)
          byNumber.set(rec.partNumber, rec);
    }
    return [...byNumber.values()].sort((a, b) => a.partNumber - b.partNumber);
  }
  async function deleteUploadParts(contentHash, role, sessionId, totalPieces) {
    if (!sessionId || !media.delete) return;
    await Promise.all(Array.from({ length: totalPieces }, (_, i) =>
      media.delete(uploadPartKey(contentHash, role, sessionId, i + 1))
        .catch(() => {})));
  }
  // In-isolate serialization as a second layer: chunks for one session
  // run one at a time where they land in the same isolate.
  const uploadChunkLocks = new Map();
  function withUploadChunkLock(key, fn) {
    const prior = uploadChunkLocks.get(key) ?? Promise.resolve();
    const run = prior.then(fn, fn);
    const tail = run.then(() => {}, () => {});
    uploadChunkLocks.set(key, tail);
    tail.then(() => { if (uploadChunkLocks.get(key) === tail) uploadChunkLocks.delete(key); });
    return run;
  }
  async function abortUploadState(name, state) {
    // Orphan cleanup: abort incomplete multipart uploads we replace.
    if (!r2 || !state) return;
    for (const [key, id] of [[name, state.uploadId],
        [`${name}.bak`, state.bakUploadId]])
      if (id) try {
        await r2.resumeMultipartUpload(key, id).abort();
      } catch { /* already completed/aborted — nothing to clean */ }
  }
  async function openStreamSession(wallet, contentHash, role, d, record) {
    const { plainBytes, totalPieces } = checkStreamDescriptor(d, role);
    const name = mediaName(contentHash, role === "sample");
    const sampleHash = d.sampleHash ? String(d.sampleHash).toLowerCase() : null;
    const already = role === "master"
      ? !!record
      : !!(record && d.sampleHash && eq(record.sampleHash ?? "", d.sampleHash));
    if (already) {
      const stale = await readUploadState(contentHash, role);
      await abortUploadState(name, stale);
      await deleteUploadParts(contentHash, role, stale?.sessionId,
        Number(stale?.totalPieces) || 0);
      await media.delete?.(uploadStateKey(contentHash, role)).catch?.(() => {});
      return { alreadyStored: true, totalPieces, plainBytes,
        ...makeSession("upload", wallet, 0, { contentHash, role, plainBytes,
          totalPieces, alreadyStored: true, sampleHash },
          UPLOAD_SESSION_TTL) };
    }
    const prior = await readUploadState(contentHash, role);
    // sizing: legacy (pre-fix) state holds an oversized part 1 that R2
    // will never complete; never reuse it — abort and start clean.
    const reusable = prior && prior.sizing === 1 &&
      eq(prior.wallet ?? "", wallet) &&
      prior.plainBytes === plainBytes && prior.totalPieces === totalPieces &&
      (prior.sampleHash ?? null) === sampleHash &&
      Date.now() - Number(prior.updatedAt ?? 0) < UPLOAD_SESSION_TTL * 1000 &&
      (!r2 || (prior.uploadId && prior.bakUploadId));
    let uploadId = null, bakUploadId = null, storedParts = [];
    // Resume binding: one sessionId per multipart pair. Parts/etags are
    // valid only under the sessionId+uploadIds that stored them.
    let sessionId = reusable && prior.sessionId ? prior.sessionId
      : (globalThis.crypto?.randomUUID ? crypto.randomUUID()
        : `${Date.now()}-${Math.random().toString(16).slice(2)}`);
    if (reusable) {
      uploadId = prior.uploadId; bakUploadId = prior.bakUploadId;
      storedParts = await readUploadParts(contentHash, role, sessionId,
        totalPieces, prior.parts);
    } else {
      if (prior) {
        await abortUploadState(name, prior);
        await deleteUploadParts(contentHash, role, prior.sessionId,
          Number(prior.totalPieces) || 0);
      }
      if (r2) {
        uploadId = (await r2.createMultipartUpload(name)).uploadId;
        bakUploadId = (await r2.createMultipartUpload(`${name}.bak`)).uploadId;
      }
    }
    await writeUploadState(contentHash, role, {
      wallet: String(wallet).toLowerCase(), plainBytes, totalPieces,
      sizing: 1,
      sampleHash, uploadId, bakUploadId, sessionId, parts: storedParts,
      updatedAt: Date.now()
    });
    return { alreadyStored: false, totalPieces, plainBytes,
      resumed: !!reusable, storedParts, uploadId, bakUploadId, sessionId,
      storage: r2 ? "r2-multipart" : "kv-pieces",
      ...makeSession("upload", wallet, 0, { contentHash, role, plainBytes,
        totalPieces, uploadId, bakUploadId, sessionId, sampleHash },
        UPLOAD_SESSION_TTL) };
  }
  function uploadClaims(token, wallet, contentHash, role) {
    const c = verifySession(token);
    if (c.scope !== "upload" || !eq(c.wallet, wallet) ||
        !eq(c.contentHash, contentHash) || (role && c.role !== role))
      throw new Error("bad upload session");
    return c;
  }
  // Current server state must match the session claims exactly, else the
  // token belongs to a replaced/dead multipart: refuse, never upload or
  // complete parts under the wrong session.
  async function requireBoundState(claims, contentHash, role) {
    const state = await readUploadState(contentHash, role);
    if (!state || state.sessionId !== claims.sessionId ||
        state.uploadId !== claims.uploadId || state.bakUploadId !== claims.bakUploadId ||
        !eq(state.wallet ?? "", claims.wallet) ||
        state.plainBytes !== claims.plainBytes || state.totalPieces !== claims.totalPieces ||
        (state.sampleHash ?? null) !== (claims.sampleHash ?? null))
      throw new Error("stale multipart session — reopen the upload session to resume");
    return state;
  }
  async function validateWrapped(part, contentHash, role) {
    let wrapped;
    try { wrapped = fromB64(part?.wrappedKey); } catch { wrapped = new Uint8Array(0); }
    if (wrapped.length !== WRAPPED_KEY_BYTES || wrapped[0] !== 2)
      throw new Error(`${role} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM})`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part?.keyHash ?? ""))
      throw new Error(`${role} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part?.ciphertextHash ?? ""))
      throw new Error(`${role} ciphertextHash (SHA-256 of the container, 0x + 64 hex) required`);
    let unwrapped;
    try { unwrapped = await unwrapTrackKey(serverKeypair, wrapped, contentHash, role === "sample"); }
    catch { throw new Error(`${role} wrappedKey does not unwrap under the BAV-KEY-WRAP-v2 label for this contentHash`); }
    const ok = unwrapped.length === 32 && eq(sha256Hex(unwrapped), part.keyHash);
    unwrapped.fill(0);
    if (!ok) throw new Error(`${role} wrappedKey does not match keyHash`);
    return { wrapped, keyHash: String(part.keyHash).toLowerCase(),
      ciphertextHash: String(part.ciphertextHash).toLowerCase() };
  }
  // Complete a v2 stream: R2 multipart primary + .bak, head-size check,
  // header range check, manifests last. KV fallback: pieces already put.
  async function completeStream(claims, part, contentHash, role) {
    const name = mediaName(contentHash, role === "sample");
    const bytes = BOLTENC_V2_HEADER_LEN + claims.plainBytes + 16 * claims.totalPieces;
    if (r2) {
      const norm = (parts) => {
        if (!Array.isArray(parts) || parts.length !== claims.totalPieces)
          throw new Error("missing upload parts — resume upload");
        return parts.map((x, i) => {
          if (Number(x.partNumber) !== i + 1 || !x.etag)
            throw new Error("bad upload parts — resume upload");
          return { partNumber: i + 1, etag: String(x.etag) };
        });
      };
      const parts = norm(part.chunked?.parts);
      const bakParts = norm(part.chunked?.bakParts);
      const bound = await readUploadState(contentHash, role);
      const alreadyComplete = async () => {
        for (const key of [name, `${name}.bak`]) {
          const head = await r2.head(key).catch(() => null);
          if (!head || head.size !== bytes) return false;
        } return true;
      };
      if (bound) {
        await requireBoundState(claims, contentHash, role);
        const recorded = new Map((await readUploadParts(contentHash, role,
          claims.sessionId, claims.totalPieces, bound.parts))
          .map((x) => [x.partNumber, x]));
        for (let i = 0; i < claims.totalPieces; i++) {
          const rec = recorded.get(i + 1);
          if (!rec || rec.etag !== parts[i].etag || rec.bakEtag !== bakParts[i].etag)
            throw new Error("upload parts do not match this multipart session — resume upload");
        }
      } else if (!(await alreadyComplete())) {
        throw new Error("stale multipart session — reopen the upload session to resume");
      }
      // Idempotent commit: if a previous final call already completed
      // both objects (response lost in transit), do not complete again.
      // Per-object: if a previous commit completed only one object
      // (response lost between the two completes), completing it again
      // would error on the dead multipart and wedge every retry.
      for (const [key, uploadId, objParts] of [
          [name, claims.uploadId, parts],
          [`${name}.bak`, claims.bakUploadId, bakParts]]) {
        const head = await r2.head(key).catch(() => null);
        if (!head || head.size !== bytes)
          await r2.resumeMultipartUpload(key, uploadId).complete(objParts);
      }
      for (const key of [name, `${name}.bak`]) {
        const head = await r2.head(key).catch(() => null);
        if (!head || head.size !== bytes)
          throw new Error("stored ciphertext size mismatch — resume upload");
      }
      const first = await r2.get(name, { range: { offset: 0, length: BOLTENC_V2_HEADER_LEN } })
        .catch(() => null);
      const headBytes = first ? new Uint8Array(await first.arrayBuffer()) : null;
      const parsed = headBytes && parseBoltencV2Header(headBytes);
      if (!parsed || parsed.sizing !== 1 ||
          parsed.plainBytes !== claims.plainBytes ||
          parsed.totalPieces !== claims.totalPieces)
        throw new Error("master is not a .boltenc v2 container");
    } else {
      let seen = 0;
      for (let i = 0; i < claims.totalPieces; i++) {
        const buf = await media.get(chunkKey(name, i), "arrayBuffer").catch(() => null);
        if (!buf) throw new Error(`missing chunk ${i} — resume upload`);
        if (buf.byteLength !== streamPieceWireBytes(claims.plainBytes, claims.totalPieces, i))
          throw new Error("chunk size mismatch — resume upload");
        seen += buf.byteLength;
      }
      if (seen !== bytes) throw new Error("chunk bytes mismatch — resume upload");
    }
    const manifest = { v: 2, chunks: claims.totalPieces, bytes,
      plainBytes: claims.plainBytes, piecePlainBytes: STREAM_PIECE_PLAIN_BYTES,
      sha256: part.ciphertextHash.toLowerCase(), storage: r2 ? "r2-object" : "kv-pieces" };
    await media.put(manifestKey(name), JSON.stringify(manifest));
    await media.put(`${name}.bak#manifest`, JSON.stringify(manifest));
    await media.delete?.(uploadStateKey(contentHash, role)).catch?.(() => {});
    await deleteUploadParts(contentHash, role, claims.sessionId, claims.totalPieces);
    return manifest;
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

    // One signed request opens the whole streaming upload (master and
    // optional sample); pieces then carry the HMAC session token only —
    // no per-piece MetaMask signatures.
    async uploadSession(b) {
      await verify(b, "upload", b.trackId ?? 0);
      await requireEntry(b);
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      if (!/^0x[0-9a-f]{64}$/.test(contentHash)) throw new Error("bad contentHash");
      const profile = await bav.profiles(b.wallet);
      if (!profile.exists) throw new Error("no on-chain profile for this wallet");
      const record = await readRecord(contentHash);
      if (record && !eq(record.artist, b.wallet)) throw new Error("upload rejected");
      const master = await openStreamSession(b.wallet, contentHash, "master", b.master, record);
      const sample = b.sample
        ? await openStreamSession(b.wallet, contentHash, "sample", b.sample, record)
        : null;
      return { json: { contentHash, master, sample,
        piecePlainBytes: STREAM_PIECE_PLAIN_BYTES } };
    },

    async uploadChunk(b, raw) {
      if (b.uploadSession) {
        const h = String(b.contentHash ?? "").toLowerCase();
        const role = b.role === "sample" ? "sample" : "master";
        const claims = uploadClaims(b.uploadSession, b.wallet, h, role);
        if (claims.alreadyStored) throw new Error("already stored — no pieces needed");
        const i = Number(b.index), total = Number(b.total);
        if (!Number.isInteger(i) || i < 0 || i >= claims.totalPieces ||
            total !== claims.totalPieces)
          throw new Error("bad chunk");
        let bytes;
        try { bytes = raw ? new Uint8Array(raw) : fromB64(b.data); }
        catch { bytes = new Uint8Array(0); }
        if (bytes.length !== streamPieceWireBytes(claims.plainBytes, claims.totalPieces, i))
          throw new Error("chunk size");
        if (i === 0) {
          const parsed = parseBoltencV2Header(bytes.subarray(0, BOLTENC_V2_HEADER_LEN));
          if (!parsed || parsed.sizing !== 1 ||
              parsed.plainBytes !== claims.plainBytes ||
              parsed.totalPieces !== claims.totalPieces)
            throw new Error("not a .boltenc v2 container");
        }
        const name = mediaName(h, role === "sample");
        if (r2) {
          // Serialized per session in-isolate; per-part record key makes
          // concurrent duplicate tabs atomic across isolates as well.
          return await withUploadChunkLock(`${h}.${role}.${claims.sessionId}`, async () => {
            await requireBoundState(claims, h, role);
            const part = await r2.resumeMultipartUpload(name, claims.uploadId)
              .uploadPart(i + 1, bytes);
            const bakPart = await r2.resumeMultipartUpload(`${name}.bak`, claims.bakUploadId)
              .uploadPart(i + 1, bytes);
            await media.put(uploadPartKey(h, role, claims.sessionId, i + 1),
              JSON.stringify({ partNumber: i + 1, etag: part.etag,
                bakEtag: bakPart.etag, updatedAt: Date.now() }));
            return { json: { ok: true, index: i, total, backup: true,
              partNumber: i + 1, etag: part.etag, bakEtag: bakPart.etag,
              sha256: sha256Hex(bytes) } };
          });
        }
        await media.put(chunkKey(name, i), bytes);
        await media.put(`${name}.bak#${i}`, bytes);
        return { json: { ok: true, index: i, total, backup: true,
          partNumber: i + 1, etag: sha256Hex(bytes), bakEtag: sha256Hex(bytes),
          sha256: sha256Hex(bytes) } };
      }
      await verify(b, "upload", b.trackId ?? 0);
      const h=String(b.contentHash??"").toLowerCase();
      if(!/^0x[0-9a-f]{64}$/.test(h)) throw new Error("bad contentHash");
      const i=Number(b.index), total=Number(b.total);
      if(!Number.isInteger(i)||!Number.isInteger(total)||i<0||i>=total||total>Math.ceil(maxUploadBytes/(5*1024*1024))+1) throw new Error("bad chunk");
      let bytes; try{bytes=raw?new Uint8Array(raw):fromB64(b.data);}catch{bytes=new Uint8Array(0);}
      if(!bytes.length||bytes.length>20*1024*1024) throw new Error("chunk size");
      await media.put(`${mediaName(h,false)}#${i}`, bytes); await media.put(`${mediaName(h,false)}.bak#${i}`, bytes);
      return {json:{ok:true,index:i,total,backup:true}};
    },
    async upload(b) {
      const trackId = b.trackId ?? 0;
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      let masterClaims = null;
      if (b.uploadSession) {
        masterClaims = uploadClaims(b.uploadSession, b.wallet, contentHash, "master");
      } else {
        await verify(b, "upload", trackId);
      }
      await requireEntry(b); // member action; creator bypass inside
      if (b.plaintext !== undefined || b.fileBase64 !== undefined ||
          (b.sample && typeof b.sample === "string"))
        throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
      const base = publicBaseUrl.replace(/\/$/, "");
      const cover = b.cover ? validateCover(b.cover) : null;
      const storeCover = async () => {
        if (!cover) return null;
        const key = `cover/${cover.name}`;
        const existing = await storeGet(key, "arrayBuffer");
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
      let chunkedMaster = null;
      const priorRecord = await readRecord(contentHash);
      if (priorRecord && !eq(priorRecord.artist, b.wallet))
        throw new Error("upload rejected");
      if (b.chunked?.version === 2) {
        if (!masterClaims) throw new Error("bad upload session");
        if (masterClaims.alreadyStored || priorRecord) {
          chunkedMaster = { cipher: new Uint8Array(0), alreadyStored: true,
            ciphertextHash: priorRecord?.ciphertextHash,
            wrapped: null, keyHash: priorRecord?.keyHash };
        } else {
          const wrappedInfo = await validateWrapped(b, contentHash, "master");
          await completeStream(masterClaims, b, contentHash, "master");
          chunkedMaster = { cipher: new Uint8Array(0), ...wrappedInfo };
        }
      } else if (b.chunked) {
        // Legacy v1 chunked commit (pre-streaming app): pieces in KV/R2.
        const total = Number(b.chunked.total);
        if (!Number.isInteger(total) || total < 1 ||
            total > Math.ceil(maxUploadBytes / (5 * 1024 * 1024)) + 1 ||
            Number(b.chunked.bytes) > maxUploadBytes + 36)
          throw new Error("chunked upload over limit");
        let seen = 0, first = null;
        for (let i = 0; i < total; i++) {
          const buf = await storeGet(`${mediaName(contentHash, false)}#${i}`, "arrayBuffer");
          if (!buf) throw new Error(`missing chunk ${i} — resume upload`);
          if (i === 0) first = buf;
          seen += buf.byteLength;
        }
        if (seen !== Number(b.chunked.bytes)) throw new Error("chunk bytes mismatch — resume upload");
        if (!isBoltencContainer(new Uint8Array(first).subarray(0, 64)))
          throw new Error("master is not a .boltenc container");
        const wrappedInfo = await validateWrapped(b, contentHash, "master");
        const manifest = { v: 1, chunks: total, bytes: seen,
          sha256: wrappedInfo.ciphertextHash };
        await media.put(`${mediaName(contentHash, false)}#manifest`, JSON.stringify(manifest));
        await media.put(`${mediaName(contentHash, false)}.bak#manifest`, JSON.stringify(manifest));
        chunkedMaster = { cipher: new Uint8Array(0), ...wrappedInfo };
      }
      const master = chunkedMaster ?? await validateCipherPart(b, contentHash, "master");
      let sample = null;
      if (b.sample?.chunked?.version === 2) {
        const claims = uploadClaims(b.sample.uploadSession, b.wallet, contentHash, "sample");
        const sampleHash = String(b.sample.sampleHash ?? "").toLowerCase();
        if (!eq(claims.sampleHash ?? "", sampleHash)) throw new Error("bad upload session");
        if (claims.alreadyStored ||
            (priorRecord && eq(priorRecord.sampleHash ?? "", sampleHash))) {
          sample = null; // identical sample already stored; keep its key
        } else {
          const wrappedInfo = await validateWrapped(b.sample, contentHash, "sample");
          await completeStream(claims, b.sample, contentHash, "sample");
          sample = { cipher: new Uint8Array(0), ...wrappedInfo, sampleHash,
            streamed: true };
        }
      } else if (b.sample) {
        sample = { ...await validateCipherPart(b.sample, b.sample.sampleHash, "sample", contentHash),
          sampleHash: String(b.sample.sampleHash).toLowerCase() };
      }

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
        if (!sample.streamed)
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
        fail("playback is not open for this wallet yet (profile, anchor, or ownership check; pause/freeze/delist never revoke a paid copy)");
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
      let released;
      try { released = await releaseKey(contentHash, record, false); }
      catch { fail("the locked media is still syncing to the key server — wait a minute and try again"); }
      return { json: {
        key: released.key,
        url: resolveUri(data.mediaURI, pinataGateway),
        mediaURI: data.mediaURI,
        contentHash,
        trackId: Number(trackId),
        tokenId: Number(b.tokenId),
        mediaType: Number(data.mediaType),
        format: released.format,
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
      let key = null, sampleFormat = "boltenc-v1";
      if (/\.boltenc($|\?)/i.test(playback.sampleURI) && !record?.sampleURI)
        fail("the sample is still syncing to the key server — wait a minute and try again");
      if (record?.sampleURI && /\.boltenc($|\?)/i.test(playback.sampleURI)) {
        if (!eq(t.artist, record.artist) ||
            !uriMatchesIssued(playback.sampleURI, record.sampleURI))
          fail("the track's registered sample does not match the key server record");
        try { const rel = await releaseKey(contentHash, record, true);
          key = rel.key; sampleFormat = rel.format; }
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
        format: key ? sampleFormat : "plain",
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
      const buf = await storeGet(`cover/${m[1]}.${m[2]}`, "arrayBuffer");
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
      const out = await streamCipher(media, legacyMedia, r2,
        mediaName(m[1].toLowerCase(), !!m[2]));
      if (!out) throw new Error("not found");
      return { stream: out.stream, bytes: out.bytes,
        type: "application/octet-stream",
        headers: { "Content-Length": String(out.bytes),
          "X-Content-Type-Options": "nosniff" } };
    }
  };
}

// ---- Worker entry ----
export default {
  async fetch(request, env) {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "Content-Type, X-BAV-Wallet, X-BAV-Track-Id, X-BAV-Content-Hash, X-BAV-Index, X-BAV-Total, X-BAV-Message, X-BAV-Signature, X-BAV-Upload-Session, X-BAV-Role",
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
        bav: createChain({ rpcUrl: env.RPC_URL,
          rpcUrls: String(env.RPC_URLS ?? "").split(",").map((u) => u.trim())
            .filter(Boolean),
          registry: env.BAV_ADDRESS }),
        registry: env.BAV_ADDRESS,
        db: env.DB,
        media: env.MEDIA_R2 ? r2AsKv(env.MEDIA_R2) : env.MEDIA,
        legacyMedia: env.MEDIA_R2 ? env.MEDIA : null,
        r2: env.MEDIA_R2 || null,
        publicBaseUrl: env.PUBLIC_BASE_URL || url.origin,
        sessionSecret: env.SESSION_SECRET,
        sessionTtlSeconds: Number(env.SESSION_TTL_SECONDS || 600),
        maxUploadBytes: Number(env.MAX_UPLOAD_BYTES || 2e9),
        serverKeyJson: env.SERVER_KEY_JSON,
        pinataGateway: env.PINATA_GATEWAY || "https://gateway.pinata.cloud",
        entryTrackId: env.ENTRY_TRACK_ID || 0,
        entryCreatorWallet: env.ENTRY_CREATOR_WALLET || "",
        keyReleaseIncidentPaused: String(env.KEY_RELEASE_INCIDENT_PAUSED || "") === "1"
      });
      if (request.method === "GET" && url.pathname === "/entry")
        return end(200, JSON.stringify(routes.entryConfig().json), "application/json");
      if (request.method === "GET" && url.pathname === "/server-key")
        return end(200, JSON.stringify(routes.serverKey().json), "application/json");
      if (request.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = await routes.media(decodeURIComponent(url.pathname.slice("/media/".length)));
        return end(200, out.stream, out.type, out.headers);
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
      const isRawChunk = name === "uploadChunk" && (request.headers.get("content-type") || "").includes("application/octet-stream"); const hdr = (n) => request.headers.get(n) || ""; let rawMsg = hdr("x-bav-message"); try { rawMsg = decodeURIComponent(rawMsg); } catch {} const body = isRawChunk ? { wallet: hdr("x-bav-wallet"), trackId: hdr("x-bav-track-id"), contentHash: hdr("x-bav-content-hash"), index: hdr("x-bav-index"), total: hdr("x-bav-total"), message: rawMsg, signature: hdr("x-bav-signature"), uploadSession: hdr("x-bav-upload-session"), role: hdr("x-bav-role") } : await request.json(); const out = await routes[name](body, isRawChunk ? await request.arrayBuffer() : undefined);
      // raw octet-stream chunk dispatched above; JSON routes unchanged
      return out.json
        ? end(200, JSON.stringify(out.json), "application/json")
        : end(200, out.stream ?? out.raw, out.type, out.headers);
    } catch (e) {
      return end(400, e.message || "error");
    }
  }
};
