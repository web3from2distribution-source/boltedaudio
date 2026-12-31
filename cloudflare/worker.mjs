// BAV key server — Cloudflare Worker adaptation of ../bav-key-server.mjs.
// Same endpoints, same request/response shapes the app calls:
//   GET  /server-key[?artist=0x..]   POST /upload   POST /play   POST /sample
//   POST /stream (ruling 13: server decrypts + watermarks; no raw key
//   ever leaves this Worker — /play and /sample issue stream sessions)
//   POST /session      POST /sponsorGas  POST /sponsorGasCheck
//   POST /attest (ruling 12A: signs only stored-media-verified
//   duration/bytes; ATTESTOR_PRIVATE_KEY secret, fail-closed unset)
//   POST /tracklist + GET /tracklist/<sha256>.txt (ruling 6B store)
//   GET  /media/<contentHash>[.sample].boltenc
//   GET  /cover/<sha256>.<jpg|png|webp>  (public cover art, content-addressed)
//   GET  /entry        (public entry-gate config)  POST /entry (signed check)
//
// Entry gate (BAV app only; dbprecept.us stays open): when ENTRY_TRACK_ID
// is set (>0), member actions (play streaming, upload) require current
// ownership of a copy of that designated 45-minute entry track plus its
// WOTS key-file line aligned with the anchored pattern, checked fresh on
// every such request. ENTRY_CREATOR_WALLET is the sole bypass. Samples
// and the storefront stay open. ENTRY_TRACK_ID unset/0 = gate not yet
// activated (deploy-safe before the entry work is registered/minted),
// UNLESS ENTRY_REQUIRED=1, in which case an unset/0 track fails closed:
// member actions are denied (creator included) until the track is set.
// No contract change either way.
//
// Wallet auth (ruling 26A): EIP-712 typed signatures ONLY — domain
// {name:"BoltedAudio",version:"2",chainId:137,verifyingContract:
// registry}, primaryType BAVAction. Body shape:
//   { wallet, ...payload, signature,
//     typed: { action, id, payloadHash, timestamp, nonce } }
// payloadHash = canonicalPayloadHash(body minus signature/typed),
// timestamp = milliseconds since epoch, id is a string. Legacy plain
// "BAV|..." / "BAV2|..." messages are rejected, never fallen back to.
// Every upload chunk and every upload commit carries its own fresh
// signature (ruling 28A); the bearer upload-session token alone no
// longer authorizes either. Actions/ids exactly as the app signs
// them: upload/0 = uploadSession, upload/<trackId> = cover-only
// upload, uploadChunk/<index>, uploadCommit/0, play/<tokenId>,
// sample/<trackId>.
//
// Storage: D1 holds track records + wrapped keys + used nonces
// (expired nonces pruned opportunistically). New ciphertext goes to R2 (binding MEDIA_R2, bucket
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
// (BAV-KEY-WRAP-v2 legacy labels; ruling 18A v3 per-artist envelope
// labels under a rotatable keyring — see parseServerKeyring),
// AES-256-GCM .boltenc v1 (legacy, readable)
// and v2 (per-piece GCM, streaming; docs/encryption-format.md), WOTS w=16 alignment
// gate (wallet signature + token WOTS line vs anchored pattern + ownership
// + canPlay), generic refusal. Artist-side encryption unchanged; this
// Worker rejects plaintext uploads, but at commit it unwraps the
// track key and decrypt-verifies the stored ciphertext piece by
// piece (SHA-256(plaintext) must equal the claimed hash) so garbage
// cannot squat a contentHash. Plaintext exists only transiently in
// that check, is zeroed piece by piece, and is never stored/served.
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
// Ruling 11A: sponsorship, when an operator enables it, covers Polygon
// gas ONLY for this one hash-bound action. It never covers work price,
// platform fees, samples, pins, sends, or storage (all USDC, separate).
export const SPONSOR_GAS_ACTION = "createTrack";
const ZERO_HASH = "0x" + "00".repeat(32);
// Per-wallet RATE caps only (rulings 27-revised + 39B, Mr. Redd
// 2026-12-25): rate limits and the entry gate stay; there are NO
// storage limits and NO storage-payment gate — unlimited catalog.
// D1 storage_ledger accounting is bookkeeping only, never a refusal
// (on-chain storage escrow is BavStorageLedger, residual 4 — separate). Caps operator-tunable via createRoutes limits / RATE_*.
export const DEFAULT_LIMITS = {
  signedPerHour: 600,          // any wallet-signed request (nonce cap)
  uploadSessionPerHour: 60,
  uploadCommitPerHour: 60,
  coverPerHour: 60,
  chunkPerHour: 5000,          // 320-piece master + sample = 640
  sponsorPerHour: 20,
  mediaPerHour: 600            // 52: public ciphertext egress per IP
};

// Rulings 51/57/59/61/69 (medium/low hardening): strict env parsing
// (NaN never fails open), route allowlist (no inherited-property
// dispatch), capped streaming body reads, sanitized errors, and
// security headers on every response.
export function envInt(value, fallback, min, max) {
  if (value === undefined || value === null || value === "") return fallback;
  const n = Number(value);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < min || n > max)
    throw new Error("invalid server configuration (fail-closed)");
  return n;
}
export function envHttpsUrl(value, fallback = "") {
  const v = String(value ?? "").trim() || fallback;
  if (!v) return "";
  let u; try { u = new URL(v); } catch {
    throw new Error("invalid server configuration (fail-closed)"); }
  if (u.protocol !== "https:" && u.hostname !== "localhost" &&
      u.hostname !== "127.0.0.1")
    throw new Error("invalid server configuration (fail-closed)");
  return v.replace(/\/$/, "");
}
export const POST_ROUTES = new Set(["entry", "uploadSession",
  "uploadChunk", "upload", "play", "sample", "stream", "sponsorGas",
  "sponsorGasCheck", "session", "attest", "tracklist",
  "fiatCheckout"]);
export const JSON_BODY_CAPS = { upload: 16 * 1024 * 1024,
  uploadChunk: 16 * 1024 * 1024 };
export const DEFAULT_JSON_BODY_CAP = 1024 * 1024;
const SAFE_ERROR = /^(not found|bad |rate limit:|unlock alignment|sample alignment|upload rejected|commit already|stale multipart|manifest hash|cover image|plaintext uploads|contentHash|gas sponsorship|session expired|locked media|decrypted media|no on-chain|not this track|this contentHash|entry|the |a |an |request body|chunk too|invalid server|SERVER_|SESSION_|DB \(|SPONSOR_|wrappedKey|master |sample |artist|profile|track|wallet|signature|replayed|missing|invalid|too many|too large|request failed|attestation|tracklist|fiat)/i;
export function publicError(e) {
  const m = String(e?.message || "request failed");
  if (m.length > 300 || /https?:\/\/|\b(sql|d1_|r2_|kv_|stack|at [A-Za-z]+ \()/i.test(m))
    return "request failed — wait a minute and retry";
  return SAFE_ERROR.test(m) ? m : "request failed — wait a minute and retry";
}
export async function readCappedBody(request, cap) {
  const declared = request.headers.get("content-length");
  if (declared !== null &&
      (!/^\d+$/.test(declared.trim()) || Number(declared) > cap))
    throw Object.assign(new Error("request body too large"), { status: 413 });
  if (!request.body) return new Uint8Array(0);
  const reader = request.body.getReader(), parts = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > cap) {
      await reader.cancel().catch(() => {});
      throw Object.assign(new Error("request body too large"), { status: 413 });
    }
    parts.push(value);
  }
  const out = new Uint8Array(total); let o = 0;
  for (const part of parts) { out.set(part, o); o += part.byteLength; }
  return out;
}
export const SECURITY_HEADERS = {
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
  "X-Frame-Options": "DENY",
  "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
  "Cross-Origin-Resource-Policy": "cross-origin"
};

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

// ---- Media duration probe (ruling 12A attestation) ----
// The attestor may only sign a duration it verified from the stored
// media itself, never the creator's declaration. At commit the
// decrypt-verify pass already touches every plaintext piece; it
// captures head+tail and this pure probe reads the container's own
// timing: WAV fmt/data sizes (exact), MP4 mvhd timescale/duration
// (exact, moov in head or tail), MP3 Xing/Info frame count (exact)
// or first-frame bitrate estimate (inexact, flagged). Anything else
// returns null and attestation fails closed.
const u16le = (b, o) => b[o] | (b[o + 1] << 8);
const u32le = (b, o) => (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) |
  (b[o + 3] * 16777216)) >>> 0;
const u32beAt = (b, o) => ((b[o] << 24) >>> 0) + (b[o + 1] << 16) +
  (b[o + 2] << 8) + b[o + 3];
export function probeMediaDuration(head, tail, plainBytes) {
  try {
    if (!head || head.length < 16 || !(plainBytes > 0)) return null;
    const tag = (b, o, n = 4) => dec.decode(b.subarray(o, o + n));
    // WAV: RIFF/WAVE, walk chunks for fmt byteRate + data size. The
    // data size is taken from the header, capped by the real file.
    if (tag(head, 0) === "RIFF" && tag(head, 8) === "WAVE") {
      let byteRate = 0, dataBytes = 0;
      for (let o = 12; o + 8 <= head.length;) {
        const id = tag(head, o), size = u32le(head, o + 4);
        if (id === "fmt " && size >= 16 && o + 8 + 16 <= head.length)
          byteRate = u32le(head, o + 8 + 8);
        if (id === "data") { dataBytes = size; break; }
        if (size > plainBytes) break;
        o += 8 + size + (size % 2);
      }
      if (byteRate > 0 && dataBytes > 0) {
        const seconds = Math.min(dataBytes, plainBytes) / byteRate;
        if (seconds > 0) return { seconds, exact: true, format: "wav" };
      }
      return null;
    }
    // MP4: ftyp at 4; find mvhd in head or tail, read
    // timescale/duration (v0: u32/u32 at +12/+16 after version/flags
    // + creation/modification; v1: u32 timescale + u64 duration).
    if (tag(head, 4) === "ftyp") {
      for (const buf of [head, tail]) {
        if (!buf) continue;
        for (let o = 0; o + 24 <= buf.length; o++) {
          if (tag(buf, o) !== "mvhd") continue;
          const v = buf[o + 4];
          let timescale, duration;
          if (v === 1 && o + 36 <= buf.length) {
            timescale = u32beAt(buf, o + 24);
            duration = Number((BigInt(u32beAt(buf, o + 28)) << 32n) |
              BigInt(u32beAt(buf, o + 32)));
          } else if (v === 0) {
            timescale = u32beAt(buf, o + 16);
            duration = u32beAt(buf, o + 20);
          } else continue;
          if (timescale > 0 && duration > 0)
            return { seconds: duration / timescale, exact: true,
              format: "mp4" };
        }
      }
      return null;
    }
    // MP3: skip ID3v2, parse first MPEG audio frame header.
    let o = 0;
    if (tag(head, 0, 3) === "ID3" && head.length >= 10) {
      const size = ((head[6] & 0x7f) << 21) | ((head[7] & 0x7f) << 14) |
        ((head[8] & 0x7f) << 7) | (head[9] & 0x7f);
      o = 10 + size + ((head[5] & 0x10) ? 10 : 0);
    }
    const BITRATES_V1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160,
      192, 224, 256, 320];
    const BITRATES_V2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112,
      128, 144, 160];
    const RATES = { 3: [44100, 48000, 32000], 2: [22050, 24000, 16000],
      0: [11025, 12000, 8000] };
    for (; o + 4 <= Math.min(head.length, o + 4096); o++) {
      if (head[o] !== 0xff || (head[o + 1] & 0xe0) !== 0xe0) continue;
      const version = (head[o + 1] >> 3) & 3; // 3=V1 2=V2 0=V2.5
      const layer = (head[o + 1] >> 1) & 3;
      if (version === 1 || layer !== 1) continue; // Layer III only
      const brIdx = (head[o + 2] >> 4) & 15, srIdx = (head[o + 2] >> 2) & 3;
      if (brIdx === 0 || brIdx === 15 || srIdx === 3) continue;
      const kbps = (version === 3 ? BITRATES_V1 : BITRATES_V2)[brIdx];
      const rate = RATES[version][srIdx];
      const samplesPerFrame = version === 3 ? 1152 : 576;
      // Xing/Info header inside first frame: exact frame count.
      const frameEnd = Math.min(head.length, o + 4096);
      for (let x = o + 4; x + 16 <= frameEnd; x++) {
        const t = tag(head, x);
        if (t !== "Xing" && t !== "Info") continue;
        const flags = u32beAt(head, x + 4);
        if (flags & 1) {
          const frames = u32beAt(head, x + 8);
          if (frames > 0)
            return { seconds: frames * samplesPerFrame / rate,
              exact: true, format: "mp3" };
        }
        break;
      }
      // CBR estimate from first frame; VBR without Xing is inexact.
      const seconds = (plainBytes - o) * 8 / (kbps * 1000);
      if (seconds > 0)
        return { seconds, exact: false, format: "mp3" };
      return null;
    }
    return null;
  } catch { return null; }
}

// ---- Attestor signing (ruling 12A) ----
// Digests byte-match contracts/v2 BavRestLibs verify*Attestation:
// keccak256(abi.encode(...)), signed as an Ethereum personal
// message over the 32-byte digest (recoverEth). The attestor key
// is a Worker secret (ATTESTOR_PRIVATE_KEY); unset = /attest fails
// closed and plain registry paths stay the only route (which the
// registry itself rejects once bindingAttestor is set on-chain, so
// a missing secret can never silently downgrade attestation).
function attestWord(v) { // uint256 / uint8 / bool
  return fromHex(BigInt(v).toString(16).padStart(64, "0"));
}
function attestEncode(parts) { // [{t:"uint"|"address"|"bytes32"|"string", v}]
  const heads = [], tails = [];
  let tailLen = 0;
  for (const p of parts) {
    if (p.t === "string") {
      const bytes = enc.encode(String(p.v));
      heads.push(attestWord(parts.length * 32 + tailLen));
      const pad = (32 - (bytes.length % 32)) % 32;
      tails.push(attestWord(bytes.length), bytes, new Uint8Array(pad));
      tailLen += 32 + bytes.length + pad;
    } else if (p.t === "address") {
      heads.push(concat(new Uint8Array(12),
        fromHex(String(p.v).toLowerCase())));
    } else if (p.t === "bytes32") {
      const b = typeof p.v === "string" && p.v.startsWith("0x")
        ? fromHex(p.v) : enc.encode(String(p.v));
      const word = new Uint8Array(32); word.set(b.subarray(0, 32));
      heads.push(word);
    } else heads.push(attestWord(p.v));
  }
  return concat(...heads, ...tails);
}
const attestKeccak = (parts) => keccak_256(attestEncode(parts));
export function attestationDigest(kind, f) {
  const bh = () => attestKeccak([
    { t: "string", v: "BAV-TRACK-BINDING-v2" },
    { t: "address", v: f.artist },
    { t: "bytes32", v: f.contentHash },
    { t: "bytes32", v: toHex(keccak_256(enc.encode(f.mediaURI))) },
    { t: "uint", v: f.mediaType }]);
  const uriHash = (u) => toHex(keccak_256(enc.encode(u)));
  if (kind === "createTrack")
    return attestKeccak([
      { t: "bytes32", v: toHex(bh()) }, { t: "uint", v: f.price },
      { t: "uint", v: f.durationMinutes },
      { t: "bytes32", v: uriHash(f.sampleURI) },
      { t: "bytes32", v: f.sampleHash },
      { t: "bytes32", v: uriHash(f.coverURI) },
      { t: "uint", v: f.explicit ? 1 : 0 },
      { t: "uint", v: f.storageBytes },
      { t: "uint", v: CHAIN_ID }, { t: "address", v: f.registry },
      { t: "uint", v: f.expiry }]);
  if (kind === "claimV1Genesis")
    return attestKeccak([
      { t: "string", v: "BAV-V1-GENESIS-v1" },
      { t: "uint", v: f.v1TrackId },
      { t: "bytes32", v: toHex(bh()) }, { t: "uint", v: f.price },
      { t: "uint", v: f.durationMinutes },
      { t: "bytes32", v: uriHash(f.sampleURI) },
      { t: "bytes32", v: f.sampleHash },
      { t: "bytes32", v: uriHash(f.coverURI) },
      { t: "uint", v: f.explicit ? 1 : 0 },
      { t: "uint", v: f.storageBytes },
      { t: "uint", v: CHAIN_ID }, { t: "address", v: f.registry },
      { t: "uint", v: f.expiry }]);
  if (kind === "addPart" || kind === "replacePart")
    return attestKeccak([
      { t: "string", v: "BAV-PART-ATTEST-v1" },
      { t: "bytes32", v: toHex(bh()) },
      { t: "uint", v: f.trackId },
      { t: "uint", v: kind === "addPart"
          ? (2n ** 256n - 1n) : f.partIndex },
      { t: "uint", v: f.durationMinutes },
      { t: "uint", v: f.storageBytes },
      { t: "uint", v: f.explicit ? 1 : 0 },
      { t: "uint", v: CHAIN_ID }, { t: "address", v: f.registry },
      { t: "uint", v: f.expiry }]);
  if (kind === "setSample" || kind === "setTracklist" || kind === "setCover")
    return attestKeccak([
      { t: "string", v: "BAV-UPDATE-ATTEST-v1" },
      { t: "bytes32", v: kind === "setSample" ? "SAMPLE"
          : kind === "setCover" ? "COVER" : "TRACKLIST" },
      { t: "address", v: f.artist },
      { t: "uint", v: f.trackId },
      { t: "bytes32", v: f.contentHash },
      { t: "bytes32", v: uriHash(f.uri) },
      { t: "uint", v: f.storageBytes },
      { t: "uint", v: CHAIN_ID }, { t: "address", v: f.registry },
      { t: "uint", v: f.expiry }]);
  throw new Error("bad attestation kind");
}
export function attestorAddress(privateKeyHex) {
  const key = fromHex(String(privateKeyHex ?? ""));
  if (key.length !== 32) throw new Error("invalid server configuration (fail-closed)");
  const pub = secp256k1.getPublicKey(key, false);
  return toHex(keccak_256(pub.subarray(1)).subarray(12));
}
export function signAttestation(privateKeyHex, digest) {
  const key = fromHex(String(privateKeyHex ?? ""));
  if (key.length !== 32) throw new Error("invalid server configuration (fail-closed)");
  const eth = keccak_256(concat(
    enc.encode("\x19Ethereum Signed Message:\n32"), digest));
  // noble-curves 2.5 recovered format: recovery byte first, r||s.
  const sig = secp256k1.sign(eth, key,
    { format: "recovered", prehash: false });
  return toHex(concat(sig.subarray(1), Uint8Array.of(27 + sig[0])));
}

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
// Ruling 18A per-artist envelope rotation: SERVER_KEY_JSON is either a
// legacy v2 single master key or a v3 keyring
//   { version:3, algorithm, activeKeyId,
//     keys:{ <keyId>: <v2 key object>, ... } }
// Each artist gets a deterministic envelope keypair derived from one
// master secret + keyId + artist address (HKDF-SHA256 below), so wraps
// bind to one artist under one key generation. Rotation = add a new
// master, point activeKeyId at it, keep the old master in the ring:
// unwrap tries v3 for the record artist across every keyId, then the
// legacy v2 master label, so old wraps still open; rewrapTrackKey
// migrates a stored wrap onto the active keyId. Honestly: whoever
// holds a master secret can re-derive that generation's artist keys —
// per-artist derivation bounds a leaked derived key to one artist, it
// does not make the master itself less sensitive. A legacy v2 secret
// migrated into a v3 ring must keep keyId "legacy-v2" to preserve the
// artist keys derived from it before migration.
export const LEGACY_KEY_ID = "legacy-v2";
export const MAX_KEYRING_KEYS = 32;
export const keyWrapLabel = (contentHash, sample) =>
  enc.encode(`BAV-KEY-WRAP-v2|${String(contentHash).toLowerCase()}|${sample ? "sample" : "master"}`);

export function normalizeArtist(artist) {
  const a = String(artist ?? "").trim().toLowerCase();
  if (!/^0x[0-9a-f]{40}$/.test(a))
    throw new Error("bad artist address (fail-closed)");
  return a;
}
function validateKeyId(keyId) {
  const id = String(keyId ?? "");
  // No "|" or whitespace: the keyId is embedded in the v3 wrap label.
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(id))
    throw new Error("bad server keyId (fail-closed)");
  return id;
}
function normalizeContentHash(contentHash) {
  const h = String(contentHash ?? "").trim().toLowerCase();
  if (!/^0x[0-9a-f]{64}$/.test(h))
    throw new Error("bad contentHash (fail-closed)");
  return h;
}
export const keyWrapLabelV3 = (keyId, artist, contentHash, sample) =>
  enc.encode(`BAV-KEY-WRAP-v3|${validateKeyId(keyId)}|${normalizeArtist(artist)}|` +
    `${normalizeContentHash(contentHash)}|${sample ? "sample" : "master"}`);

function deriveKek(mlkemSS, x25519SS, serverPublicKey, label) {
  if (x25519SS.every((x) => x === 0)) throw new Error("bad wrap");
  const kek = hkdf(sha256, concat(mlkemSS, x25519SS), sha256(serverPublicKey), label, 32);
  mlkemSS.fill(0); x25519SS.fill(0);
  return kek;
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
  let o;
  try { o = typeof json === "string" ? JSON.parse(json) : json; }
  catch { throw new Error("server key is not valid JSON (fail-closed)"); }
  if (!o || o.version !== 2 || o.algorithm !== WRAP_ALGORITHM)
    throw new Error("server key is not a v2 ML-KEM-768+X25519 key");
  let mlkemSecretKey, x25519SecretKey;
  try {
    mlkemSecretKey = fromB64(o.mlkemSecretKey);
    x25519SecretKey = fromB64(o.x25519SecretKey);
  } catch { throw new Error("server key material is not valid base64 (fail-closed)"); }
  if (mlkemSecretKey.length !== 2400 || x25519SecretKey.length !== 32)
    throw new Error("server key material has wrong length");
  const publicKey = concat(
    ml_kem768.getPublicKey(mlkemSecretKey), x25519.getPublicKey(x25519SecretKey));
  return { mlkemSecretKey, x25519SecretKey, publicKey };
}

// Parse SERVER_KEY_JSON: legacy v2 single key OR v3 keyring (above).
// Returns { version:3, algorithm, activeKeyId, keys:{keyId:keypair},
// legacy } either way; anything malformed fails closed.
export function parseServerKeyring(json) {
  let o;
  try { o = typeof json === "string" ? JSON.parse(json) : json; }
  catch { throw new Error("SERVER_KEY_JSON is not valid JSON (fail-closed)"); }
  if (o && o.version === 2) {
    const keys = Object.create(null);
    keys[LEGACY_KEY_ID] = parseServerKeypair(o);
    return { version: 3, algorithm: WRAP_ALGORITHM,
      activeKeyId: LEGACY_KEY_ID, keys, legacy: true };
  }
  if (!o || o.version !== 3 || o.algorithm !== WRAP_ALGORITHM ||
      !o.keys || typeof o.keys !== "object" || Array.isArray(o.keys))
    throw new Error("server keyring is not a v3 ML-KEM-768+X25519 keyring (fail-closed)");
  const activeKeyId = validateKeyId(o.activeKeyId);
  const entries = Object.entries(o.keys);
  if (entries.length < 1 || entries.length > MAX_KEYRING_KEYS)
    throw new Error("server keyring must hold 1..32 keys (fail-closed)");
  const keys = Object.create(null);
  for (const [keyId, value] of entries) {
    validateKeyId(keyId);
    try { keys[keyId] = parseServerKeypair(value); }
    catch (e) { throw new Error(`server keyring key "${keyId}": ${e.message} (fail-closed)`); }
  }
  if (!keys[activeKeyId])
    throw new Error("server keyring activeKeyId is not in keys (fail-closed)");
  return { version: 3, algorithm: WRAP_ALGORITHM, activeKeyId, keys, legacy: false };
}

// Accept a parsed keyring, raw v2/v3 JSON/object, or one master
// keypair; always return the validated parsed-keyring shape.
function normalizeKeyring(input) {
  if (typeof input === "string" || input?.version === 2) return parseServerKeyring(input);
  if (input?.mlkemSecretKey) {
    const keys = Object.create(null);
    keys[LEGACY_KEY_ID] = checkKeypair(input);
    return { version: 3, algorithm: WRAP_ALGORITHM,
      activeKeyId: LEGACY_KEY_ID, keys, legacy: true };
  }
  if (input?.keys && typeof input.keys === "object" && !Array.isArray(input.keys)) {
    if ((input.version !== undefined && input.version !== 3) ||
        (input.algorithm !== undefined && input.algorithm !== WRAP_ALGORITHM))
      throw new Error("bad server keyring (fail-closed)");
    const activeKeyId = validateKeyId(input.activeKeyId);
    const entries = Object.entries(input.keys);
    if (entries.length < 1 || entries.length > MAX_KEYRING_KEYS)
      throw new Error("server keyring must hold 1..32 keys (fail-closed)");
    const keys = Object.create(null);
    for (const [keyId, value] of entries) {
      validateKeyId(keyId);
      keys[keyId] = value?.version === 2 ? parseServerKeypair(value) : checkKeypair(value);
    }
    if (!keys[activeKeyId])
      throw new Error("server keyring activeKeyId is not in keys (fail-closed)");
    return { version: 3, algorithm: WRAP_ALGORITHM, activeKeyId, keys,
      legacy: !!input.legacy };
  }
  throw new Error("bad server keyring (fail-closed)");
}
function checkKeypair(kp) {
  if (!kp || kp.mlkemSecretKey?.length !== 2400 || kp.x25519SecretKey?.length !== 32)
    throw new Error("server key material has wrong length (fail-closed)");
  const publicKey = kp.publicKey?.length === SERVER_PUBLIC_KEY_BYTES
    ? kp.publicKey
    : concat(ml_kem768.getPublicKey(kp.mlkemSecretKey),
        x25519.getPublicKey(kp.x25519SecretKey));
  return { mlkemSecretKey: kp.mlkemSecretKey,
    x25519SecretKey: kp.x25519SecretKey, publicKey };
}

// Deterministic per-artist envelope keypair for one key generation:
// HKDF-SHA256(ikm = master mlkemSecret||x25519Secret,
//   salt = SHA-256("BAV-ARTIST-ENVELOPE-v3|<keyId>|<artist>"),
//   info = domain string) -> 64B ML-KEM seed / 32B X25519 secret.
// Distinct per artist and per keyId; identical in the Node server.
export function deriveArtistKeypair(keyring, artist, keyId) {
  const ring = normalizeKeyring(keyring);
  const id = validateKeyId(keyId ?? ring.activeKeyId);
  const master = ring.keys[id];
  if (!master) throw new Error(`unknown server keyId "${id}" (fail-closed)`);
  const a = normalizeArtist(artist);
  const ikm = concat(master.mlkemSecretKey, master.x25519SecretKey);
  const salt = sha256(enc.encode(`BAV-ARTIST-ENVELOPE-v3|${id}|${a}`));
  const seed = hkdf(sha256, ikm, salt,
    enc.encode("BAV-ARTIST-ENVELOPE-v3|ml-kem-768-seed"), 64);
  const x25519SecretKey = hkdf(sha256, ikm, salt,
    enc.encode("BAV-ARTIST-ENVELOPE-v3|x25519-secret"), 32);
  let mlkem;
  try { mlkem = ml_kem768.keygen(seed); }
  finally { seed.fill(0); ikm.fill(0); }
  const publicKey = concat(mlkem.publicKey, x25519.getPublicKey(x25519SecretKey));
  return { keyId: id, artist: a, mlkemSecretKey: mlkem.secretKey,
    x25519SecretKey, publicKey, fingerprint: sha256Hex(publicKey) };
}

async function wrapWithLabel(serverPublicKey, trackKey, label, versionByte) {
  if (serverPublicKey.length !== SERVER_PUBLIC_KEY_BYTES) throw new Error("bad server public key");
  if (trackKey.length !== 32) throw new Error("bad track key");
  const { cipherText, sharedSecret } = ml_kem768.encapsulate(serverPublicKey.subarray(0, 1184));
  const ephSecret = x25519.utils.randomSecretKey();
  const ephPublic = x25519.getPublicKey(ephSecret);
  const xSS = x25519.getSharedSecret(ephSecret, serverPublicKey.subarray(1184));
  ephSecret.fill(0);
  const kek = deriveKek(sharedSecret, xSS, serverPublicKey, label);
  const iv = randomBytes(12);
  try {
    const body = await aesGcmEncrypt(kek, iv, concat(label, cipherText, ephPublic), trackKey);
    return concat(new Uint8Array([versionByte]), cipherText, ephPublic, iv, body);
  } finally { kek.fill(0); }
}

async function unwrapWithLabel(serverKeypair, wrapped, label) {
  const w = wrapped;
  const mlkemCt = w.subarray(1, 1 + 1088);
  const ephPublic = w.subarray(1 + 1088, 1 + 1088 + 32);
  const iv = w.subarray(1 + 1088 + 32, 1 + 1088 + 32 + 12);
  const body = w.subarray(1 + 1088 + 32 + 12);
  const mlkemSS = ml_kem768.decapsulate(mlkemCt, serverKeypair.mlkemSecretKey);
  const xSS = x25519.getSharedSecret(serverKeypair.x25519SecretKey, ephPublic);
  const kek = deriveKek(mlkemSS, xSS, serverKeypair.publicKey, label);
  try {
    return await aesGcmDecrypt(kek, iv, concat(label, mlkemCt, ephPublic), body);
  } finally { kek.fill(0); }
}

export async function wrapTrackKey(serverPublicKey, trackKey, contentHash, sample) {
  return wrapWithLabel(serverPublicKey, trackKey, keyWrapLabel(contentHash, sample), 2);
}

// V3 wrap: to the per-artist public key from GET /server-key?artist=,
// label BAV-KEY-WRAP-v3|<keyId>|<artist>|<contentHash>|<role>, byte 3.
export async function wrapTrackKeyV3(serverPublicKey, trackKey, keyId, artist, contentHash, sample) {
  return wrapWithLabel(serverPublicKey, trackKey,
    keyWrapLabelV3(keyId, artist, contentHash, sample), 3);
}

export async function unwrapTrackKey(serverKeypair, wrapped, contentHash, sample) {
  if (wrapped.length !== WRAPPED_KEY_BYTES || wrapped[0] !== 2) throw new Error("bad wrap");
  return unwrapWithLabel(serverKeypair, wrapped, keyWrapLabel(contentHash, sample));
}

// Rotation-aware unwrap: v3 for this artist across every keyId in the
// ring (active first), then legacy v2 master label across every
// master. One generic refusal — no oracle for which generation failed.
export async function unwrapTrackKeyAny(keyring, wrapped, artist, contentHash, sample) {
  const ring = normalizeKeyring(keyring);
  const a = normalizeArtist(artist);
  const h = normalizeContentHash(contentHash);
  if (!wrapped || wrapped.length !== WRAPPED_KEY_BYTES ||
      (wrapped[0] !== 2 && wrapped[0] !== 3))
    throw new Error("bad wrap");
  const ids = [ring.activeKeyId,
    ...Object.keys(ring.keys).filter((id) => id !== ring.activeKeyId)];
  for (const id of ids) {
    const kp = deriveArtistKeypair(ring, a, id);
    try {
      return await unwrapWithLabel(kp, wrapped, keyWrapLabelV3(id, a, h, sample));
    } catch { /* try next generation */ }
    finally { kp.mlkemSecretKey.fill(0); kp.x25519SecretKey.fill(0); }
  }
  for (const id of ids) {
    try {
      return await unwrapWithLabel(ring.keys[id], wrapped, keyWrapLabel(h, sample));
    } catch { /* try next master */ }
  }
  throw new Error("bad wrap");
}

// Rotation migration: unwrap under whatever generation/label holds
// the wrap today, re-wrap v3 under the active keyId for this artist.
// Operator-side helper only — never exposed as an unauthenticated route.
export async function rewrapTrackKey(keyring, wrapped, artist, contentHash, sample) {
  const ring = normalizeKeyring(keyring);
  const a = normalizeArtist(artist);
  const key = await unwrapTrackKeyAny(ring, wrapped, a, contentHash, sample);
  const kp = deriveArtistKeypair(ring, a, ring.activeKeyId);
  try {
    return await wrapTrackKeyV3(kp.publicKey, key, ring.activeKeyId, a,
      contentHash, sample);
  } finally {
    key.fill(0); kp.mlkemSecretKey.fill(0); kp.x25519SecretKey.fill(0);
  }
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

// ---- EIP-712 wallet auth (ruling 26A) ----
// The ONLY accepted wallet signature. Domain binds name/version/
// chain/registry; the BAVAction struct binds wallet + action + id +
// payloadHash + timestamp + nonce, where payloadHash =
// canonicalPayloadHash(body minus top-level signature/typed) — so
// every other body field (uploadSession token, part hash, manifest
// hash, cover bytes, WOTS line, ...) is inside the signature.
// Legacy plain "BAV|..." and "BAV2|..." EIP-191 messages are
// rejected outright; there is no fallback path.
//
// Canonical payload: JSON with object keys sorted recursively,
// arrays in order, top-level signature/typed/message removed
// (nested keys are preserved and bound — e.g. wots.signature).
// Exported so the app computes byte-identical hashes.
export function canonicalPayload(body) {
  const strip = (v, top) => {
    if (Array.isArray(v)) return v.map((x) => strip(x, false));
    if (v && typeof v === "object")
      return Object.fromEntries(Object.keys(v).sort()
        .filter((k) => !top ||
          (k !== "signature" && k !== "typed" && k !== "message"))
        .map((k) => [k, strip(v[k], false)]));
    return v;
  };
  return JSON.stringify(strip(body ?? {}, true));
}
export const canonicalPayloadHash = (body) =>
  sha256Hex(enc.encode(canonicalPayload(body)));

export const EIP712_DOMAIN_NAME = "BoltedAudio";
export const EIP712_DOMAIN_VERSION = "2";
export const BAV_ACTION_TYPES = {
  BAVAction: [
    { name: "wallet", type: "address" },
    { name: "action", type: "string" },
    { name: "id", type: "string" },
    { name: "payloadHash", type: "bytes32" },
    { name: "timestamp", type: "uint64" },
    { name: "nonce", type: "string" }
  ]
};
export function eip712Domain(registry) {
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(registry ?? "")))
    throw new Error("bad message");
  return { name: EIP712_DOMAIN_NAME, version: EIP712_DOMAIN_VERSION,
    chainId: CHAIN_ID, verifyingContract: String(registry) };
}
// Normalized BAVAction message (id stringified, payloadHash lowered,
// timestamp a uint64 integer of milliseconds since epoch).
export function bavActionMessage({ wallet, action, id, payloadHash,
    timestamp, nonce } = {}) {
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(wallet ?? "")) ||
      typeof action !== "string" || !action ||
      !/^0x[0-9a-fA-F]{64}$/.test(String(payloadHash ?? "")) ||
      !Number.isSafeInteger(timestamp) || timestamp < 0 ||
      typeof nonce !== "string" || !nonce)
    throw new Error("bad message");
  return { wallet: String(wallet), action, id: String(id),
    payloadHash: String(payloadHash).toLowerCase(),
    timestamp, nonce };
}
// Full typed-data object for eth_signTypedData_v4 / ethers
// signTypedData(domain, BAV_ACTION_TYPES, message).
export function bavActionTypedData({ registry, ...fields }) {
  return { domain: eip712Domain(registry), types: BAV_ACTION_TYPES,
    primaryType: "BAVAction", message: bavActionMessage(fields) };
}
const abiWord = (bytes) => { // left-pad to one 32-byte ABI word
  const out = new Uint8Array(32);
  out.set(bytes, 32 - bytes.length);
  return out;
};
const uintWord = (v) => abiWord(fromHex(
  "0x" + BigInt(v).toString(16).padStart(64, "0").slice(-64)));
export function eip712DomainSeparator(registry) {
  const d = eip712Domain(registry);
  return toHex(keccak_256(concat(
    keccak_256(enc.encode(
      "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")),
    keccak_256(enc.encode(d.name)),
    keccak_256(enc.encode(d.version)),
    uintWord(d.chainId),
    abiWord(fromHex(d.verifyingContract)))));
}
export function eip712StructHash(fields) {
  const m = bavActionMessage(fields);
  return toHex(keccak_256(concat(
    keccak_256(enc.encode(
      "BAVAction(address wallet,string action,string id,bytes32 payloadHash,uint64 timestamp,string nonce)")),
    abiWord(fromHex(m.wallet)),
    keccak_256(enc.encode(m.action)),
    keccak_256(enc.encode(m.id)),
    fromHex(m.payloadHash),
    uintWord(m.timestamp),
    keccak_256(enc.encode(m.nonce)))));
}
// The exact digest the wallet signs: keccak256(0x1901 || domain
// separator || struct hash). Matches ethers TypedDataEncoder.hash.
export function eip712Digest({ registry, ...fields }) {
  return toHex(keccak_256(concat(
    new Uint8Array([0x19, 0x01]),
    fromHex(eip712DomainSeparator(registry)),
    fromHex(eip712StructHash(fields)))));
}
function recoverFromDigest(hash, signatureHex) {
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
export function recoverEip712Signer({ registry, ...fields }, signatureHex) {
  return recoverFromDigest(fromHex(eip712Digest({ registry, ...fields })),
    signatureHex);
}

// Ruling 28A commit binding, exactly as the app computes it:
// body.manifestHash = canonicalPayloadHash(whole commit body)
// BEFORE manifestHash/signature/typed are added, so the typed
// payloadHash then binds the body including this manifestHash.
// Recompute = canonicalPayloadHash(body minus top-level
// manifestHash/signature/typed/message). Returns null only when
// the body carries no manifestHash and is not a chunked commit
// (master or sample chunked) — a chunked commit must present it.
// This is NOT the sponsor-gas manifestHash (sponsorBinding hashes
// the stored manifest record; a different field in sponsor routes).
export function uploadCommitManifestHash(body) {
  const chunked = !!(body?.chunked || body?.sample?.chunked);
  if (!chunked && body?.manifestHash === undefined) return null;
  const { manifestHash, signature, typed, message, ...rest } = body ?? {};
  return canonicalPayloadHash(rest);
}

// Ruling 31A: a coverURI/imageURI presented at commit must be this
// Worker's own content-addressed cover path — relative
// /cover/<sha256>.<jpg|png|webp>, or that exact path on the
// publicBaseUrl origin. External hosts, ipfs://, query strings and
// non-hash names are refused; cover bytes themselves are only ever
// stored content-addressed by validateCover/storeCover.
export function isContentAddressedCoverUri(uri, publicBaseUrl = "") {
  const path = /^\/cover\/[0-9a-f]{64}\.(jpg|png|webp)$/;
  const s = String(uri ?? "");
  if (path.test(s)) return true;
  const base = String(publicBaseUrl ?? "").replace(/\/$/, "");
  return !!base && s.startsWith(base) && path.test(s.slice(base.length));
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
  "tokenOfOwnerByIndex(address,uint256)",
  // Ruling 50A V2 shapes (REGISTRY_V2="1" at flip, same commit as
  // BAV_ADDRESS change; V1 shapes retire then).
  "getTrack(uint256)", "tokenTrack(uint256)", "partCount(uint256)",
  "getPart(uint256,uint256)", "workMinutes(uint256)", "workVersion(uint256)",
  "hasHeardSample(address,uint256)", "sampleStatus(address,uint256)",
  "collectionPage(address,uint256,uint256)"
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
// ChainId verdicts cached per endpoint across requests in an isolate.
const rpcChainOk = new Map(); // url -> { ok, at }
export function createChain({ rpcUrl, rpcUrls, registry, fetchFn = fetch,
  rpcRetryDelaysMs = [300, 900], rpcQuorum = 2, chainId = CHAIN_ID,
  registryV2 = false }) {
  // Chain truth is never one public RPC's word (loophole scan High):
  // every endpoint must prove eth_chainId == 137, calls are pinned to
  // one block number, and a result is accepted only when a quorum
  // (default 2) of endpoints return byte-identical results at that
  // block. One throttled/down endpoint still cannot block a session
  // (the 2026-12-22 lesson) as long as a quorum answers; fewer than
  // quorum answering, or persistent disagreement, fails closed.
  // rpcQuorum: 1 restores single-endpoint reads (operator's risk).
  const urls = [...new Set([rpcUrl, ...(rpcUrls ?? []),
    ...DEFAULT_RPC_URLS].filter(Boolean))];
  const quorum = Math.max(1, Math.min(Number(rpcQuorum) || 2, urls.length));
  async function rpc(url, method, params) {
    const r = await fetchFn(url, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params })
    });
    if (!r.ok) throw new Error("rpc failed");
    const out = await r.json();
    if (out.error) throw new Error("rpc revert");
    if (out.result === undefined || out.result === null)
      throw new Error("rpc failed");
    return out.result;
  }
  async function chainOk(url) {
    const hit = rpcChainOk.get(url);
    if (hit && Date.now() - hit.at < 600_000) return hit.ok;
    let ok = false;
    try { ok = Number(BigInt(await rpc(url, "eth_chainId", []))) === chainId; }
    catch { ok = false; }
    rpcChainOk.set(url, { ok, at: Date.now() });
    return ok;
  }
  async function call(sig, argsHex) {
    let lastErr = new Error("rpc failed");
    for (let round = 0; round <= rpcRetryDelaysMs.length; round++) {
      try {
        const good = [];
        for (const url of urls) if (await chainOk(url)) good.push(url);
        if (good.length < quorum) throw new Error("rpc failed");
        // Pin one block: the highest head a quorum can see. Lagging
        // endpoints error on the pinned call and simply do not vote.
        const heads = await Promise.all(good.map(async (url) => {
          try { return { url, head: BigInt(await rpc(url, "eth_blockNumber", [])) }; }
          catch { return null; }
        }));
        const live = heads.filter(Boolean).sort((a, b) =>
          a.head > b.head ? -1 : a.head < b.head ? 1 : 0);
        if (live.length < quorum) throw new Error("rpc failed");
        const block = "0x" + live[quorum - 1].head.toString(16);
        const votes = new Map(); // resultHex -> count
        let reverts = 0;
        await Promise.all(live.map(async ({ url }) => {
          try {
            const result = await rpc(url, "eth_call",
              [{ to: registry, data: SELECTORS[sig] + argsHex }, block]);
            if (!result || result === "0x") { reverts++; return; }
            votes.set(result, (votes.get(result) ?? 0) + 1);
          } catch (e) { if (e.message === "rpc revert") reverts++; }
        }));
        for (const [result, n] of votes)
          if (n >= quorum) return decodeWords(result);
        // A quorum agreeing the call reverts is also chain truth.
        if (reverts >= quorum && votes.size === 0)
          throw new Error("rpc revert");
        throw new Error("rpc failed");
      } catch (e) {
        lastErr = e;
        if (e.message === "rpc revert") throw e;
      }
      if (round < rpcRetryDelaysMs.length && rpcRetryDelaysMs[round] > 0)
        await new Promise((res) => setTimeout(res, rpcRetryDelaysMs[round]));
    }
    throw lastErr;
  }
  // Ruling 50A: normalized reads — callers never see generation
  // shapes. V2 mediaType enum is 1-based; normalized to 0/1/2.
  // V2 has no description/profile name: "" (wallet identity, 48C).
  async function tracks(id) {
    if (registryV2) {
      const [{ b, words: w }, pc, wm, wv] = await Promise.all([
        call("getTrack(uint256)", encUint(id)),
        call("partCount(uint256)", encUint(id)),
        call("workMinutes(uint256)", encUint(id)),
        call("workVersion(uint256)", encUint(id))]);
      return { artist: asAddr(w[0]), price: asUint(w[1]),
        contentHash: asHash(w[2]),
        mediaType: Math.max(0, Number(asUint(w[3])) - 1),
        description: "", mediaURI: asString(b, w[4]),
        sampleURI: asString(b, w[5]), imageURI: asString(b, w[6]),
        frozen: asBool(w[9]), delisted: asBool(w[10]), exists: asBool(w[11]),
        partCount: Number(asUint(pc.words[0])),
        totalMinutes: Number(asUint(wm.words[0])),
        workVersion: Number(asUint(wv.words[0])) };
    }
    const { b, words: w } = await call("tracks(uint256)", encUint(id));
    return { artist: asAddr(w[0]), mediaType: Number(asUint(w[1])),
      contentHash: asHash(w[2]), description: asString(b, w[3]),
      imageURI: asString(b, w[4]), sampleURI: asString(b, w[5]),
      mediaURI: asString(b, w[6]), price: asUint(w[7]), exists: asBool(w[8]) };
  }
  async function getPart(id, index) {
    if (!registryV2) return null;
    const { b, words: w } = await call("getPart(uint256,uint256)",
      encUint(id) + encUint(index));
    return { contentHash: asHash(w[0]),
      mediaType: Math.max(0, Number(asUint(w[1])) - 1),
      mediaURI: asString(b, w[2]), durationMinutes: Number(asUint(w[3])),
      version: Number(asUint(w[4])) };
  }
  async function fileTrack(id) {
    const { words: w } = await call(
      registryV2 ? "tokenTrack(uint256)" : "fileTrack(uint256)", encUint(id));
    return asUint(w[0]);
  }
  async function canPlay(id, addr) {
    const { words: w } = await call("canPlay(uint256,address)", encUint(id) + encAddr(addr));
    return asBool(w[0]);
  }
  return {
    tracks, fileTrack, canPlay, getPart,
    async profiles(addr) {
      if (registryV2) {
        const { words: w } = await call("profiles(address)", encAddr(addr));
        return { name: "", metadataURI: "", createdAt: 0n, exists: asBool(w[0]) };
      }
      const { b, words: w } = await call("profiles(address)", encAddr(addr));
      return { name: asString(b, w[0]), metadataURI: asString(b, w[1]),
        createdAt: asUint(w[2]), exists: asBool(w[3]) };
    },
    async ownerOf(id) {
      const { words: w } = await call("ownerOf(uint256)", encUint(id));
      return asAddr(w[0]);
    },
    async tokenWotsPkHash(id) {
      const { words: w } = await call("tokenWotsPkHash(uint256)", encUint(id));
      return asHash(w[0]);
    },
    async hasHeardSample(id, addr) {
      // V2 arg order is (address,uint256); V1 is (uint256,address).
      const { words: w } = registryV2
        ? await call("hasHeardSample(address,uint256)", encAddr(addr) + encUint(id))
        : await call("hasHeardSample(uint256,address)", encUint(id) + encAddr(addr));
      return asBool(w[0]);
    },
    async getPlaybackData(id, addr) {
      if (registryV2) {
        const trackId = await fileTrack(id);
        const [t, allowed] = await Promise.all([tracks(trackId), canPlay(id, addr)]);
        return { allowed, trackId, mediaType: t.mediaType,
          contentHash: t.contentHash, imageURI: t.imageURI,
          mediaURI: t.mediaURI, description: t.description,
          partCount: t.partCount ?? 1, totalMinutes: t.totalMinutes ?? null,
          workVersion: t.workVersion ?? 1 };
      }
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
      if (registryV2) {
        // collectionPage(addr,cursor,1): ids is first dynamic array.
        const { b, words: w } = await call("collectionPage(address,uint256,uint256)",
          encAddr(addr) + encUint(index) + encUint(1));
        const off = Number(asUint(w[0]));
        const len = Number(BigInt(toHex(b.subarray(off, off + 32))));
        if (!len) throw new Error("rpc revert");
        return BigInt(toHex(b.subarray(off + 32, off + 64)));
      }
      const { words: w } = await call("tokenOfOwnerByIndex(address,uint256)",
        encAddr(addr) + encUint(index));
      return asUint(w[0]);
    },
    async getSamplePlayback(id, addr) {
      if (registryV2) {
        const [{ words: w }, t] = await Promise.all([
          call("sampleStatus(address,uint256)", encAddr(addr) + encUint(id)),
          tracks(id)]);
        return { unlocked: asUint(w[0]) !== 0n, mediaType: t.mediaType,
          contentHash: t.contentHash, imageURI: t.imageURI,
          sampleURI: t.sampleURI };
      }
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
// BAVIB-side bookkeeping only (first GB free, monthly) — NOT the
// registry living-work 7A charge, unified at $0.45/GB-year
// MB-ceil/$0.01-min parity, escrowed in BavStorageLedger (residuals
// 3/4; quoteStorage in BavMoveLib, app mirrors it).
export const STORAGE_USD_PER_GB_MONTH=0.05; // triple ~0.015 cost, fair scale SET 2026-12-21
export const STORAGE_FREE_BYTES = 1_000_000_000; // first GB free
export function storageChargeUsd(bytes){const gb=bytes/1e9;return Math.max(0,Math.ceil(gb-1))*STORAGE_USD_PER_GB_MONTH;} // 100GB=$4.95
// One month's charge in micro-USDC (credit_usdc unit, 6dp):
// $0.05 per billable GB = 50_000. Integer math, no float drift.
export function storageChargeMicroUsdc(bytes) {
  const billableGb = Math.max(0, Math.ceil(bytes / 1e9) - 1);
  return billableGb * 50_000;
}
// ---- KV ciphertext store (chunked; manifest written last) ----
export const KV_CHUNK_BYTES = 16 * 1024 * 1024; // under KV's 25 MiB value cap
const manifestKey = (name) => `${name}#manifest`;
const chunkKey = (name, i) => `${name}#${i}`;

export async function kvPutCipher(media, name, cipher, sha256, chunkBytes = KV_CHUNK_BYTES, extra = {}) {
  const existing = await media.get(manifestKey(name), "json").catch(() => null);
  if (existing && existing.sha256 === sha256 && existing.bytes === cipher.length)
    return existing; // idempotent re-upload; never rewrite identical bytes
  const chunks = Math.max(1, Math.ceil(cipher.length / chunkBytes));
  for (let i = 0; i < chunks; i++) {
    const part = cipher.subarray(i * chunkBytes, (i + 1) * chunkBytes);
    await media.put(chunkKey(name, i), part);
    await media.put(`${name}.bak#${i}`, part); // double-back copy
  }
  const manifest = { v: 1, chunks, bytes: cipher.length, sha256, ...extra };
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
  entryTrackId = 0, entryCreatorWallet = "", entryRequired = false,
  sponsorGasEnabled = false, sponsorMaxGasWei = "0",
  registryV2 = false, limits = {},
  attestorPrivateKey = "", attestorAllowUnprobed = false
}) {
  media = media ?? bucket; // `bucket` accepted as legacy alias for MEDIA
  if (!serverKeyJson) throw new Error("SERVER_KEY_JSON secret not set (fail-closed)");
  if (!sessionSecret) throw new Error("SESSION_SECRET secret not set (fail-closed)");
  if (!db) throw new Error("DB (D1) binding not set (fail-closed)");
  // 59: NaN/negative config must never widen a cap or make a session
  // immortal (exp=NaN compares false against expiry checks).
  sessionTtlSeconds = envInt(sessionTtlSeconds, 600, 1, 86400);
  maxUploadBytes = envInt(maxUploadBytes, 100e6, 1, 2e9);
  publicBaseUrl = envHttpsUrl(publicBaseUrl);
  pinataGateway = envHttpsUrl(pinataGateway, "https://gateway.pinata.cloud");
  for (const [k, v] of Object.entries(limits))
    limits[k] = envInt(v, DEFAULT_LIMITS[k] ?? 600, 1, 100000);
  if (!media) throw new Error("MEDIA_R2/MEDIA binding not set (fail-closed)");
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(registry ?? "")))
    throw new Error("BAV_ADDRESS must be the registry address (fail-closed)");
  if (!Number.isFinite(maxUploadBytes) || maxUploadBytes < 1 ||
      !Number.isFinite(sessionTtlSeconds) || sessionTtlSeconds < 1)
    throw new Error("MAX_UPLOAD_BYTES/SESSION_TTL_SECONDS invalid (fail-closed)");
  const lim = { ...DEFAULT_LIMITS };
  for (const k of Object.keys(lim)) {
    const v = Number(limits?.[k]);
    if (limits?.[k] !== undefined && (!Number.isFinite(v) || v < 1))
      throw new Error(`limit ${k} invalid (fail-closed)`);
    if (limits?.[k] !== undefined) lim[k] = v;
  }
  // Entry-gate config: designated track + sole creator bypass. Invalid
  // config fails closed at construction, never silently opens the gate.
  const entryTrack = Number(entryTrackId ?? 0);
  if (!Number.isInteger(entryTrack) || entryTrack < 0)
    throw new Error("ENTRY_TRACK_ID must be a non-negative integer (fail-closed)");
  const entryCreator = String(entryCreatorWallet ?? "").trim().toLowerCase();
  if (entryCreator && !/^0x[0-9a-f]{40}$/.test(entryCreator))
    throw new Error("ENTRY_CREATOR_WALLET must be one wallet address (fail-closed)");
  const gateRequired = entryRequired === true ||
    String(entryRequired) === "1";
  // Entry = at least one anchored BAV NFT of ANY work. ENTRY_TRACK_ID
  // only names invite work/creator; ENTRY_REQUIRED alone configures gate.
  const gateConfigured = entryTrack > 0 || gateRequired;
  // Ruling 11A sponsor config fails closed: enabled sponsorship needs a
  // positive wei cap and the registry it is bound to, or no route opens.
  const sponsorCapWei = (() => {
    try { return BigInt(String(sponsorMaxGasWei ?? "0")); } catch { return -1n; }
  })();
  if (sponsorGasEnabled &&
      (sponsorCapWei <= 0n || !/^0x[0-9a-fA-F]{40}$/.test(String(registry ?? ""))))
    throw new Error("SPONSOR_GAS requires SPONSOR_MAX_GAS_WEI > 0 and BAV_ADDRESS (fail-closed)");
  // Ruling 12A attestor: optional secret; a malformed key fails
  // closed at construction, an unset key only closes /attest.
  const attestorKey = String(attestorPrivateKey ?? "").trim();
  const attestorAddr = attestorKey ? attestorAddress(attestorKey) : null;
  const allowUnprobed = attestorAllowUnprobed === true ||
    String(attestorAllowUnprobed) === "1";
  const serverKeyring = parseServerKeyring(serverKeyJson);
  const serverKeypair = serverKeyring.keys[serverKeyring.activeKeyId];
  const serverPublicKey = serverKeypair.publicKey;
  const mediaName = (h, sample) => sample ? `${h}.sample.boltenc` : `${h}.boltenc`;
  const storeGet = async (key, type) =>
    await media.get(key, type).catch(() => null) ??
    (legacyMedia ? await legacyMedia.get(key, type).catch(() => null) : null);

  // ---- D1 abuse-control state (rate events, reservations, ledger) ----
  // Created IF NOT EXISTS so a deploy needs no separate migration;
  // records/nonces/storage_* mirror cloudflare/schema.sql. Any D1
  // failure here fails the request closed, never skips a cap.
  let schemaReady = null;
  function ensureSchema() {
    schemaReady ??= (async () => {
      for (const sql of [
        `CREATE TABLE IF NOT EXISTS records (content_hash TEXT PRIMARY KEY,
          artist TEXT NOT NULL, media_uri TEXT NOT NULL,
          ciphertext_hash TEXT NOT NULL, key_hash TEXT NOT NULL,
          wrapped_key TEXT NOT NULL, sample_uri TEXT, sample_hash TEXT,
          sample_ciphertext_hash TEXT, sample_key_hash TEXT,
          sample_wrapped_key TEXT, created_at TEXT NOT NULL)`,
        `CREATE TABLE IF NOT EXISTS nonces (nonce TEXT PRIMARY KEY,
          expires_at INTEGER NOT NULL)`,
        `CREATE TABLE IF NOT EXISTS storage_ledger (wallet TEXT PRIMARY KEY,
          bytes_stored INTEGER NOT NULL DEFAULT 0,
          credit_usdc INTEGER NOT NULL DEFAULT 0,
          last_charged INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL)`,
        `CREATE TABLE IF NOT EXISTS storage_events (id INTEGER PRIMARY KEY
          AUTOINCREMENT, wallet TEXT NOT NULL, kind TEXT NOT NULL,
          bytes INTEGER NOT NULL DEFAULT 0, usdc INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL)`,
        `CREATE TABLE IF NOT EXISTS bav_rate_events (token TEXT PRIMARY KEY,
          wallet TEXT NOT NULL, kind TEXT NOT NULL, created_at INTEGER NOT NULL)`,
        `CREATE INDEX IF NOT EXISTS idx_bav_rate ON bav_rate_events
          (wallet, kind, created_at)`,
        // 5B: every sample change keeps immutable history.
        `CREATE TABLE IF NOT EXISTS bav_sample_history (
          id INTEGER PRIMARY KEY AUTOINCREMENT, content_hash TEXT NOT NULL,
          old_sample_hash TEXT, new_sample_hash TEXT NOT NULL,
          artist TEXT NOT NULL, created_at INTEGER NOT NULL)`,
        // 70: watermark trace only (no listening history): one row per
        // consumed stream session, 1-year retention, operator-query
        // only (no endpoint), expired rows pruned on stream.
        `CREATE TABLE IF NOT EXISTS bav_watermark_traces (
          watermark_id TEXT PRIMARY KEY, wallet TEXT NOT NULL,
          content_hash TEXT NOT NULL, sample INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL)`,
        `CREATE INDEX IF NOT EXISTS idx_bav_wm_expires
          ON bav_watermark_traces (expires_at)`,
        // First-writer contentHash reservation, bound to one wallet.
        // state: reserved -> committing (one commit claim) -> row
        // deleted on commit; expiry lets a dead reservation be taken.
        `CREATE TABLE IF NOT EXISTS bav_reservations (
          content_hash TEXT NOT NULL, role TEXT NOT NULL,
          wallet TEXT NOT NULL, plain_bytes INTEGER NOT NULL DEFAULT 0,
          sample_hash TEXT, state TEXT NOT NULL DEFAULT 'reserved',
          commit_token TEXT, expires_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (content_hash, role))`
      ]) await db.prepare(sql).bind().run();
    })();
    return schemaReady;
  }
  const changes = (res) => res?.meta?.changes;
  // Insert-then-count: the caller's own event is in the count, so
  // concurrent callers cannot all slip under the cap; over-cap
  // callers remove their event and are refused.
  async function rateLimit(wallet, kind, cap, windowMs = 3600_000) {
    await ensureSchema();
    const w = String(wallet).toLowerCase(), now = Date.now();
    const token = `${kind}:${w}:${now}:${toHex(randomBytes(8)).slice(2)}`;
    await db.prepare(
      "INSERT INTO bav_rate_events (token, wallet, kind, created_at) VALUES (?, ?, ?, ?)")
      .bind(token, w, kind, now).run();
    const row = await db.prepare(
      "SELECT COUNT(*) AS n FROM bav_rate_events WHERE wallet = ? AND kind = ? AND created_at > ?")
      .bind(w, kind, now - windowMs).first();
    if (Number(row?.n ?? 0) > cap) {
      await db.prepare("DELETE FROM bav_rate_events WHERE token = ?")
        .bind(token).run().catch(() => {});
      throw new Error(`rate limit: too many ${kind} requests this hour — wait and retry`);
    }
    // Opportunistic prune so the table cannot grow without bound.
    if (randomBytes(1)[0] < 4)
      await db.prepare("DELETE FROM bav_rate_events WHERE created_at <= ?")
        .bind(now - windowMs).run().catch(() => {});
    if (randomBytes(1)[0] < 4)
      await db.prepare("DELETE FROM nonces WHERE expires_at <= ?")
        .bind(now).run().catch(() => {}); // 70: expired nonces pruned
  }
  async function readReservation(contentHash, role) {
    await ensureSchema();
    return await db.prepare(
      "SELECT * FROM bav_reservations WHERE content_hash = ? AND role = ?")
      .bind(contentHash, role).first();
  }
  // Atomic first-writer reservation: insert, or take over only an
  // expired row / refresh our own. Returns the row; caller checks
  // the holder is itself. A live reservation by another wallet is
  // never overwritten — that is the anti-squatting binding.
  async function reserve(contentHash, role, wallet, plainBytes, sampleHash = null,
      ttlMs = 6 * 3600_000) {
    await ensureSchema();
    const w = String(wallet).toLowerCase(), now = Date.now();
    await db.prepare(
      `INSERT INTO bav_reservations (content_hash, role, wallet, plain_bytes,
         sample_hash, state, commit_token, expires_at, updated_at)
       VALUES (?, ?, ?, ?, ?, 'reserved', NULL, ?, ?)
       ON CONFLICT(content_hash, role) DO UPDATE SET
         wallet = excluded.wallet, plain_bytes = excluded.plain_bytes,
         sample_hash = excluded.sample_hash, state = 'reserved',
         commit_token = NULL, expires_at = excluded.expires_at,
         updated_at = excluded.updated_at
       WHERE bav_reservations.expires_at <= ?
          OR (bav_reservations.wallet = excluded.wallet
              AND bav_reservations.state = 'reserved')`)
      .bind(contentHash, role, w, Math.max(0, Math.floor(plainBytes) || 0),
        sampleHash, now + ttlMs, now, now).run();
    const row = await readReservation(contentHash, role);
    if (!row || !eq(row.wallet, w) || Number(row.expires_at) <= now)
      throw new Error("upload rejected: this contentHash is reserved by another wallet");
    if (row.state === "committing")
      throw new Error("commit already in progress for this contentHash — retry in a minute");
    return row;
  }
  // One commit claim per (contentHash, role): the UPDATE only lands
  // from 'reserved', so a concurrent commit — same wallet included —
  // cannot overwrite the winner's manifest/media mid-commit.
  async function claimCommit(contentHash, role, wallet) {
    await ensureSchema();
    const token = toHex(randomBytes(16)).slice(2), now = Date.now();
    const res = await db.prepare(
      `UPDATE bav_reservations SET state = 'committing', commit_token = ?,
         expires_at = ?, updated_at = ?
       WHERE content_hash = ? AND role = ? AND wallet = ? AND state = 'reserved'`)
      .bind(token, now + 900_000, now, contentHash, role,
        String(wallet).toLowerCase()).run();
    if (changes(res) !== 1) {
      const row = await readReservation(contentHash, role);
      if (!row || row.commit_token !== token)
        throw new Error("commit already in progress for this contentHash — retry in a minute");
    }
    return token;
  }
  async function releaseReservation(contentHash, role, wallet, token = null) {
    await ensureSchema();
    if (token) // failed commit: back to reserved so the artist can retry
      await db.prepare(
        `UPDATE bav_reservations SET state = 'reserved', commit_token = NULL,
           expires_at = ?, updated_at = ?
         WHERE content_hash = ? AND role = ? AND wallet = ? AND commit_token = ?`)
        .bind(Date.now() + 6 * 3600_000, Date.now(), contentHash, role,
          String(wallet).toLowerCase(), token).run().catch(() => {});
    else
      await db.prepare(
        "DELETE FROM bav_reservations WHERE content_hash = ? AND role = ? AND wallet = ?")
        .bind(contentHash, role, String(wallet).toLowerCase()).run().catch(() => {});
  }
  async function storedBytes(wallet) {
    await ensureSchema();
    const row = await db.prepare(
      "SELECT bytes_stored FROM storage_ledger WHERE wallet = ?")
      .bind(String(wallet).toLowerCase()).first();
    return Number(row?.bytes_stored ?? 0);
  }
  async function reservedBytes(wallet, exceptHash = null) {
    await ensureSchema();
    const row = await db.prepare(
      `SELECT COALESCE(SUM(plain_bytes), 0) AS n FROM bav_reservations
       WHERE wallet = ? AND expires_at > ? AND content_hash <> ?`)
      .bind(String(wallet).toLowerCase(), Date.now(), exceptHash ?? "").first();
    return Number(row?.n ?? 0);
  }
  async function checkStorageQuota(wallet, addBytes, exceptHash = null) {
    // 39B: no storage limit — accounting read only, never refuses.
    return await storedBytes(wallet) + await reservedBytes(wallet, exceptHash);
  }
  async function storageCreditMicroUsdc(wallet) {
    await ensureSchema();
    const row = await db.prepare(
      "SELECT credit_usdc FROM storage_ledger WHERE wallet = ?")
      .bind(String(wallet).toLowerCase()).first();
    return Number(row?.credit_usdc ?? 0);
  }
  // 27-revised/39B: no storage-payment gate. Kept as a no-op seam so
  // commit paths stay unchanged; storage credit is never required.
  async function checkStoragePayment(wallet, projectedBytes, addedBytes) { return; }
  // Ledger accounting, called once per newly stored object (record
  // insert / sample change / new cover), never on idempotent retries.
  async function accountStorage(wallet, kind, deltaBytes) {
    if (!deltaBytes) return;
    await ensureSchema();
    const w = String(wallet).toLowerCase(), now = new Date().toISOString();
    await db.prepare(
      `INSERT INTO storage_ledger (wallet, bytes_stored, credit_usdc,
         last_charged, updated_at) VALUES (?, ?, 0, 0, ?)
       ON CONFLICT(wallet) DO UPDATE SET
         bytes_stored = MAX(0, storage_ledger.bytes_stored + excluded.bytes_stored),
         updated_at = excluded.updated_at`)
      .bind(w, Math.floor(deltaBytes), now).run();
    await db.prepare(
      "INSERT INTO storage_events (wallet, kind, bytes, usdc, created_at) VALUES (?, ?, ?, 0, ?)")
      .bind(w, kind, Math.floor(deltaBytes), now).run();
  }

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

  // Ruling 26A: EIP-712 ONLY. Body: { wallet, ...payload,
  // signature, typed: { action, id, payloadHash, timestamp,
  // nonce } }; payloadHash must equal canonicalPayloadHash(body
  // minus signature/typed), timestamp is ms since epoch within
  // 5 minutes, nonce single-use. Any legacy `message` field
  // (BAV|... / BAV2|... plain signing) is refused outright.
  // opts.rateKind/rateCap let chunk signatures count against the
  // chunk cap instead of the generic signed cap (a 320-piece
  // master + sample is 640 fresh signatures by design, 28A).
  async function verify(b, action, id, opts = {}) {
    if (!b?.wallet || !b.signature ||
        !/^0x[0-9a-fA-F]{40}$/.test(b.wallet) ||
        b.message !== undefined ||
        !b.typed || typeof b.typed !== "object" || Array.isArray(b.typed))
      throw new Error("bad message");
    const t = b.typed;
    const keys = Object.keys(t).sort().join(",");
    if (keys !== "action,id,nonce,payloadHash,timestamp" ||
        t.action !== action || typeof t.id !== "string" ||
        t.id !== String(id) ||
        !/^0x[0-9a-fA-F]{64}$/.test(String(t.payloadHash ?? "")) ||
        !eq(t.payloadHash, canonicalPayloadHash(b)))
      throw new Error("bad message");
    if (!/^[A-Za-z0-9_-]{8,128}$/.test(t.nonce ?? ""))
      throw new Error("bad message");
    if (!Number.isSafeInteger(t.timestamp) ||
        Math.abs(Date.now() - t.timestamp) > 300_000)
      throw new Error("stale request");
    let signer;
    try {
      signer = recoverEip712Signer({ registry, wallet: b.wallet,
        action: t.action, id: t.id, payloadHash: t.payloadHash,
        timestamp: t.timestamp, nonce: t.nonce }, b.signature);
    } catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    await ensureSchema();
    // Rate cap counted only after the signature proves the wallet,
    // so nobody can exhaust another wallet's quota by naming it.
    await rateLimit(b.wallet, opts.rateKind ?? "signed",
      opts.rateCap ?? lim.signedPerHour);
    // Single-use nonce in D1, namespaced by wallet+action: primary-key
    // insert fails on replay, across every Worker instance.
    try {
      await db.prepare("INSERT INTO nonces (nonce, expires_at) VALUES (?, ?)")
        .bind(`${String(b.wallet).toLowerCase()}:${action}:${t.nonce}`,
          Date.now() + 600_000).run();
    } catch { throw new Error("replayed request"); }
  }

  function makeSession(scope, wallet, id, extra = {}, ttl = sessionTtlSeconds) {
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const jti = toHex(randomBytes(8)).slice(2);
    // Ruling 13: a stream session carries a per-session watermark id
    // derived from the session secret + binding + jti. It is never
    // returned to the client; it is embedded server-side in the
    // decrypted stream so a leaked copy traces to this session.
    const claims = { scope, wallet: String(wallet).toLowerCase(),
      id: String(id), exp, jti, ...extra };
    if (extra.stream === true)
      claims.watermarkId = toHex(hmac(sha256, enc.encode(sessionSecret),
        enc.encode(`BAV-WM-v1|${scope}|${claims.wallet}|${claims.id}|` +
          `${extra.contentHash}|${extra.sample ? "sample" : "master"}|${jti}`))
        .subarray(0, 16)).slice(2);
    const payload = b64url(enc.encode(JSON.stringify(claims)));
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

  // Ruling 10A: owned playback is never revoked and there is NO
  // key-release incident lever (Mr. Redd: "a bug waiting to happen").
  // Pause/freeze/delist stop new commerce only.
  // Ruling 13 (D+watermark): the raw track key NEVER leaves this
  // Worker. /play and /sample issue a bound stream session only;
  // POST /stream unwraps + decrypts server-side, piece by piece,
  // embeds the per-session watermark, and streams plaintext segments
  // to the player. One owner can still record what they hear, but
  // cannot extract a universal key that unlocks every copy forever.
  async function unwrapStoredKey(contentHash, record, sample) {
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
    const key = await unwrapTrackKeyAny(serverKeyring, fromB64(wrappedB64),
      record.artist, contentHash, sample);
    if (key.length !== 32) { key.fill(0); throw new Error("bad stored key"); }
    const wantKeyHash = sample ? record.sampleKeyHash : record.keyHash;
    if (wantKeyHash && !eq(sha256Hex(key), wantKeyHash)) {
      key.fill(0); throw new Error("key mismatch");
    }
    return { key, manifest: found.manifest,
      format: found.manifest.v === 2 ? "boltenc-v2" : "boltenc-v1" };
  }

  // Exact-read helper over a ciphertext ReadableStream.
  function streamReader(stream) {
    const reader = stream.getReader();
    const queue = []; let queued = 0, ended = false;
    async function fill(min) {
      while (queued < min && !ended) {
        const { done, value } = await reader.read();
        if (done) { ended = true; break; }
        queue.push(value); queued += value.length;
      }
    }
    return async function take(n) {
      await fill(n);
      if (queued < n) return null;
      const out = new Uint8Array(n); let off = 0;
      while (off < n) {
        const head = queue[0], takeN = Math.min(head.length, n - off);
        out.set(head.subarray(0, takeN), off);
        off += takeN; queued -= takeN;
        if (takeN === head.length) queue.shift();
        else queue[0] = head.subarray(takeN);
      }
      return out;
    };
  }

  // Decrypt one stored container piece by piece, calling emit(plain,
  // index) per piece (or discarding when emit is null, the verify
  // pass). Returns SHA-256(plaintext). Plaintext pieces are zeroed
  // after emit copies/queues them; the caller must not retain the
  // passed buffer beyond the call (enqueue copies via the stream).
  async function decryptContainer(contentHash, sample, key, emit) {
    const out = await streamCipher(media, legacyMedia, r2,
      mediaName(contentHash, sample));
    if (!out) throw new Error("ciphertext unavailable");
    const take = streamReader(out.stream);
    const hasher = sha256.create();
    const magic = await take(8);
    if (!magic || dec.decode(magic.subarray(0, 4)) !== "BOLT")
      throw new Error("not a .boltenc container");
    const headerLen = (magic[6] << 8) | magic[7];
    const rest = await take(headerLen - 8);
    if (!rest) throw new Error("truncated .boltenc container");
    const header = concat(magic, rest);
    if (magic[4] === 2 && headerLen === BOLTENC_V2_HEADER_LEN) {
      const parsed = parseBoltencV2Header(header);
      if (!parsed) throw new Error("unsupported .boltenc v2 header");
      for (let i = 0; i < parsed.totalPieces; i++) {
        const plainLen = parsed.sizing === 1
          ? streamPiecePlainBytes(parsed.plainBytes, i)
          : Math.min(parsed.piecePlainBytes,
              parsed.plainBytes - i * parsed.piecePlainBytes);
        const cipher = await take(plainLen + 16);
        if (!cipher) throw new Error("truncated .boltenc stream");
        const nonce = new Uint8Array(header.subarray(8, 20));
        const tail = ((nonce[8] << 24) | (nonce[9] << 16) |
          (nonce[10] << 8) | nonce[11]) >>> 0;
        const x = (tail ^ i) >>> 0;
        nonce[8] = x >>> 24; nonce[9] = (x >>> 16) & 0xff;
        nonce[10] = (x >>> 8) & 0xff; nonce[11] = x & 0xff;
        const aad = new Uint8Array(BOLTENC_V2_HEADER_LEN + 9);
        aad.set(header, 0);
        const dv = new DataView(aad.buffer);
        dv.setUint32(BOLTENC_V2_HEADER_LEN, i);
        dv.setUint32(BOLTENC_V2_HEADER_LEN + 4, parsed.totalPieces);
        aad[BOLTENC_V2_HEADER_LEN + 8] = i === parsed.totalPieces - 1 ? 1 : 0;
        const plain = await aesGcmDecrypt(key, nonce, aad, cipher);
        hasher.update(plain);
        if (emit) await emit(plain, i);
        plain.fill(0);
      }
    } else if (magic[4] === 1 && headerLen === BOLTENC_HEADER_LEN) {
      // Legacy v1: whole-file GCM, beta-sized cap as before.
      const bodyLen = out.bytes - BOLTENC_HEADER_LEN;
      if (bodyLen < 17 || bodyLen > 256 * 1024 * 1024 + 16)
        throw new Error("legacy .boltenc v1 too large — re-upload as v2");
      const body = await take(bodyLen);
      if (!body) throw new Error("truncated .boltenc container");
      const plain = await aesGcmDecrypt(key, header.subarray(8, 20), header, body);
      hasher.update(plain);
      if (emit) await emit(plain, 0);
      plain.fill(0);
    } else throw new Error("unsupported .boltenc container version/header");
    return toHex(hasher.digest());
  }

  // Per-session watermark (ruling 13). Honest scope: a forensic trace
  // for leaked copies, not copy prevention. Container trailer every
  // player ignores (MP4 free box / WAV LIST INFO / MP3 ID3v1-style
  // tag) + WAV PCM LSB embedding when the data chunk is in piece 0.
  // Stripping metadata or re-encoding defeats the trailer; recording
  // playback is always possible. What ruling 13 removes is the
  // universal-key extraction, permanently unlocking every copy.
  function watermarkTrailer(mediaType, watermarkId) {
    const payload = enc.encode(`BAVWM1:${watermarkId}`);
    if (Number(mediaType) === 1) { // MP4 free box
      const out = new Uint8Array(8 + payload.length);
      new DataView(out.buffer).setUint32(0, out.length);
      out.set(enc.encode("free"), 4); out.set(payload, 8);
      return out;
    }
    if (Number(mediaType) === 2) { // WAV LIST/INFO chunk
      const body = concat(enc.encode("INFO"), payload);
      const out = new Uint8Array(8 + body.length + (body.length % 2));
      out.set(enc.encode("LIST"), 0);
      new DataView(out.buffer).setUint32(4, body.length, true);
      out.set(body, 8);
      return out;
    }
    const out = new Uint8Array(128).fill(0x20); // MP3 ID3v1-style
    out.set(enc.encode("TAG"), 0); out.set(payload, 3);
    return out;
  }
  function embedWavLsb(plain, watermarkId) {
    if (plain.length < 4096 ||
        dec.decode(plain.subarray(0, 4)) !== "RIFF" ||
        dec.decode(plain.subarray(8, 12)) !== "WAVE") return plain;
    let dataAt = -1;
    for (let i = 12; i + 8 <= Math.min(plain.length, 4096); i++)
      if (dec.decode(plain.subarray(i, i + 4)) === "data") { dataAt = i + 8; break; }
    if (dataAt < 0) return plain;
    const id = fromHex(watermarkId);
    const out = new Uint8Array(plain);
    // 128 bits, 3 repeats, LSB of each 16-bit sample's low byte.
    for (let r = 0; r < 3; r++)
      for (let bit = 0; bit < 128; bit++) {
        const at = dataAt + (r * 128 + bit) * 2;
        if (at >= out.length) return out;
        out[at] = (out[at] & 0xfe) |
          ((id[bit >> 3] >> (7 - (bit & 7))) & 1);
      }
    return out;
  }

  async function validateCipherPart(part, plainHash, label, labelHash = plainHash, artist) {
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
    if (wrapped.length !== WRAPPED_KEY_BYTES || (wrapped[0] !== 2 && wrapped[0] !== 3))
      throw new Error(`${label} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM}); RSA wraps are rejected`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part.keyHash ?? ""))
      throw new Error(`${label} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    let unwrapped;
    try {
      unwrapped = await unwrapTrackKeyAny(serverKeyring, wrapped, artist,
        labelHash, label === "sample");
    } catch {
      throw new Error(`${label} wrappedKey does not unwrap under the BAV-KEY-WRAP-v3/v2 label for this artist and contentHash`);
    }
    const wrapOk = unwrapped.length === 32 && eq(sha256Hex(unwrapped), part.keyHash);
    if (!wrapOk) { unwrapped.fill(0); throw new Error(`${label} wrappedKey does not match keyHash`); }
    // Server-side content proof (anti-squatting): decrypt the v1
    // container and require SHA-256(plaintext) == the claimed hash.
    // Garbage ciphertext can no longer claim a contentHash. The
    // plaintext exists only inside this check and is zeroed after.
    let plain;
    try {
      plain = await aesGcmDecrypt(unwrapped, cipher.subarray(8, 20),
        cipher.subarray(0, BOLTENC_HEADER_LEN), cipher.subarray(BOLTENC_HEADER_LEN));
    } catch {
      unwrapped.fill(0);
      throw new Error(`${label} ciphertext does not decrypt under its track key — re-encrypt and retry`);
    }
    const plainOk = eq(sha256Hex(plain), plainHash);
    const probe = plainOk ? probeMediaDuration(
      plain.subarray(0, 262144), plain, plain.length) : null;
    plain.fill(0); unwrapped.fill(0);
    if (!plainOk)
      throw new Error(`${label} plaintext hash does not match the claimed ${label === "sample" ? "sampleHash" : "contentHash"} — upload rejected`);
    return { cipher, ciphertextHash, wrapped,
      keyHash: String(part.keyHash).toLowerCase(),
      plainBytes: cipher.length - BOLTENC_HEADER_LEN - 16,
      durationSeconds: probe ? probe.seconds : null,
      durationExact: probe ? probe.exact : false,
      mediaFormat: probe ? probe.format : null };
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
    // Fast path: a presented key line names its token, so check that
    // one token directly instead of scanning the wallet (the scan
    // was an RPC-amplification lever: balance + 2 reads x 1000).
    // The full scan remains only to give the right refusal reason
    // when no line was presented.
    const ownedEntry = [];
    if (wotsLine && typeof wotsLine === "object" &&
        /^\d+$/.test(String(wotsLine.tokenId ?? ""))) {
      try {
        const tid = Number(await bav.fileTrack(wotsLine.tokenId));
        if (tid > 0) ownedEntry.push({ tokenId: BigInt(wotsLine.tokenId), trackId: tid });
      } catch { return { allowed: false, configured: true,
        reason: "the chain read failed or is still syncing — wait a minute and try again" }; }
    } else {
      let balance;
      try { balance = Number(await bav.balanceOf(wallet)); }
      catch { return { allowed: false, configured: true,
        reason: "the chain read failed or is still syncing — wait a minute and try again" }; }
      const scan = Math.min(balance, 1000); // app SCAN_LIMIT parity
      try {
        for (let i = 0; i < scan; i++) {
          const tokenId = await bav.tokenOfOwnerByIndex(wallet, i);
          const tid = Number(await bav.fileTrack(tokenId));
          if (tid > 0) ownedEntry.push({ tokenId, trackId: tid });
        }
      } catch { return { allowed: false, configured: true,
        reason: "the chain read failed or is still syncing — wait a minute and try again" }; }
    }
    if (!ownedEntry.length)
      return { allowed: false, configured: true,
        reason: wotsLine && typeof wotsLine === "object"
          ? "the key line presented is not for your entry key — Sync with library to reprint your key file"
          : "no entry key in this wallet — Bolted is invite-only and entry is a key copy a member gifts you (it carries the 45-minute work with it); samples and the storefront stay open" };
    if (!wotsLine || typeof wotsLine !== "object")
      return { allowed: false, configured: true,
        reason: "your entry key is in this wallet, but no key line was presented — load your .bolt key file and Sync with library (you sync it yourself; nothing auto-syncs)" };
    let lastWhy = "your entry key line did not verify — Sync with library, then try again";
    for (const { tokenId, trackId: entryTid } of ownedEntry) {
      if (String(wotsLine.tokenId) !== String(tokenId)) continue;
      try {
        const [owner, playable, anchoredPkHash] = await Promise.all([
          bav.ownerOf(tokenId), bav.canPlay(tokenId, wallet),
          bav.tokenWotsPkHash(tokenId)
        ]);
        if (!eq(owner, wallet)) { lastWhy = "the entry key is not in this wallet anymore — a member can gift you back in"; continue; }
        if (!playable) { lastWhy = "entry playback is not open for this wallet yet (profile, anchor, or ownership check; pause/freeze/delist never revoke a paid key)"; continue; }
        verifyWotsLine({ registry, wallet, tokenId,
          trackId: entryTid, anchoredPkHash, line: wotsLine });
        return { allowed: true, configured: true, via: "key",
          tokenId: Number(tokenId) };
      } catch (e) {
        lastWhy = String(e.message || e).replace(/^unlock alignment failed: /, "");
      }
    }
    if (!ownedEntry.some((t) => String(t.tokenId) === String(wotsLine.tokenId)))
      lastWhy = "the key line presented is not for your entry key — Sync with library to reprint your key file";
    return { allowed: false, configured: true, reason: lastWhy };
  }
  async function requireEntry(b) {
    const gate = await checkEntry(b.wallet, b.entryWots);
    if (!gate.allowed)
      throw new Error(`entry key required: ${gate.reason}`);
    return gate;
  }

  // ---- Streaming v2 upload (signed session open, then a FRESH
  // EIP-712 signature per chunk and at commit — ruling 28A) ----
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
  async function validateWrapped(part, contentHash, role, artist) {
    let wrapped;
    try { wrapped = fromB64(part?.wrappedKey); } catch { wrapped = new Uint8Array(0); }
    if (wrapped.length !== WRAPPED_KEY_BYTES || (wrapped[0] !== 2 && wrapped[0] !== 3))
      throw new Error(`${role} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM})`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part?.keyHash ?? ""))
      throw new Error(`${role} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part?.ciphertextHash ?? ""))
      throw new Error(`${role} ciphertextHash (SHA-256 of the container, 0x + 64 hex) required`);
    let unwrapped;
    try {
      unwrapped = await unwrapTrackKeyAny(serverKeyring, wrapped, artist,
        contentHash, role === "sample");
    }
    catch { throw new Error(`${role} wrappedKey does not unwrap under the BAV-KEY-WRAP-v3/v2 label for this artist and contentHash`); }
    const ok = unwrapped.length === 32 && eq(sha256Hex(unwrapped), part.keyHash);
    if (!ok) { unwrapped.fill(0); throw new Error(`${role} wrappedKey does not match keyHash`); }
    // trackKey is handed to completeStream for the decrypt-verify
    // pass; the caller zeroes it in a finally block.
    return { wrapped, keyHash: String(part.keyHash).toLowerCase(),
      ciphertextHash: String(part.ciphertextHash).toLowerCase(),
      trackKey: unwrapped };
  }
  // Complete a v2 stream: R2 multipart primary + .bak, head-size
  // check, then a full server-side decrypt-verify pass, manifests
  // last. KV fallback: pieces already put. Verification is the
  // anti-squatting core: every piece's GCM tag must verify under
  // the unwrapped track key and SHA-256(plaintext) must equal the
  // claimed contentHash/sampleHash, so garbage ciphertext can never
  // claim a hash. The manifest sha256 is recomputed here, never
  // caller-supplied: whole-container SHA-256 up to 128 MB (caller
  // hash must match), above that a piece-chain digest
  // sha256(concat(sha256(wirePiece))) via native digests, marked
  // sha256Kind "piece-chain-v1" — hashing 2 GB twice in JS would
  // blow the commit window; plaintext hashing is the one JS pass.
  async function completeStream(claims, part, contentHash, role, trackKey, plainHash) {
    const name = mediaName(contentHash, role === "sample");
    const bytes = BOLTENC_V2_HEADER_LEN + claims.plainBytes + 16 * claims.totalPieces;
    // Idempotent retry after a verified commit whose response was
    // lost: the verified manifest is the receipt; do not re-read
    // gigabytes to prove the same thing twice.
    const prior = await readManifest(media, legacyMedia, name);
    if (prior?.manifest?.verifiedPlainHash &&
        eq(prior.manifest.verifiedPlainHash, plainHash) &&
        prior.manifest.keyHash && eq(prior.manifest.keyHash, part.keyHash ?? "") &&
        prior.manifest.bytes === bytes && prior.manifest.sha256 &&
        // Pre-attestation manifests carry no duration probe; fall
        // through to the full verify pass once so the manifest the
        // attestor signs from always has verified duration/bytes.
        prior.manifest.durationProbed === true) {
      if (r2) {
        const head = await r2.head(name).catch(() => null);
        if (!head || head.size !== bytes)
          throw new Error("stored ciphertext size mismatch — resume upload");
      }
      await media.delete?.(uploadStateKey(contentHash, role)).catch?.(() => {});
      await deleteUploadParts(contentHash, role, claims.sessionId, claims.totalPieces);
      return prior.manifest;
    }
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
    // Proven garbage under this hash: clear objects/state so a
    // clean re-upload is possible and nothing squats the name.
    const cleanupGarbage = async () => {
      if (r2) {
        await r2.delete?.(name).catch?.(() => {});
        await r2.delete?.(`${name}.bak`).catch?.(() => {});
      } else if (media.delete) {
        for (let i = 0; i < claims.totalPieces; i++) {
          await media.delete(chunkKey(name, i)).catch(() => {});
          await media.delete(`${name}.bak#${i}`).catch(() => {});
        }
      }
      await media.delete?.(manifestKey(name)).catch?.(() => {});
      await media.delete?.(`${name}.bak#manifest`).catch?.(() => {});
      await media.delete?.(uploadStateKey(contentHash, role)).catch?.(() => {});
      await deleteUploadParts(contentHash, role, claims.sessionId, claims.totalPieces);
    };
    // Decrypt-verify pass, piece by piece (never whole-object).
    const wholeHash = bytes <= 128 * 1024 * 1024;
    const plainHasher = sha256.create();
    const cipherHasher = wholeHash ? sha256.create() : null;
    const pieceDigests = [];
    let header = null, offset = 0;
    // Ruling 12A: capture plaintext head+tail during the verify
    // pass for the duration probe (transient, zeroed after).
    let probeHead = null, probeTail = null;
    try {
      for (let i = 0; i < claims.totalPieces; i++) {
        const wireLen = streamPieceWireBytes(claims.plainBytes, claims.totalPieces, i);
        let wire;
        if (r2) {
          const obj = await r2.get(name, { range: { offset, length: wireLen } })
            .catch(() => null);
          if (!obj) throw new Error("stored ciphertext unreadable — resume upload");
          wire = new Uint8Array(await obj.arrayBuffer());
        } else {
          const buf = await media.get(chunkKey(name, i), "arrayBuffer").catch(() => null);
          if (!buf) throw new Error(`missing chunk ${i} — resume upload`);
          wire = new Uint8Array(buf);
        }
        if (wire.length !== wireLen)
          throw new Error("stored ciphertext size mismatch — resume upload");
        offset += wireLen;
        if (wholeHash) cipherHasher.update(wire);
        else pieceDigests.push(new Uint8Array(
          await crypto.subtle.digest("SHA-256", wire)));
        let body = wire;
        if (i === 0) {
          header = wire.subarray(0, BOLTENC_V2_HEADER_LEN);
          const parsed = parseBoltencV2Header(header);
          if (!parsed || parsed.sizing !== 1 ||
              parsed.plainBytes !== claims.plainBytes ||
              parsed.totalPieces !== claims.totalPieces)
            throw new Error(`${role} is not a .boltenc v2 container`);
          body = wire.subarray(BOLTENC_V2_HEADER_LEN);
        }
        const nonce = new Uint8Array(header.subarray(8, 20));
        const tail = ((nonce[8] << 24) | (nonce[9] << 16) |
          (nonce[10] << 8) | nonce[11]) >>> 0;
        const x = (tail ^ i) >>> 0;
        nonce[8] = x >>> 24; nonce[9] = (x >>> 16) & 0xff;
        nonce[10] = (x >>> 8) & 0xff; nonce[11] = x & 0xff;
        const aad = new Uint8Array(BOLTENC_V2_HEADER_LEN + 9);
        aad.set(header, 0);
        const dv = new DataView(aad.buffer);
        dv.setUint32(BOLTENC_V2_HEADER_LEN, i);
        dv.setUint32(BOLTENC_V2_HEADER_LEN + 4, claims.totalPieces);
        aad[BOLTENC_V2_HEADER_LEN + 8] = i === claims.totalPieces - 1 ? 1 : 0;
        let plain;
        try {
          plain = await aesGcmDecrypt(trackKey, nonce, aad, body);
        } catch {
          const e = new Error(
            `${role} ciphertext does not decrypt under its track key — re-encrypt and re-upload`);
          e.verifyMismatch = true; throw e;
        }
        if (plain.length !== streamPiecePlainBytes(claims.plainBytes, i)) {
          plain.fill(0);
          const e = new Error(`${role} piece size mismatch — re-upload`);
          e.verifyMismatch = true; throw e;
        }
        plainHasher.update(plain);
        if (i === 0) probeHead = plain.slice(0, 262144);
        if (i === claims.totalPieces - 1) probeTail = plain.slice();
        plain.fill(0);
      }
    } catch (e) {
      if (e.verifyMismatch) await cleanupGarbage();
      throw e;
    }
    if (!eq(toHex(plainHasher.digest()), plainHash)) {
      await cleanupGarbage();
      throw new Error(
        `${role} plaintext hash does not match the claimed ` +
        `${role === "sample" ? "sampleHash" : "contentHash"} — upload rejected`);
    }
    const serverCipherHash = wholeHash
      ? toHex(cipherHasher.digest())
      : sha256Hex(concat(...pieceDigests));
    if (wholeHash && part.ciphertextHash &&
        !eq(part.ciphertextHash, serverCipherHash))
      throw new Error(`${role} ciphertextHash does not match the stored ciphertext`);
    const probe = probeMediaDuration(probeHead, probeTail,
      claims.plainBytes);
    probeHead?.fill(0); probeTail?.fill(0);
    const manifest = { v: 2, chunks: claims.totalPieces, bytes,
      plainBytes: claims.plainBytes, piecePlainBytes: STREAM_PIECE_PLAIN_BYTES,
      sha256: serverCipherHash,
      sha256Kind: wholeHash ? "container" : "piece-chain-v1",
      verifiedPlainHash: String(plainHash).toLowerCase(),
      keyHash: String(part.keyHash).toLowerCase(),
      durationProbed: true,
      durationSeconds: probe ? probe.seconds : null,
      durationExact: probe ? probe.exact : false,
      mediaFormat: probe ? probe.format : null,
      storage: r2 ? "r2-object" : "kv-pieces" };
    await media.put(manifestKey(name), JSON.stringify(manifest));
    await media.put(`${name}.bak#manifest`, JSON.stringify(manifest));
    await media.delete?.(uploadStateKey(contentHash, role)).catch?.(() => {});
    await deleteUploadParts(contentHash, role, claims.sessionId, claims.totalPieces);
    return manifest;
  }

  // ---- Ruling 11A sponsor-gas policy gate ----
  // Manifest-last, hash-bound, fail-closed: no authorization exists
  // until the upload commit point (manifest, written last) is stored
  // and its sha256 equals the recorded ciphertextHash for this exact
  // contentHash/artist. Any missing/mismatched hash = no sponsorship.
  // The token binds wallet+chain+registry+action+all three hashes+cap
  // and states usdcCovered "0": a paymaster consuming it may pay gas
  // only, never price/fees/storage. Disabled by default.
  async function sponsorBinding(wallet, contentHash, ciphertextHash) {
    if (!sponsorGasEnabled) throw new Error("gas sponsorship is not enabled");
    const h = String(contentHash ?? "").toLowerCase();
    const wantCipher = String(ciphertextHash ?? "").toLowerCase();
    if (!/^0x[0-9a-f]{64}$/.test(h) || !/^0x[0-9a-f]{64}$/.test(wantCipher))
      throw new Error("gas sponsorship unavailable (hash binding required)");
    const record = await readRecord(h);
    if (!record || !eq(record.artist, wallet) ||
        !eq(record.ciphertextHash ?? "", wantCipher))
      throw new Error("gas sponsorship unavailable (hash binding required)");
    const found = await readManifest(media, legacyMedia, mediaName(h, false));
    if (!found || !found.manifest.sha256 ||
        !eq(found.manifest.sha256, wantCipher) ||
        !Number.isInteger(found.manifest.bytes) || found.manifest.bytes < 1 ||
        !Number.isInteger(found.manifest.chunks) || found.manifest.chunks < 1)
      throw new Error("gas sponsorship unavailable (manifest not committed)");
    const manifestHash = sha256Hex(enc.encode(JSON.stringify({
      v: found.manifest.v, chunks: found.manifest.chunks,
      bytes: found.manifest.bytes, sha256: String(found.manifest.sha256).toLowerCase(),
      ...(found.manifest.plainBytes ? { plainBytes: found.manifest.plainBytes } : {})
    })));
    return { contentHash: h, ciphertextHash: wantCipher, manifestHash };
  }
  function sponsorClaims(wallet, binding) {
    return { action: SPONSOR_GAS_ACTION, chainId: CHAIN_ID,
      registry: String(registry).toLowerCase(),
      wallet: String(wallet).toLowerCase(), ...binding,
      covers: "gas-only", usdcCovered: "0",
      maxGasWei: sponsorCapWei.toString() };
  }
  // Calldata binding: sponsorship covers exactly one call shape —
  // V1 createTrack(uint8,bytes32,string,string,string,string,uint256)
  // or, after the 50A flip, V2
  // createTrack(uint256,bytes32,uint8,string,string,bytes32,string,uint256,bool,uint256) — to the
  // registry, value 0, contentHash argument == bound contentHash.
  const CREATE_TRACK_SELECTOR = toHex(keccak_256(enc.encode(registryV2
    ? "createTrack(uint256,bytes32,uint8,string,string,bytes32,string,uint256,bool,uint256)"
    : "createTrack(uint8,bytes32,string,string,string,string,uint256)"))
    .subarray(0, 4));
  // Ruling 12A: attested genesis has identical leading words
  // (price, contentHash, ..., durationMinutes at word 6).
  const CREATE_TRACK_ATTESTED_SELECTOR = toHex(keccak_256(enc.encode(
    "createTrackAttested(uint256,bytes32,uint8,string,string,bytes32,string,uint256,bool,uint256,uint256,bytes)"))
    .subarray(0, 4));
  function checkSponsorCalldata(b, contentHash) {
    const fail = () => {
      throw new Error("gas sponsorship unavailable (calldata binding mismatch)");
    };
    if (b.to !== undefined && !eq(b.to, registry)) fail();
    const value = b.valueWei ?? b.value ?? "0";
    let valueOk = false;
    try { valueOk = BigInt(String(value)) === 0n; } catch { valueOk = false; }
    if (!valueOk) fail();
    if (typeof b.calldata !== "string" ||
        !/^0x[0-9a-fA-F]+$/.test(b.calldata) || b.calldata.length % 2)
      fail();
    const data = fromHex(b.calldata);
    if (data.length < 4 + 7 * 32) fail();
    if (!eq(toHex(data.subarray(0, 4)), CREATE_TRACK_SELECTOR) &&
        !(registryV2 &&
          eq(toHex(data.subarray(0, 4)), CREATE_TRACK_ATTESTED_SELECTOR)))
      fail();
    // word 1 = contentHash (bytes32) in both generations
    if (!eq(toHex(data.subarray(4 + 32, 4 + 64)), contentHash)) fail();
    if (registryV2) { // ruling 4C: sponsored registration clears floor
      const price = BigInt(toHex(data.subarray(4, 36)));
      const minutes = BigInt(toHex(data.subarray(4 + 6 * 32, 4 + 7 * 32)));
      if (minutes < 45n || price < 450000n || price < minutes * 10000n) fail();
    }
    return sha256Hex(data);
  }

  // ---- Ruling 12A attestation + 6B tracklist store ----
  // The attestor signs ONLY what this server verified from stored
  // media: record artist == requesting wallet, manifest present
  // (commit point), storageBytes = manifest container bytes,
  // durationMinutes = ceil(probed seconds/60) from the commit-time
  // probe. Inexact/absent probe fails closed unless the operator
  // explicitly set ATTESTOR_ALLOW_UNPROBED=1 (documented risk: the
  // declared duration is then creator-trusted). Expiry 1 hour;
  // registry digests are single-use on-chain.
  const ATTEST_KINDS = new Set(["createTrack", "claimV1Genesis",
    "addPart", "replacePart", "setSample", "setTracklist", "setCover"]);
  function attestUint(v, name, min = 0) {
    let n; try { n = BigInt(String(v)); } catch { n = -1n; }
    if (n < BigInt(min) || n > 2n ** 255n)
      throw new Error(`bad attestation ${name}`);
    return n;
  }
  async function storedManifest(contentHash, sample = false) {
    const found = await readManifest(media, legacyMedia,
      mediaName(contentHash, sample));
    if (!found) throw new Error(
      "attestation refused: stored media manifest not committed — finish the upload commit first");
    return found.manifest;
  }
  function verifiedMinutes(manifest, declared) {
    const seconds = Number(manifest.durationSeconds);
    if (manifest.durationProbed === true && seconds > 0 &&
        manifest.durationExact) {
      const minutes = Math.ceil(seconds / 60);
      if (Number(declared) !== minutes)
        throw new Error(`attestation refused: durationMinutes must be ${minutes} (verified from stored media), not ${declared}`);
      return minutes;
    }
    if (!allowUnprobed)
      throw new Error("attestation refused: duration could not be verified exactly from stored media (re-encode as WAV, MP4 with mvhd, or MP3 with Xing header; or operator sets ATTESTOR_ALLOW_UNPROBED=1)");
    return Number(declared);
  }
  async function attestRoute(b) {
    if (!registryV2)
      throw new Error("attestation opens at the V2 registry flip");
    if (!attestorAddr)
      throw new Error("attestation is not configured on this server (ATTESTOR_PRIVATE_KEY secret unset) — plain registry paths revert once the on-chain attestor is set, so this fails closed");
    const kind = String(b.kind ?? "");
    if (!ATTEST_KINDS.has(kind)) throw new Error("bad attestation kind");
    await verify(b, "attest", kind);
    const expiry = Math.floor(Date.now() / 1000) + 3600;
    const base = { artist: String(b.wallet).toLowerCase(),
      registry, expiry };
    let fields, verified = {};
    if (kind === "createTrack" || kind === "claimV1Genesis" ||
        kind === "addPart" || kind === "replacePart") {
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      if (!/^0x[0-9a-f]{64}$/.test(contentHash))
        throw new Error("bad attestation contentHash");
      const record = await readRecord(contentHash);
      if (!record || !eq(record.artist, b.wallet))
        throw new Error("attestation refused: this contentHash is not stored under your wallet");
      if (!uriMatchesIssued(b.mediaURI, record.mediaURI))
        throw new Error("attestation refused: mediaURI is not the URI this server issued for the stored media");
      const manifest = await storedManifest(contentHash);
      const mediaType = Number(b.mediaType);
      if (![1, 2, 3].includes(mediaType))
        throw new Error("bad attestation mediaType");
      const minutes = verifiedMinutes(manifest, b.durationMinutes);
      verified = { durationMinutes: minutes,
        durationSeconds: manifest.durationSeconds ?? null,
        durationExact: !!manifest.durationExact,
        storageBytes: manifest.bytes };
      fields = { ...base, contentHash, mediaURI: String(b.mediaURI),
        mediaType, durationMinutes: minutes };
      if (kind === "createTrack" || kind === "claimV1Genesis") {
        fields.price = attestUint(b.price, "price", 1);
        fields.sampleURI = String(b.sampleURI ?? "");
        fields.coverURI = String(b.coverURI ?? "");
        if (!fields.sampleURI || !fields.coverURI)
          throw new Error("bad attestation sampleURI/coverURI");
        // A worker-issued sample URI must be the stored sample;
        // external plain sample URIs stay creator-declared (public
        // marketing clip, disclosed in terms).
        if (/\.sample\.boltenc($|\?)/.test(fields.sampleURI) &&
            !uriMatchesIssued(fields.sampleURI, record.sampleURI ?? ""))
          throw new Error("attestation refused: sampleURI is not the stored sample for this work");
        const coverM = fields.coverURI.match(
          /\/cover\/([0-9a-f]{64}\.(?:jpg|png|webp))$/);
        if (coverM && !(await storeGet(`cover/${coverM[1]}`, "arrayBuffer")))
          throw new Error("attestation refused: coverURI is not a stored cover on this server");
        // Fixes 3/4/5: explicit label + genesis sample hash + storage
        // bytes are bound into the attestation. Stored sample hash
        // wins; external sample hash is creator-declared nonzero.
        fields.explicit = b.explicit === true;
        fields.storageBytes = manifest.bytes;
        const declaredSampleHash = String(b.sampleHash ?? "").toLowerCase();
        fields.sampleHash = (record.sampleHash ?? declaredSampleHash).toLowerCase();
        if (!/^0x[0-9a-f]{64}$/.test(fields.sampleHash) ||
            /^0x0{64}$/.test(fields.sampleHash))
          throw new Error("bad attestation sampleHash");
        verified = { ...verified, sampleHash: fields.sampleHash,
          explicit: fields.explicit };
        if (kind === "claimV1Genesis")
          fields.v1TrackId = attestUint(b.v1TrackId, "v1TrackId", 1);
      } else {
        fields.trackId = attestUint(b.trackId, "trackId", 1);
        fields.storageBytes = manifest.bytes;
        fields.explicit = b.explicit === true;
        if (kind === "replacePart")
          fields.partIndex = attestUint(b.partIndex, "partIndex", 0);
      }
    } else if (kind === "setSample") {
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      const sampleHash = String(b.sampleHash ?? "").toLowerCase();
      if (!/^0x[0-9a-f]{64}$/.test(contentHash) ||
          !/^0x[0-9a-f]{64}$/.test(sampleHash))
        throw new Error("bad attestation contentHash/sampleHash");
      const record = await readRecord(contentHash);
      if (!record || !eq(record.artist, b.wallet) ||
          !eq(record.sampleHash ?? "", sampleHash) ||
          !uriMatchesIssued(b.sampleURI, record.sampleURI ?? ""))
        throw new Error("attestation refused: sample is not the stored sample for this work under your wallet");
      const manifest = await storedManifest(contentHash, true);
      fields = { ...base, trackId: attestUint(b.trackId, "trackId", 1),
        contentHash: sampleHash, uri: String(b.sampleURI),
        storageBytes: manifest.bytes };
      verified = { storageBytes: manifest.bytes };
    } else if (kind === "setCover") {
      const uri = String(b.coverURI ?? "");
      const m = uri.match(/\/cover\/([0-9a-f]{64}\.(?:jpg|png|webp))$/);
      if (!m) throw new Error("attestation refused: coverURI is not a stored cover on this server");
      const stored = await storeGet(`cover/${m[1]}`, "arrayBuffer");
      if (!stored) throw new Error("attestation refused: stored cover not found");
      const bytes = stored.byteLength ?? stored.length;
      fields = { ...base, trackId: attestUint(b.trackId, "trackId", 1),
        contentHash: toHex(keccak_256(enc.encode(uri))), uri,
        storageBytes: bytes };
      verified = { storageBytes: bytes };
    } else { // setTracklist: only worker-stored tracklist text
      const uri = String(b.tracklistURI ?? "");
      const m = uri.match(/\/tracklist\/([0-9a-f]{64})\.txt$/);
      if (!m)
        throw new Error("attestation refused: tracklist must be uploaded to this server first (POST /tracklist) so its bytes can be verified");
      const stored = await storeGet(`tracklist/${m[1]}.txt`, "text");
      if (stored === null || stored === undefined)
        throw new Error("attestation refused: stored tracklist not found");
      const bytes = enc.encode(String(stored)).length;
      if (sha256Hex(enc.encode(String(stored))).slice(2) !== m[1])
        throw new Error("attestation refused: stored tracklist hash mismatch");
      fields = { ...base, trackId: attestUint(b.trackId, "trackId", 1),
        // Contract binds keccak256(tracklistURI) as the hash word.
        contentHash: toHex(keccak_256(enc.encode(uri))),
        uri, storageBytes: bytes };
      verified = { storageBytes: bytes };
    }
    const digest = attestationDigest(kind, fields);
    return { json: { kind, attestor: attestorAddr, expiry,
      signature: signAttestation(attestorKey, digest),
      digest: toHex(digest), ...verified } };
  }
  // 6B tracklist store: creator uploads plain text (<=64 KB), stored
  // content-addressed and served public like covers; the attestor
  // then verifies exact bytes from the store, never a declaration.
  async function tracklistRoute(b) {
    await verify(b, "tracklist", b.trackId ?? 0);
    const text = String(b.text ?? "");
    const bytes = enc.encode(text);
    if (!bytes.length || bytes.length > 65536)
      throw new Error("tracklist text must be 1..65536 bytes");
    if (text.includes("\0"))
      throw new Error("tracklist text must be plain text");
    const trackId = Number(b.trackId ?? 0);
    if (trackId > 0) {
      let t; try { t = await bav.tracks(trackId); }
      catch { throw new Error("tracklist refused: chain read failed — retry"); }
      if (!t.exists || !eq(t.artist, b.wallet))
        throw new Error("tracklist refused: only this work's creator can store its tracklist");
    }
    const hash = sha256Hex(bytes).slice(2);
    await media.put(`tracklist/${hash}.txt`, text);
    const base = publicBaseUrl || "";
    return { json: { tracklistURI: `${base}/tracklist/${hash}.txt`,
      tracklistHash: "0x" + hash, storageBytes: bytes.length } };
  }

  return {
    entryConfig() {
      return { json: {
        configured: gateConfigured,
        required: gateRequired,
        entryTrackId: entryTrack > 0 ? entryTrack : null,
        anyBavNft: true,
        minutes: ENTRY_MINUTES,
        priceUsdc: ENTRY_PRICE_USDC,
        creatorWallet: entryCreator || null,
        inviteOnly: gateConfigured || gateRequired,
        previewOpen: true
      } };
    },

    // Signed entry check / session renewal: ownership + WOTS fresh.
    async entry(b) {
      await verify(b, "entry", gateConfigured ? entryTrack : 0);
      const gate = await checkEntry(b.wallet, b.entryWots ?? b.wots);
      return { json: {
        ...gate,
        entryTrackId: entryTrack > 0 ? entryTrack : null,
        anyBavNft: true,
        minutes: ENTRY_MINUTES,
        priceUsdc: ENTRY_PRICE_USDC,
        ...(gate.allowed ? makeSession("entry", b.wallet, entryTrack) : {})
      } };
    },

    // GET /server-key[?artist=0x..] — ruling 18A: with an artist, the
    // active generation's per-artist envelope public key (wrap v3);
    // without, the active master public key, labelled legacy v2 for
    // back-compat. A malformed artist fails closed, never falls back.
    serverKey(artist) {
      if (artist === undefined || artist === null) {
        return { json: {
          algorithm: WRAP_ALGORITHM,
          publicKey: b64(serverPublicKey),
          fingerprint: sha256Hex(serverPublicKey),
          keyId: serverKeyring.activeKeyId,
          wrapLabelVersion: 2,
          perArtist: false,
          wrapLabel: "BAV-KEY-WRAP-v2|<contentHash>|master (sample: |sample)"
        } };
      }
      const kp = deriveArtistKeypair(serverKeyring, artist);
      const json = {
        algorithm: WRAP_ALGORITHM,
        publicKey: b64(kp.publicKey),
        fingerprint: kp.fingerprint,
        keyId: kp.keyId,
        artist: kp.artist,
        wrapLabelVersion: 3,
        perArtist: true,
        wrapLabel: `BAV-KEY-WRAP-v3|${kp.keyId}|${kp.artist}|<contentHash>|master (sample: |sample)`
      };
      kp.mlkemSecretKey.fill(0); kp.x25519SecretKey.fill(0);
      return { json };
    },

    // One signed request opens the streaming upload (master and
    // optional sample). Ruling 28A: pieces then each carry the HMAC
    // session token AND a fresh EIP-712 signature (uploadChunk), and
    // the commit carries another fresh signature (uploadCommit).
    // Session itself is signed upload/0, exactly as the app sends it.
    async uploadSession(b) {
      await verify(b, "upload", 0);
      await requireEntry(b);
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      if (!/^0x[0-9a-f]{64}$/.test(contentHash)) throw new Error("bad contentHash");
      await rateLimit(b.wallet, "upload-session", lim.uploadSessionPerHour);
      const profile = await bav.profiles(b.wallet);
      if (!profile.exists) throw new Error("no on-chain profile for this wallet");
      const record = await readRecord(contentHash);
      if (record && !eq(record.artist, b.wallet)) throw new Error("upload rejected");
      // Validate descriptors before reserving, reserve first-writer
      // bound to this wallet, and charge the declared bytes against
      // the storage quota while the reservation is live — parallel
      // 2 GB sessions can no longer stack past the cap.
      const masterDesc = checkStreamDescriptor(b.master, "master");
      const sampleDesc = b.sample ? checkStreamDescriptor(b.sample, "sample") : null;
      if (b.sample && !/^0x[0-9a-fA-F]{64}$/.test(b.sample.sampleHash ?? ""))
        throw new Error("sample sampleHash (0x + 64 hex) required");
      if (b.sample && eq(b.sample.sampleHash, contentHash))
        throw new Error("sampleHash must differ from contentHash — a sample cannot be the master");
      if (!record) {
        await checkStorageQuota(b.wallet,
          masterDesc.plainBytes + (sampleDesc?.plainBytes ?? 0), contentHash);
        await reserve(contentHash, "master", b.wallet, masterDesc.plainBytes);
        if (b.sample)
          await reserve(contentHash, "sample", b.wallet,
            sampleDesc.plainBytes, String(b.sample.sampleHash).toLowerCase());
      } else if (b.sample &&
          !eq(record.sampleHash ?? "", b.sample.sampleHash)) {
        await checkStorageQuota(b.wallet, sampleDesc.plainBytes, contentHash);
        await reserve(contentHash, "sample", b.wallet,
          sampleDesc.plainBytes, String(b.sample.sampleHash).toLowerCase());
      }
      const master = await openStreamSession(b.wallet, contentHash, "master", b.master, record);
      const sample = b.sample
        ? await openStreamSession(b.wallet, contentHash, "sample", b.sample, record)
        : null;
      return { json: { contentHash, master, sample,
        piecePlainBytes: STREAM_PIECE_PLAIN_BYTES } };
    },

    // Ruling 28A: every chunk needs a FRESH EIP-712 signature in
    // addition to the bearer upload-session token. Signed
    // descriptor, exactly as the app signs it: { wallet, trackId: 0,
    // contentHash, role, index, total, sessionId, uploadSession,
    // partSha256 } with typed.action="uploadChunk",
    // typed.id=String(index), and payloadHash over that descriptor
    // — binding sessionId + index +
    // partSha256. sessionId must equal the session token's claim
    // and partSha256 must equal the server-recomputed SHA-256 of
    // the exact part bytes, else the chunk is refused unstaged.
    async uploadChunk(b, raw) {
      if (b.uploadSession) {
        const h = String(b.contentHash ?? "").toLowerCase();
        const role = b.role === "sample" ? "sample" : "master";
        const claims = uploadClaims(b.uploadSession, b.wallet, h, role);
        if (claims.alreadyStored) throw new Error("already stored — no pieces needed");
        const reservation = await readReservation(h, role);
        if (reservation && Number(reservation.expires_at) > Date.now() &&
            !eq(reservation.wallet, b.wallet))
          throw new Error("upload rejected: this contentHash is reserved by another wallet");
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
        // Part-hash + session binding, recomputed server-side from
        // the received bytes — a signature over some other part or
        // session cannot stage these bytes.
        const partSha256 = sha256Hex(bytes);
        if (!eq(b.sessionId ?? "", claims.sessionId ?? "") ||
            !eq(b.partSha256 ?? "", partSha256))
          throw new Error("chunk part hash mismatch — sign sessionId + index + partSha256 for the exact part bytes and retry");
        await verify(b, "uploadChunk", i,
          { rateKind: "chunk", rateCap: lim.chunkPerHour });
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
                bakEtag: bakPart.etag, updatedAt: Date.now(),
                partSha256 }));
            return { json: { ok: true, index: i, total, backup: true,
              partNumber: i + 1, etag: part.etag, bakEtag: bakPart.etag,
              sha256: partSha256 } };
          });
        }
        await requireBoundState(claims, h, role);
        await media.put(chunkKey(name, i), bytes);
        await media.put(`${name}.bak#${i}`, bytes);
        return { json: { ok: true, index: i, total, backup: true,
          partNumber: i + 1, etag: partSha256, bakEtag: partSha256,
          sha256: partSha256 } };
      }
      // Legacy no-session chunk path KILLED (loophole scan Critical
      // 1): a bare signature let anyone overwrite anyone's stored
      // ciphertext pieces. Pieces are accepted only under an upload
      // session bound to the reserving wallet. Old app versions
      // without sessions must update; the current app already
      // uploads exclusively through sessions.
      throw new Error("legacy uploadChunk without an upload session is disabled — reopen the upload session and retry");
    },
    // Commit (also direct + cover-only upload). Ruling 28A: a
    // FRESH EIP-712 signature is required on EVERY commit — the
    // bearer upload-session token never substitutes for it.
    // Signed exactly as the app signs it: cover-only =
    // upload/<trackId>, every other commit = uploadCommit/0. When
    // manifestHash is present, or the commit is chunked, it is
    // recomputed here as canonicalPayloadHash(body minus
    // manifestHash/signature/typed/message); a chunked v2 commit
    // must present it — mismatch or absence is refused.
    async upload(b) {
      const trackId = b.trackId ?? 0;
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      if (b.coverOnly) await verify(b, "upload", trackId);
      else await verify(b, "uploadCommit", 0);
      const manifestHash = uploadCommitManifestHash(b);
      if (manifestHash !== null || b.manifestHash !== undefined) {
        if (!manifestHash || !eq(b.manifestHash ?? "", manifestHash))
          throw new Error("manifest hash mismatch — set manifestHash to canonicalPayloadHash(commit body before manifestHash/signature/typed) and re-sign the commit");
      }
      let masterClaims = null;
      if (b.uploadSession)
        masterClaims = uploadClaims(b.uploadSession, b.wallet, contentHash, "master");
      await requireEntry(b); // member action; creator bypass inside
      if (b.plaintext !== undefined || b.fileBase64 !== undefined ||
          (b.sample && typeof b.sample === "string"))
        throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
      if (!b.coverOnly && !/^0x[0-9a-f]{64}$/.test(contentHash))
        throw new Error("bad contentHash");
      if (b.cover) await rateLimit(b.wallet, "cover", lim.coverPerHour);
      const base = publicBaseUrl.replace(/\/$/, "");
      const cover = b.cover ? validateCover(b.cover) : null;
      // Ruling 31A: any coverURI/imageURI presented at commit must
      // be this Worker's content-addressed cover path (and, when
      // cover bytes ride along, that exact cover) — external URIs
      // are refused before anything is stored.
      for (const field of ["coverURI", "imageURI"]) {
        const uri = b[field];
        if (uri === undefined || uri === null || uri === "") continue;
        if (!isContentAddressedCoverUri(uri, base) ||
            (cover && !String(uri).endsWith(`/cover/${cover.name}`)))
          throw new Error(`${field} must be this server's content-addressed /cover/<sha256>.<jpg|png|webp> URI — external cover URIs are rejected`);
      }
      const storeCover = async () => {
        if (!cover) return null;
        const key = `cover/${cover.name}`;
        const existing = await storeGet(key, "arrayBuffer");
        if (!existing) {
          await checkStorageQuota(b.wallet, cover.bytes.length);
          await checkStoragePayment(b.wallet,
            await storedBytes(b.wallet) + cover.bytes.length,
            cover.bytes.length);
          await media.put(key, cover.bytes); // dedupe: content-addressed
          await accountStorage(b.wallet, "cover", cover.bytes.length);
        }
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
      await rateLimit(b.wallet, "upload-commit", lim.uploadCommitPerHour);
      // Cover quota precheck before any commit writes, so a cover
      // refusal cannot strand a committed master without its URI.
      const coverIsNew = !!cover &&
        !(await storeGet(`cover/${cover.name}`, "arrayBuffer"));
      if (coverIsNew)
        await checkStorageQuota(b.wallet, cover.bytes.length, contentHash);
      const profile = await bav.profiles(b.wallet);
      if (!profile.exists) throw new Error("no on-chain profile for this wallet");
      if (Number(trackId) !== 0) {
        const t = await bav.tracks(trackId);
        if (!t.exists || !eq(t.artist, b.wallet)) throw new Error("not this track's artist");
        if (!eq(t.contentHash, contentHash))
          throw new Error("contentHash does not match on-chain contentHash");
      }
      const priorRecord = await readRecord(contentHash);
      if (priorRecord && !eq(priorRecord.artist, b.wallet))
        throw new Error("upload rejected");

      // Validate master + sample keys/content BEFORE writing anything,
      // so key-separation and garbage checks fail with zero writes.
      const trackKeys = [];
      const claimsHeld = []; // [role, token]
      try {
        let master = null, masterWrites = false;
        if (b.chunked?.version === 2) {
          if (!masterClaims) throw new Error("bad upload session");
          if (masterClaims.alreadyStored || priorRecord) {
            master = { cipher: new Uint8Array(0), alreadyStored: true,
              ciphertextHash: priorRecord?.ciphertextHash,
              wrapped: null, keyHash: priorRecord?.keyHash,
              plainBytes: masterClaims.plainBytes, bytes: 0 };
          } else {
            const wrappedInfo = await validateWrapped(b, contentHash, "master", b.wallet);
            trackKeys.push(wrappedInfo.trackKey);
            master = { cipher: new Uint8Array(0), ...wrappedInfo,
              plainBytes: masterClaims.plainBytes, streamed: true, bytes: 0 };
            masterWrites = true;
          }
        } else if (b.chunked) {
          // Legacy v1 chunked commit (pre-streaming app): pieces in
          // KV/R2. Now reservation-bound and decrypt-verified like
          // every other path; assembly is capped, larger legacy
          // uploads must re-upload through a v2 session.
          if (priorRecord) throw new Error("upload rejected: already stored");
          const total = Number(b.chunked.total);
          if (!Number.isInteger(total) || total < 1 ||
              total > Math.ceil(maxUploadBytes / (5 * 1024 * 1024)) + 1 ||
              Number(b.chunked.bytes) > Math.min(maxUploadBytes + 36, 128 * 1024 * 1024))
            throw new Error("legacy chunked upload over the verified-commit limit — re-upload through an upload session");
          const parts = [];
          let seen = 0;
          for (let i = 0; i < total; i++) {
            const buf = await storeGet(`${mediaName(contentHash, false)}#${i}`, "arrayBuffer");
            if (!buf) throw new Error(`missing chunk ${i} — resume upload`);
            parts.push(new Uint8Array(buf)); seen += buf.byteLength;
          }
          if (seen !== Number(b.chunked.bytes))
            throw new Error("chunk bytes mismatch — resume upload");
          const cipher = concat(...parts);
          if (!isBoltencContainer(cipher) || cipher[4] !== 1)
            throw new Error("master is not a .boltenc v1 container");
          const wrappedInfo = await validateWrapped(b, contentHash, "master", b.wallet);
          trackKeys.push(wrappedInfo.trackKey);
          if (!eq(sha256Hex(cipher), wrappedInfo.ciphertextHash))
            throw new Error("master ciphertextHash does not match the stored ciphertext");
          let plain;
          try {
            plain = await aesGcmDecrypt(wrappedInfo.trackKey,
              cipher.subarray(8, 20), cipher.subarray(0, BOLTENC_HEADER_LEN),
              cipher.subarray(BOLTENC_HEADER_LEN));
          } catch {
            throw new Error("master ciphertext does not decrypt under its track key — re-encrypt and re-upload");
          }
          const plainOk = eq(sha256Hex(plain), contentHash);
          const plainBytes = plain.length;
          const probe = plainOk ? probeMediaDuration(
            plain.subarray(0, 262144), plain, plain.length) : null;
          plain.fill(0);
          if (!plainOk)
            throw new Error("master plaintext hash does not match the claimed contentHash — upload rejected");
          master = { cipher: new Uint8Array(0), ...wrappedInfo, plainBytes,
            bytes: seen, legacyChunks: total,
            durationSeconds: probe ? probe.seconds : null,
            durationExact: probe ? probe.exact : false,
            mediaFormat: probe ? probe.format : null };
          masterWrites = true;
        } else {
          master = await validateCipherPart(b, contentHash, "master", contentHash, b.wallet);
          master.bytes = master.cipher.length;
          masterWrites = !priorRecord;
        }

        let sample = null, sampleClaims = null;
        if (b.sample?.chunked?.version === 2) {
          sampleClaims = uploadClaims(b.sample.uploadSession, b.wallet, contentHash, "sample");
          const sampleHash = String(b.sample.sampleHash ?? "").toLowerCase();
          if (!/^0x[0-9a-f]{64}$/.test(sampleHash))
            throw new Error("sample sampleHash (0x + 64 hex) required");
          if (eq(sampleHash, contentHash))
            throw new Error("sampleHash must differ from contentHash — a sample cannot be the master");
          if (!eq(sampleClaims.sampleHash ?? "", sampleHash))
            throw new Error("bad upload session");
          if (sampleClaims.alreadyStored ||
              (priorRecord && eq(priorRecord.sampleHash ?? "", sampleHash))) {
            sample = null; // identical sample already stored; keep its key
          } else {
            const wrappedInfo = await validateWrapped(b.sample, contentHash, "sample", b.wallet);
            trackKeys.push(wrappedInfo.trackKey);
            sample = { cipher: new Uint8Array(0), ...wrappedInfo, sampleHash,
              streamed: true, plainBytes: sampleClaims.plainBytes, bytes: 0 };
          }
        } else if (b.sample) {
          const sampleHash = String(b.sample.sampleHash ?? "").toLowerCase();
          if (eq(sampleHash, contentHash))
            throw new Error("sampleHash must differ from contentHash — a sample cannot be the master");
          if (priorRecord && eq(priorRecord.sampleHash ?? "", sampleHash)) {
            sample = null;
          } else {
            sample = { ...await validateCipherPart(b.sample, sampleHash, "sample", contentHash, b.wallet),
              sampleHash };
            sample.bytes = sample.cipher.length;
          }
        }

        // Sample key must never be the master key (a sample buyer
        // would hold the master key), and no track key may be reused
        // across records (a buyer of one work could decrypt another
        // whose ciphertext is public).
        const masterKeyHash = master.keyHash ?? priorRecord?.keyHash;
        if (sample && masterKeyHash && eq(sample.keyHash, masterKeyHash))
          throw new Error("sample key must differ from the master key — encrypt the sample under its own key");
        for (const [role, keyHash] of [["master", masterWrites ? master.keyHash : null],
            ["sample", sample?.keyHash]]) {
          if (!keyHash) continue;
          const clash = await db.prepare(
            `SELECT content_hash FROM records
             WHERE (key_hash = ? OR sample_key_hash = ?) AND content_hash <> ?`)
            .bind(keyHash, keyHash, contentHash).first();
          if (clash)
            throw new Error(`${role} key is already used by another track — encrypt under a fresh key`);
        }
        if (sample && priorRecord?.sampleKeyHash &&
            eq(sample.keyHash, priorRecord.sampleKeyHash))
          throw new Error("sample key must differ from the previous sample key — encrypt under a fresh key");
        // 5B (supersedes 54 sample-lock): registered sample may be
        // replaced; history below + on-chain SampleChanged record
        // old/new hash. Creator setSample + pays storage (7A).

        // Ruling 27A storage payment gate, before any commit
        // write: projected total = stored + newly stored master /
        // sample delta / new cover. Past the free first GB the
        // wallet's credit_usdc must cover one month's charge.
        const priorSampleBytes = priorRecord?.sampleHash
          ? (await readManifest(media, legacyMedia, mediaName(contentHash, true)))
              ?.manifest?.bytes ?? 0
          : 0;
        const storedWireBytes = (part, claims) => part.streamed
          ? BOLTENC_V2_HEADER_LEN + part.plainBytes + 16 * claims.totalPieces
          : part.bytes;
        const addedBytes =
          (masterWrites ? storedWireBytes(master, masterClaims) : 0) +
          (sample ? storedWireBytes(sample, sampleClaims) - priorSampleBytes : 0) +
          (coverIsNew ? cover.bytes.length : 0);
        // Other live reservations count toward the projection so
        // parallel commits cannot each pass against the same credit.
        await checkStoragePayment(b.wallet,
          await storedBytes(b.wallet) +
            await reservedBytes(b.wallet, contentHash) + addedBytes,
          addedBytes);

        // Reserve + claim the commit. Only the claim holder writes
        // manifests/media/record, so concurrent commits cannot
        // corrupt the winner (loophole scan High: commit race).
        if (masterWrites) {
          await checkStorageQuota(b.wallet,
            master.plainBytes + (sample?.plainBytes ?? 0), contentHash);
          await reserve(contentHash, "master", b.wallet, master.plainBytes);
          claimsHeld.push(["master", await claimCommit(contentHash, "master", b.wallet)]);
        }
        if (sample) {
          if (!masterWrites)
            await checkStorageQuota(b.wallet, sample.plainBytes, contentHash);
          await reserve(contentHash, "sample", b.wallet,
            sample.plainBytes, sample.sampleHash);
          claimsHeld.push(["sample", await claimCommit(contentHash, "sample", b.wallet)]);
        }
        // Re-read under the claim: a commit that started before a
        // duplicate finished must not overwrite the winner's
        // manifest/record with its stale priorRecord view.
        const freshRecord = await readRecord(contentHash);
        if (masterWrites && freshRecord && !priorRecord)
          throw new Error("already stored by a concurrent commit — retry to confirm");
        if (sample && freshRecord &&
            eq(freshRecord.sampleHash ?? "", sample.sampleHash) &&
            !eq(priorRecord?.sampleHash ?? "", sample.sampleHash))
          throw new Error("sample already stored by a concurrent commit — retry to confirm");

        if (master.streamed) {
          const manifest = await completeStream(masterClaims, b, contentHash,
            "master", master.trackKey, contentHash);
          master.ciphertextHash = manifest.sha256;
          master.bytes = manifest.bytes;
        } else if (master.legacyChunks) {
          const manifest = { v: 1, chunks: master.legacyChunks,
            bytes: master.bytes, sha256: master.ciphertextHash,
            sha256Kind: "container", verifiedPlainHash: contentHash,
            plainBytes: master.plainBytes, durationProbed: true,
            durationSeconds: master.durationSeconds ?? null,
            durationExact: master.durationExact ?? false,
            mediaFormat: master.mediaFormat ?? null };
          await media.put(`${mediaName(contentHash, false)}#manifest`, JSON.stringify(manifest));
          await media.put(`${mediaName(contentHash, false)}.bak#manifest`, JSON.stringify(manifest));
        }
        if (sample?.streamed) {
          const manifest = await completeStream(sampleClaims, b.sample,
            contentHash, "sample", sample.trackKey, sample.sampleHash);
          sample.ciphertextHash = manifest.sha256;
          sample.bytes = manifest.bytes;
        }

        let record = priorRecord;
        const alreadyStored = !!record;
        if (!record) {
          if (!master.streamed && !master.legacyChunks)
            await kvPutCipher(media, mediaName(contentHash, false),
              master.cipher, master.ciphertextHash, mediaChunkBytes,
              { plainBytes: master.plainBytes, durationProbed: true,
                durationSeconds: master.durationSeconds ?? null,
                durationExact: master.durationExact ?? false,
                mediaFormat: master.mediaFormat ?? null,
                verifiedPlainHash: contentHash });
          const mediaURI = `${base}/media/${mediaName(contentHash, false)}`;
          const inserted = await db.prepare(
            `INSERT OR IGNORE INTO records
             (content_hash, artist, media_uri, ciphertext_hash, key_hash,
              wrapped_key, created_at)
             VALUES (?, ?, ?, ?, ?, ?, ?)`)
            .bind(contentHash, String(b.wallet).toLowerCase(), mediaURI,
              master.ciphertextHash, master.keyHash, b64(master.wrapped),
              new Date().toISOString()).run();
          record = await readRecord(contentHash);
          if (!record || !eq(record.artist, b.wallet))
            throw new Error("upload rejected");
          if (changes(inserted) === 1)
            await accountStorage(b.wallet, "master", master.bytes);
        }
        if (sample && !eq(record.sampleHash ?? "", sample.sampleHash)) {
          if (!sample.streamed)
            await kvPutCipher(media, mediaName(contentHash, true),
              sample.cipher, sample.ciphertextHash, mediaChunkBytes,
              { plainBytes: sample.plainBytes, durationProbed: true,
                durationSeconds: sample.durationSeconds ?? null,
                durationExact: sample.durationExact ?? false,
                mediaFormat: sample.mediaFormat ?? null,
                verifiedPlainHash: sample.sampleHash });
          const sampleURI = `${base}/media/${mediaName(contentHash, true)}`;
          const updated = await db.prepare(
            `UPDATE records SET sample_uri = ?, sample_hash = ?,
               sample_ciphertext_hash = ?, sample_key_hash = ?,
               sample_wrapped_key = ? WHERE content_hash = ?
               AND (sample_hash IS NULL OR sample_hash <> ?)`)
            .bind(sampleURI, sample.sampleHash, sample.ciphertextHash,
              sample.keyHash, b64(sample.wrapped), contentHash,
              sample.sampleHash).run();
          if (changes(updated) === 1) {
            await accountStorage(b.wallet, "sample",
              sample.bytes - priorSampleBytes);
            await db.prepare(
              `INSERT INTO bav_sample_history
               (content_hash, old_sample_hash, new_sample_hash, artist, created_at)
               VALUES (?, ?, ?, ?, ?)`)
              .bind(contentHash, record.sampleHash ?? null, sample.sampleHash,
                String(b.wallet).toLowerCase(), Date.now()).run();
          }
          record = await readRecord(contentHash);
        }
        const imageURI = await storeCover();
        for (const [role] of claimsHeld)
          await releaseReservation(contentHash, role, b.wallet);
        claimsHeld.length = 0;
        const totalStored = await storedBytes(b.wallet);
        return { json: {
          contentHash,
          imageURI,
          mediaURI: record.mediaURI,
          sampleURI: record.sampleURI,
          sampleHash: record.sampleHash,
          ciphertextHash: record.ciphertextHash,
          sampleCiphertextHash: record.sampleCiphertextHash,
          alreadyStored,
          storageBytes: totalStored,
          storageChargeUsdPerMonth: storageChargeUsd(totalStored),
          storageChargeMicroUsdcPerMonth: storageChargeMicroUsdc(totalStored),
          storageCreditMicroUsdc: await storageCreditMicroUsdc(b.wallet),
          nextStep: Number(trackId) === 0
            ? (registryV2
              ? "register with createTrack(price, contentHash, mediaType, mediaURI, sampleURI, coverURI, durationMinutes)"
              : "register with createTrack(mediaType, contentHash, description, imageURI, sampleURI, mediaURI, price)")
            : (registryV2
              ? "record a changed sample with setSample(trackId, sampleURI, sampleHash, storageBytes) and pay added storage (7A); cover via setCover"
              : "if these URIs differ from the track's, record them with updateTrackURIs(trackId, imageURI, sampleURI, mediaURI)")
        } };
      } catch (e) {
        for (const [role, token] of claimsHeld)
          await releaseReservation(contentHash, role, b.wallet, token);
        throw e;
      } finally {
        for (const k of trackKeys) k.fill(0);
      }
    },
    async attest(b) { return attestRoute(b); },
    // Ruling 43A + crypto-only launch (2026-12-27): fiat dormant,
    // checkout fails closed with the escrow rule stated. A provider
    // integration must implement escrow-until-dispute-window-close
    // (app/bav-policy.mjs escrowState) before this may settle.
    async fiatCheckout(b) {
      throw new Error("crypto-only launch: fiat window dormant/not wired — crypto wallet payment only; Stripe/PayPal/Plaid proceeds will escrow until the dispute window closes (chargeback refunds from escrow, never the artist after release)");
    },
    async tracklist(b) { return tracklistRoute(b); },
    async tracklistGet(name) {
      const m = String(name).match(/^([0-9a-f]{64})\.txt$/);
      if (!m) throw new Error("not found");
      const text = await storeGet(`tracklist/${m[1]}.txt`, "text");
      if (text === null || text === undefined ||
          sha256Hex(enc.encode(String(text))).slice(2) !== m[1])
        throw new Error("not found");
      return { raw: String(text), type: "text/plain; charset=utf-8",
        headers: { "X-Content-Type-Options": "nosniff",
          "Cache-Control": "public, max-age=31536000, immutable" } };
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
      let track;
      try { track = await bav.tracks(trackId); }
      catch { fail("the chain read failed or is still syncing — wait a minute and try again"); }
      if (!track.exists)
        fail("the track's registered media does not match the key server record");
      // Living work rulings 1-3: creator-order sequence; the requested
      // part is read fresh from chain, existing owners need no new
      // mint/fee/key line. Default part 0 keeps old clients working.
      const partIndex = b.partIndex === undefined ? 0 : Number(b.partIndex);
      const partCount = track.partCount ?? 1;
      if (!Number.isSafeInteger(partIndex) || partIndex < 0 || partIndex >= partCount)
        fail("that part is not in this work's sequence");
      let part = null;
      if (registryV2) {
        try { part = await bav.getPart(trackId, partIndex); }
        catch { fail("the chain read failed or is still syncing — wait a minute and try again"); }
      }
      const contentHash = String(part?.contentHash ?? data.contentHash).toLowerCase();
      const mediaURI = part?.mediaURI ?? data.mediaURI;
      const mediaType = part?.mediaType ?? Number(data.mediaType);
      const record = await readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash) ||
          !eq(track.artist, record.artist) ||
          !uriMatchesIssued(mediaURI, record.mediaURI))
        fail("the locked media is still syncing to the key server — wait a minute and try again");
      // Ruling 13: prove the stored key/manifest align now, then
      // issue ONLY a bound stream session — never the raw key.
      let prepared;
      try { prepared = await unwrapStoredKey(contentHash, record, false); }
      catch { fail("the locked media is still syncing to the key server — wait a minute and try again"); }
      prepared.key.fill(0);
      return { json: {
        stream: true, watermark: true,
        mediaURI,
        contentHash,
        trackId: Number(trackId),
        tokenId: Number(b.tokenId),
        mediaType,
        partIndex, partCount,
        totalMinutes: track.totalMinutes ?? null,
        workVersion: track.workVersion ?? 1,
        format: prepared.format,
        ...makeSession("play", b.wallet, b.tokenId, {
          stream: true, sample: false, contentHash,
          trackId: Number(trackId), mediaType })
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
      let locked = false, sampleFormat = "plain";
      if (/\.boltenc($|\?)/i.test(playback.sampleURI) && !record?.sampleURI)
        fail("the sample is still syncing to the key server — wait a minute and try again");
      if (record?.sampleURI && /\.boltenc($|\?)/i.test(playback.sampleURI)) {
        if (!eq(t.artist, record.artist) ||
            !uriMatchesIssued(playback.sampleURI, record.sampleURI))
          fail("the track's registered sample does not match the key server record");
        // Ruling 13: bound stream session only, never the sample key.
        try { const prep = await unwrapStoredKey(contentHash, record, true);
          prep.key.fill(0); locked = true; sampleFormat = prep.format; }
        catch { fail("the sample is still syncing to the key server — wait a minute and try again"); }
      }
      return { json: {
        stream: locked, watermark: locked,
        url: locked ? null : resolveUri(playback.sampleURI, pinataGateway),
        sampleURI: playback.sampleURI,
        trackId: Number(b.trackId),
        mediaType: Number(playback.mediaType),
        contentHash,
        sampleHash: record?.sampleHash ?? null,
        format: sampleFormat,
        ...makeSession("sample", b.wallet, b.trackId, locked ? {
          stream: true, sample: true, contentHash,
          trackId: Number(b.trackId),
          mediaType: Number(playback.mediaType) } : {})
      } };
    },


    // POST /stream { sessionToken } — ruling 13 D+watermark.
    // The session was issued by /play or /sample only after the full
    // alignment gate; it binds wallet/token-or-track/contentHash/
    // sample/mediaType + watermarkId, short-lived. Here the Worker
    // unwraps the track key internally, decrypts piece by piece,
    // verifies SHA-256(plaintext) against the bound hash BEFORE the
    // first byte is emitted (verify pass, then emit pass; skipped
    // only when the commit manifest already recorded that exact
    // verified hash), embeds the watermark, and streams plaintext
    // segments. The raw key never appears in any response.
    async stream(b) {
      const claims = verifySession(b.sessionToken);
      if (claims.stream !== true ||
          (claims.scope !== "play" && claims.scope !== "sample") ||
          !/^0x[0-9a-f]{64}$/.test(String(claims.contentHash ?? "")) ||
          !/^[0-9a-f]{32}$/.test(String(claims.watermarkId ?? "")))
        throw new Error("bad stream session");
      // 56: a stream session is single-use — its jti is consumed
      // before any plaintext is emitted, so a leaked token cannot be
      // replayed for repeat downloads inside its TTL. Pressing play
      // again re-runs the full alignment gate for a fresh session.
      await ensureSchema();
      try {
        await db.prepare("INSERT INTO nonces (nonce, expires_at) VALUES (?, ?)")
          .bind(`stream:${claims.jti}`, claims.exp * 1000).run();
      } catch { throw new Error("bad stream session"); }
      // 70: record the watermark trace (1-year retention, operator
      // query only, no listening-history endpoint) + prune expired.
      const wmNow = Date.now();
      await db.prepare(
        `INSERT OR IGNORE INTO bav_watermark_traces
         (watermark_id, wallet, content_hash, sample, created_at, expires_at)
         VALUES (?, ?, ?, ?, ?, ?)`)
        .bind(claims.watermarkId, claims.wallet, claims.contentHash,
          claims.sample ? 1 : 0, wmNow, wmNow + 365 * 24 * 3600_000).run();
      await db.prepare("DELETE FROM bav_watermark_traces WHERE expires_at <= ?")
        .bind(wmNow).run().catch(() => {});
      const sample = claims.sample === true;
      const contentHash = String(claims.contentHash).toLowerCase();
      const record = await readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash))
        throw new Error("locked media unavailable");
      const expectedHash = sample ? record.sampleHash : contentHash;
      if (!expectedHash) throw new Error("locked media unavailable");
      const { key, manifest } = await unwrapStoredKey(contentHash, record, sample);
      try {
        if (!eq(manifest.verifiedPlainHash ?? "", expectedHash)) {
          const got = await decryptContainer(contentHash, sample, key, null);
          if (!eq(got, expectedHash))
            throw new Error("decrypted media does not match its bound hash");
        }
      } catch (e) { key.fill(0); throw e; }
      const mediaType = Number(claims.mediaType ?? 0);
      const watermarkId = claims.watermarkId;
      let started = false;
      const body = new ReadableStream({
        async start(controller) {
          try {
            await decryptContainer(contentHash, sample, key,
              async (plain, i) => {
                started = true;
                const out = i === 0 && mediaType === 2
                  ? embedWavLsb(plain, watermarkId)
                  : new Uint8Array(plain);
                controller.enqueue(out);
              });
            controller.enqueue(watermarkTrailer(mediaType, watermarkId));
            controller.close();
          } catch (e) { controller.error(e); }
          finally { key.fill(0); }
        }
      });
      void started;
      return { stream: body,
        type: ["audio/mpeg", "video/mp4", "audio/wav"][mediaType] ??
          "application/octet-stream",
        headers: { "Cache-Control": "no-store",
          "X-Content-Type-Options": "nosniff",
          "X-BAV-Watermark": "session",
          "Content-Disposition": "inline" } };
    },

    // Issue a short-lived sponsor-gas authorization (ruling 11A).
    // If the exact calldata is known at issue time it is hash-bound
    // into the token; either way the check re-derives the binding
    // from the calldata presented at spend time.
    async sponsorGas(b) {
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      await verify(b, "sponsor-gas", contentHash);
      await requireEntry(b);
      await rateLimit(b.wallet, "sponsor", lim.sponsorPerHour);
      const binding = await sponsorBinding(b.wallet, contentHash, b.ciphertextHash);
      const claims = sponsorClaims(b.wallet, binding);
      if (b.calldata !== undefined)
        claims.calldataHash = checkSponsorCalldata(b, contentHash);
      claims.to = String(registry).toLowerCase();
      claims.valueWei = "0";
      claims.selector = CREATE_TRACK_SELECTOR;
      return { json: { ...claims,
        ...makeSession("sponsor-gas", b.wallet, contentHash, claims, 600) } };
    },

    // Paymaster-side check: token must be ours, unexpired, exact-bound
    // to the presented calldata, the manifest/record binding must
    // STILL hold at spend time, and the token's jti is consumed
    // atomically — one token sponsors one call, ever. Binding is
    // fully validated before consumption so a bad presentation
    // cannot burn someone else's token.
    async sponsorGasCheck(b) {
      const claims = verifySession(b.sessionToken);
      const want = sponsorClaims(b.wallet, {
        contentHash: String(b.contentHash ?? "").toLowerCase(),
        ciphertextHash: String(b.ciphertextHash ?? "").toLowerCase(),
        manifestHash: String(b.manifestHash ?? "").toLowerCase() });
      for (const k of ["scope", "action", "chainId", "registry", "wallet",
          "contentHash", "ciphertextHash", "manifestHash", "covers",
          "usdcCovered", "maxGasWei"])
        if (String(k === "scope" ? claims.scope : claims[k]) !==
            String(k === "scope" ? "sponsor-gas" : want[k]))
          throw new Error("gas sponsorship unavailable (binding mismatch)");
      if (!eq(claims.to ?? "", registry) || String(claims.valueWei) !== "0" ||
          !eq(claims.selector ?? "", CREATE_TRACK_SELECTOR))
        throw new Error("gas sponsorship unavailable (binding mismatch)");
      const calldataHash = checkSponsorCalldata(b, want.contentHash);
      if (claims.calldataHash && !eq(claims.calldataHash, calldataHash))
        throw new Error("gas sponsorship unavailable (calldata binding mismatch)");
      const binding = await sponsorBinding(b.wallet, b.contentHash, b.ciphertextHash);
      if (!eq(binding.manifestHash, b.manifestHash))
        throw new Error("gas sponsorship unavailable (binding mismatch)");
      await ensureSchema();
      try {
        await db.prepare("INSERT INTO nonces (nonce, expires_at) VALUES (?, ?)")
          .bind(`sponsor:${claims.jti}`, claims.exp * 1000).run();
      } catch {
        throw new Error("gas sponsorship unavailable (token already consumed)");
      }
      return { json: { valid: true, ...want, calldataHash,
        to: claims.to, valueWei: "0", selector: CREATE_TRACK_SELECTOR } };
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

    async media(name, ip = "unknown") {
      const m = String(name).match(/^(0x[0-9a-fA-F]{64})(\.sample)?\.boltenc$/);
      if (!m) throw new Error("not found");
      // 52: ciphertext stays public (content-addressed, useless
      // without the server-held key, URI permanence/export), but
      // egress is rate-capped per IP so one script cannot drain
      // bandwidth; immutable cache headers absorb repeat reads.
      await rateLimit(`ip:${String(ip).slice(0, 64)}`, "media", lim.mediaPerHour);
      const out = await streamCipher(media, legacyMedia, r2,
        mediaName(m[1].toLowerCase(), !!m[2]));
      if (!out) throw new Error("not found");
      return { stream: out.stream, bytes: out.bytes,
        type: "application/octet-stream",
        headers: { "Content-Length": String(out.bytes),
          // 52: ciphertext is content-addressed + immutable; let
          // caches absorb repeat egress instead of the origin.
          "Cache-Control": "public, max-age=31536000, immutable",
          "X-Content-Type-Options": "nosniff" } };
    }
  };
}

// ---- Worker entry ----
export default {
  async fetch(request, env) {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "Content-Type, X-BAV-Wallet, X-BAV-Track-Id, X-BAV-Content-Hash, X-BAV-Index, X-BAV-Total, X-BAV-Signature, X-BAV-Typed, X-BAV-Upload-Session, X-BAV-Session-Id, X-BAV-Part-Sha256, X-BAV-Role",
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS"
    };
    const end = (code, body, type = "text/plain", extraHeaders = {}) =>
      new Response(body, { status: code,
        headers: { ...cors, ...SECURITY_HEADERS,
          "Cache-Control": "no-store",
          "Content-Type": type, ...extraHeaders } });
    try {
      if (request.method === "OPTIONS")
        return new Response(null, { status: 204, headers: cors });
      const url = new URL(request.url);
      const routes = createRoutes({
        bav: createChain({ rpcUrl: env.RPC_URL,
          rpcUrls: String(env.RPC_URLS ?? "").split(",").map((u) => u.trim())
            .filter(Boolean),
          registry: env.BAV_ADDRESS,
          registryV2: String(env.REGISTRY_V2 || "") === "1",
          rpcQuorum: envInt(env.RPC_QUORUM, 2, 1, 5) }),
        registry: env.BAV_ADDRESS,
        db: env.DB,
        media: env.MEDIA_R2 ? r2AsKv(env.MEDIA_R2) : env.MEDIA,
        legacyMedia: env.MEDIA_R2 ? env.MEDIA : null,
        r2: env.MEDIA_R2 || null,
        publicBaseUrl: envHttpsUrl(env.PUBLIC_BASE_URL, url.origin),
        sessionSecret: env.SESSION_SECRET,
        sessionTtlSeconds: envInt(env.SESSION_TTL_SECONDS, 600, 30, 3600),
        maxUploadBytes: envInt(env.MAX_UPLOAD_BYTES, 2e9, 1, 2e9),
        serverKeyJson: env.SERVER_KEY_JSON,
        pinataGateway: envHttpsUrl(env.PINATA_GATEWAY, "https://gateway.pinata.cloud"),
        entryTrackId: envInt(env.ENTRY_TRACK_ID, 0, 0, Number.MAX_SAFE_INTEGER),
        entryCreatorWallet: env.ENTRY_CREATOR_WALLET || "",
        entryRequired: String(env.ENTRY_REQUIRED || "") === "1",
        registryV2: String(env.REGISTRY_V2 || "") === "1",
        sponsorGasEnabled: String(env.SPONSOR_GAS_ENABLED || "") === "1",
        sponsorMaxGasWei: env.SPONSOR_MAX_GAS_WEI || "0",
        attestorPrivateKey: env.ATTESTOR_PRIVATE_KEY || "",
        attestorAllowUnprobed:
          String(env.ATTESTOR_ALLOW_UNPROBED || "") === "1",
        limits: {
          ...(env.RATE_SIGNED_PER_HOUR ? { signedPerHour: envInt(env.RATE_SIGNED_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_UPLOAD_SESSION_PER_HOUR ? { uploadSessionPerHour: envInt(env.RATE_UPLOAD_SESSION_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_UPLOAD_COMMIT_PER_HOUR ? { uploadCommitPerHour: envInt(env.RATE_UPLOAD_COMMIT_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_COVER_PER_HOUR ? { coverPerHour: envInt(env.RATE_COVER_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_CHUNK_PER_HOUR ? { chunkPerHour: envInt(env.RATE_CHUNK_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_SPONSOR_PER_HOUR ? { sponsorPerHour: envInt(env.RATE_SPONSOR_PER_HOUR, 1, 1, 100000) } : {}),
          ...(env.RATE_MEDIA_PER_HOUR ? { mediaPerHour: envInt(env.RATE_MEDIA_PER_HOUR, 1, 1, 100000) } : {})
        }
      });
      if (request.method === "GET" && url.pathname === "/entry")
        return end(200, JSON.stringify(routes.entryConfig().json), "application/json");
      if (request.method === "GET" && url.pathname === "/server-key") {
        const artist = url.searchParams.get("artist");
        return end(200, JSON.stringify(
          routes.serverKey(artist === null ? undefined : artist).json),
          "application/json");
      }
      if (request.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = await routes.media(decodeURIComponent(url.pathname.slice("/media/".length)),
          request.headers.get("cf-connecting-ip") ||
          (request.headers.get("x-forwarded-for") || "").split(",")[0].trim() ||
          "unknown");
        return end(200, out.stream, out.type, out.headers);
      }
      if (request.method === "GET" && url.pathname.startsWith("/tracklist/")) {
        const out = await routes.tracklistGet(
          decodeURIComponent(url.pathname.slice("/tracklist/".length)));
        return end(200, out.raw, out.type, out.headers);
      }
      if (request.method === "GET" && url.pathname.startsWith("/cover/")) {
        const out = await routes.cover(decodeURIComponent(url.pathname.slice("/cover/".length)));
        return end(200, out.raw, out.type, out.headers);
      }
      const name = url.pathname.slice(1);
      // 57: allowlist only — routes["toString"] / ["constructor"] are
      // inherited Object properties, never dispatchable endpoints.
      if (request.method !== "POST" || !POST_ROUTES.has(name))
        return end(404, "not found");
      const isRawChunk = name === "uploadChunk" && (request.headers.get("content-type") || "").includes("application/octet-stream");
      // Body-size guards before buffering: one raw piece, or a JSON
      // body (cover base64 + legacy direct ciphertext) — never an
      // unbounded request.json()/arrayBuffer() in the isolate.
      // 51: cap enforced while streaming the body in, so a missing
      // or lying Content-Length (chunked encoding) cannot buffer an
      // unbounded body in the isolate. JSON routes get a small cap;
      // only upload commit (cover base64) gets the larger one.
      const bodyCap = isRawChunk
        ? STREAM_PIECE_PLAIN_BYTES + 16 + BOLTENC_V2_HEADER_LEN
        : (JSON_BODY_CAPS[name] ?? DEFAULT_JSON_BODY_CAP);
      const hdr = (n) => request.headers.get(n) || "";
      // Raw chunk (ruling 28A): the signed descriptor is rebuilt
      // exactly as the app signed it: { wallet, trackId, contentHash,
      // role, index, total, sessionId, uploadSession, partSha256 }
      // (trackId/index/total numbers — trackId from X-BAV-Track-Id,
      // default 0; hashes as sent) — payloadHash is over that object
      // minus signature/typed, typed.action="uploadChunk",
      // typed.id=String(index). X-BAV-Typed carries the URI-encoded
      // JSON typed object; X-BAV-Signature the EIP-712 signature.
      let rawTyped = null;
      try { rawTyped = JSON.parse(decodeURIComponent(hdr("x-bav-typed"))); }
      catch { rawTyped = null; }
      const rawBytes = await readCappedBody(request, bodyCap);
      const body = isRawChunk
        ? { wallet: hdr("x-bav-wallet"),
            trackId: Number(hdr("x-bav-track-id") || 0),
            contentHash: hdr("x-bav-content-hash"),
            role: hdr("x-bav-role") || "master",
            index: Number(hdr("x-bav-index")),
            total: Number(hdr("x-bav-total")),
            sessionId: hdr("x-bav-session-id"),
            uploadSession: hdr("x-bav-upload-session"),
            partSha256: hdr("x-bav-part-sha256"),
            signature: hdr("x-bav-signature"), typed: rawTyped }
        : JSON.parse(dec.decode(rawBytes));
      const raw = isRawChunk ? rawBytes.buffer : undefined;
      const out = await routes[name](body, raw);
      // raw octet-stream chunk dispatched above; JSON routes unchanged
      return out.json
        ? end(200, JSON.stringify(out.json), "application/json")
        : end(200, out.stream ?? out.raw, out.type, out.headers);
    } catch (e) {
      const msg = publicError(e); // 61: no internal error oracle
      const code = e?.status === 413 ? 413
        : msg === "not found" ? 404
        : msg.startsWith("rate limit:") ? 429 : 400;
      return end(code, msg);
    }
  }
};
