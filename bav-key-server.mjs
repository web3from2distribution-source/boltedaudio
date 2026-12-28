// BAV key server. Node 18+.  npm install  (ethers + pinned noble libs)
//
//   RPC_URL=... BAV_ADDRESS=0x... [PINATA_JWT=...] [PINATA_GATEWAY=...]
//   [PUBLIC_BASE_URL=https://keys.example] [SESSION_SECRET=...]
//   [SESSION_TTL_SECONDS=600] [MAX_UPLOAD_BYTES=100000000]
//   [SERVER_KEY_JSON=... | SERVER_KEY_PATH=...]
//   [DATA=./bav-data] [PORT=8787] node bav-key-server.mjs
//
// Encryption format: docs/encryption-format.md (.boltenc v1, AES-256-GCM,
// per-track key, contentHash = SHA-256 of the PLAINTEXT master).
//
// ARTIST-SIDE ENCRYPTION: the artist encrypts the master in the app before
// upload. This server NEVER receives plaintext — POST /upload accepts only
// .boltenc ciphertext plus the per-track key wrapped to this server's
// post-quantum hybrid public key (ML-KEM-768 + X25519, HKDF-SHA256,
// AES-256-GCM; GET /server-key; docs/encryption-format.md v2). The wrap is
// automatic in the app — no extra artist or fan step. Plaintext uploads
// are rejected, and legacy RSA wraps are rejected (pre-deploy: no compat).
// The chain decides everything else: trackId, contentHash, mediaURI/
// sampleURI and entitlement are read from BoltedAudioValueRegistry using
// its real ABI — there is no `cid` field and no setContentCid; the artist
// registers the URIs this server returns via createTrack / updateTrackURIs.
// This server never sends a chain transaction.
//
// KEY CUSTODY, stated honestly (ruling 13 D+watermark): the wrapped key
// can be unwrapped only with this server's private key, and the server
// unwraps it only internally, after the full alignment gate, to decrypt
// and watermark a per-session stream (POST /stream). The raw track key
// NEVER leaves this server — /play and /sample issue bound stream
// sessions only. Whoever holds the server private key
// (operator, or an attacker who steals it) plus the public ciphertext
// could unwrap a track key and decrypt that master. That is the remaining
// trust: protect SERVER_KEY_JSON / DATA like money, back them up (losing
// them loses every key), run behind HTTPS. Threshold/HSM custody is the
// later hardening; see docs/encryption-format.md.
//
// UPLOAD FLOW (artist, authenticated by fresh wallet signature):
//   0. GET /server-key?artist=0x.. -> { algorithm, publicKey (base64:
//      ML-KEM-768 pk || X25519 pk), fingerprint, keyId, artist,
//      wrapLabelVersion:3 } — ruling 18A per-artist envelope key. The
//      app encrypts locally, self-tests the container, and hybrid-wraps
//      the track key automatically, bound to label
//      "BAV-KEY-WRAP-v3|<keyId>|<artist>|<contentHash>|master"
//      (sample: "|sample"). Without ?artist= the active master key is
//      returned, labelled wrapLabelVersion:2 (legacy back-compat).
//   A. Preferred, before registration: create a free on-chain profile, then
//      POST /upload {trackId: 0, contentHash, ciphertext, wrappedKey,
//      keyHash, ciphertextHash, sample?: {...same shape, sampleHash}}.
//      The server validates the container + hashes, stores/pins the
//      ciphertext and returns {contentHash, mediaURI, sampleURI}. The
//      artist then calls createTrack(mediaType, contentHash, description,
//      imageURI, sampleURI, mediaURI, price) themselves.
//   B. Existing track: POST /upload {trackId: N, ...}. The server checks
//      tracks(N).artist == wallet and the claimed contentHash equals the
//      on-chain contentHash, then returns URIs for updateTrackURIs.
//   The server cannot verify contentHash == SHA-256(plaintext) without the
//   plaintext — by design. The artist attests it by signed upload; the
//   player verifies SHA-256(decrypted) == on-chain contentHash before
//   playing, so a wrong claim only breaks the artist's own track.
//   Re-upload of the same master by the same artist returns the existing
//   record and does NOT rotate the key (copies already sold must stay
//   decryptable); a different artist claiming the same contentHash is
//   rejected.
//
// TWO-KEY ALIGNMENT (Mr. Redd's rule): the .bolt WOTS key file and the owned
// NFT must both align or the player does not start — enforced HERE, at
// stream issue, not only in the app. POST /play requires ALL of:
//   1. a fresh, single-use wallet (ECDSA) signature;
//   2. the token's WOTS signature line from the owner's .bolt key file,
//      verifying against that NFT's own pattern anchored on-chain
//      (tokenWotsPkHash[tokenId]; bytes32(0) hard-fails) —
//      see docs/wots-content-unlock.md;
//   3. current on-chain ownership: ownerOf(tokenId) == requesting wallet;
//   4. canPlay(tokenId, wallet) true (covers profile, frozen file/track,
//      pause) and getPlaybackData().allowed true;
//   5. binding: the on-chain mediaURI is the ciphertext URI this server
//      issued for that contentHash, the stored ciphertext still hashes to
//      the recorded ciphertextHash, and the wrapped key unwraps to a key
//      whose SHA-256 is the recorded keyHash. The player then verifies
//      SHA-256(decrypted plaintext) == on-chain contentHash before play.
// Any failure = no key, no URL, one generic "unlock alignment failed".
// trackId always comes from the chain (fileTrack / getPlaybackData), never
// from the caller. The seed NEVER leaves the owner's device.
//
// POST /sample requires a fresh wallet signature, an on-chain profile, and
// sample entitlement: hasHeardSample(trackId, wallet) (or the track's
// artist), cross-checked with getSamplePlayback().unlocked. No event
// scanning. Samples are client-encrypted exactly like masters, with their
// own key; a sampleURI the artist registered elsewhere is returned as-is
// (public preview, artist's choice).
//
// Wallet auth (ruling 26A, parity with the Worker): EIP-712 typed
// signatures ONLY — domain {name:"BoltedAudio",version:"2",
// chainId:137,verifyingContract:registry}, primaryType BAVAction
// {wallet,action,id,payloadHash,timestamp,nonce}. Body carries
// signature + typed {action,id,payloadHash,timestamp,nonce} where
// payloadHash = canonicalPayloadHash(body minus signature/typed)
// and timestamp is milliseconds since epoch. Upload actions/ids
// exactly as the app signs them: cover-only upload =
// upload/<trackId>, every other /upload commit = uploadCommit/0
// (play/<tokenId>, sample/<trackId> unchanged). Legacy plain
// "BAV|..."/"BAV2|..." messages are rejected, no fallback.
//
// Playback is session-bound: /play and /sample return a short-lived
// HMAC stream-session token (default 10 min) bound to wallet, token/
// track, contentHash and a per-session watermark id; POST /stream
// decrypts + watermarks server-side. Re-play after expiry re-runs the
// full alignment gate.

import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { pathToFileURL } from "node:url";
import { ethers } from "ethers";
import { ml_kem768 } from "@noble/post-quantum/ml-kem.js";
import { x25519 } from "@noble/curves/ed25519.js";

const CHAIN_ID = 137; // Polygon
const NUM_CHAINS = 67; // WOTS w=16: 64 message nibbles + 3 checksum nibbles
const GENERIC_PLAY = "unlock alignment failed";
const GENERIC_SAMPLE = "sample alignment failed";

// ---- .boltenc v1 container (docs/encryption-format.md) ----
// [0..3] "BOLT"  [4] version=1  [5] reserved=0  [6..7] headerLen=20 (BE)
// [8..19] 12-byte random IV  [20..] ciphertext  [last 16] GCM tag
// AAD = the 20 header bytes. Key = 32 random bytes, base64 on the wire.
export const BOLTENC_HEADER_LEN = 20;

export function encryptBoltenc(plaintext, key) {
  const iv = crypto.randomBytes(12);
  const header = Buffer.alloc(BOLTENC_HEADER_LEN);
  header.write("BOLT", 0, "ascii");
  header[4] = 1;
  header.writeUInt16BE(BOLTENC_HEADER_LEN, 6);
  iv.copy(header, 8);
  const cipher = crypto.createCipheriv("aes-256-gcm", key, iv);
  cipher.setAAD(header);
  const body = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  return Buffer.concat([header, body, cipher.getAuthTag()]);
}

export function decryptBoltenc(container, key) {
  if (!Buffer.isBuffer(container) || container.length < BOLTENC_HEADER_LEN + 16)
    throw new Error("bad container");
  const header = container.subarray(0, BOLTENC_HEADER_LEN);
  if (header.toString("ascii", 0, 4) !== "BOLT" || header[4] !== 1 ||
      header[5] !== 0 || header.readUInt16BE(6) !== BOLTENC_HEADER_LEN)
    throw new Error("bad container");
  const decipher = crypto.createDecipheriv("aes-256-gcm", key, header.subarray(8, 20));
  decipher.setAAD(header);
  decipher.setAuthTag(container.subarray(container.length - 16));
  return Buffer.concat([
    decipher.update(container.subarray(BOLTENC_HEADER_LEN, container.length - 16)),
    decipher.final() // throws on tag mismatch
  ]);
}

export const sha256Hex = (buf) => "0x" + crypto.createHash("sha256").update(buf).digest("hex");

// Structural validation of a client-encrypted .boltenc v1 container. The
// server checks shape only — it has no key and no plaintext to check more.
export function isBoltencContainer(buf) {
  return Buffer.isBuffer(buf) && buf.length >= BOLTENC_HEADER_LEN + 16 &&
    buf.toString("ascii", 0, 4) === "BOLT" && buf[4] === 1 && buf[5] === 0 &&
    buf.readUInt16BE(6) === BOLTENC_HEADER_LEN;
}

// ---- Post-quantum hybrid track-key wrapping (v2) ----
// ML-KEM-768 (FIPS 203) + X25519 -> HKDF-SHA256 -> AES-256-GCM wrap.
// Neither component alone is trusted: the KEK derives from BOTH shared
// secrets, so breaking X25519 (quantum) or ML-KEM (classical flaw) alone
// does not expose track keys. This replaces RSA-OAEP, which a quantum
// adversary could break later on recorded wraps (harvest-now-decrypt-
// later) — unacceptable for music IP locked for decades. The combiner is
// implemented here explicitly (not noble's hybrid helper, whose own docs
// flag it as flawed/redundant).
//
// Server public key  = mlkemPk(1184) || x25519Pk(32)            = 1216 B
// Wrapped track key  = 0x02 || mlkemCt(1088) || ephX25519Pk(32)
//                      || iv(12) || AES-256-GCM(trackKey)(32+16) = 1181 B
// KEK = HKDF-SHA256(ikm = mlkemSS || x25519SS,
//                   salt = SHA-256(server public key),
//                   info = label, 32 bytes)
// AAD = label || mlkemCt || ephX25519Pk  (transcript binding)
// label = "BAV-KEY-WRAP-v2|<contentHash>|master" (or "|sample"), binding
// the wrapped key to one contentHash and role: no replay across tracks
// or master/sample. Wrapping is automatic in the app at upload — the
// artist takes no extra step, and fans never see it at all.
//
// Ruling 18A per-artist envelope rotation (identical bytes to the
// Worker): SERVER_KEY_JSON is either a legacy v2 single master key or
// a v3 keyring { version:3, algorithm, activeKeyId,
// keys:{ <keyId>: <v2 key object> } }. Each artist gets a
// deterministic envelope keypair derived from one master secret +
// keyId + artist (HKDF-SHA256, deriveArtistKeypair); v3 wraps use
// byte 0x03 and label
// "BAV-KEY-WRAP-v3|<keyId>|<artist>|<contentHash>|master|sample".
// Rotation = add a master, move activeKeyId, keep the old master in
// the ring: unwrapTrackKeyAny tries v3 for the record artist across
// every keyId, then the legacy v2 master label, so old wraps still
// open; rewrapTrackKey migrates a stored wrap to the active keyId.
// Honestly: a master holder can re-derive that generation's artist
// keys — per-artist derivation bounds a leaked derived key to one
// artist. A legacy secret migrated into a ring must keep keyId
// "legacy-v2" to preserve artist keys derived before migration.
export const WRAP_ALGORITHM = "ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM";
export const SERVER_PUBLIC_KEY_BYTES = 1184 + 32;
export const WRAPPED_KEY_BYTES = 1 + 1088 + 32 + 12 + 32 + 16;

export const LEGACY_KEY_ID = "legacy-v2";
export const MAX_KEYRING_KEYS = 32;
export const keyWrapLabel = (contentHash, sample) =>
  Buffer.from(`BAV-KEY-WRAP-v2|${String(contentHash).toLowerCase()}|${sample ? "sample" : "master"}`, "utf8");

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
  Buffer.from(`BAV-KEY-WRAP-v3|${validateKeyId(keyId)}|${normalizeArtist(artist)}|` +
    `${normalizeContentHash(contentHash)}|${sample ? "sample" : "master"}`, "utf8");

const isAllZero = (b) => b.every((x) => x === 0);

function deriveKek(mlkemSS, x25519SS, serverPublicKey, label) {
  if (isAllZero(x25519SS)) throw new Error("bad wrap"); // RFC 7748 contributory check
  const kek = Buffer.from(crypto.hkdfSync(
    "sha256",
    Buffer.concat([Buffer.from(mlkemSS), Buffer.from(x25519SS)]),
    crypto.createHash("sha256").update(serverPublicKey).digest(),
    label, 32));
  mlkemSS.fill(0); x25519SS.fill(0);
  return kek;
}

// Server keypair: { mlkemSecretKey, x25519SecretKey, publicKey } (Buffers).
// Serialized for env/DATA as JSON with base64 fields; see createRoutes.
export function generateServerKeypair() {
  const mlkem = ml_kem768.keygen();
  const xSecret = x25519.utils.randomSecretKey();
  const xPublic = x25519.getPublicKey(xSecret);
  return {
    mlkemSecretKey: Buffer.from(mlkem.secretKey),
    x25519SecretKey: Buffer.from(xSecret),
    publicKey: Buffer.concat([Buffer.from(mlkem.publicKey), Buffer.from(xPublic)])
  };
}

export function serializeServerKeypair(kp) {
  return JSON.stringify({
    version: 2, algorithm: WRAP_ALGORITHM,
    mlkemSecretKey: kp.mlkemSecretKey.toString("base64"),
    x25519SecretKey: kp.x25519SecretKey.toString("base64")
  });
}

export function parseServerKeypair(json) {
  let o;
  try { o = typeof json === "string" ? JSON.parse(json) : json; }
  catch { throw new Error("server key is not valid JSON (fail-closed)"); }
  if (!o || o.version !== 2 || o.algorithm !== WRAP_ALGORITHM)
    throw new Error("server key is not a v2 ML-KEM-768+X25519 key (pre-deploy: delete the old RSA key and restart to generate one)");
  const mlkemSecretKey = Buffer.from(String(o.mlkemSecretKey ?? ""), "base64");
  const x25519SecretKey = Buffer.from(String(o.x25519SecretKey ?? ""), "base64");
  if (mlkemSecretKey.length !== 2400 || x25519SecretKey.length !== 32)
    throw new Error("server key material has wrong length");
  const publicKey = Buffer.concat([
    Buffer.from(ml_kem768.getPublicKey(mlkemSecretKey)),
    Buffer.from(x25519.getPublicKey(x25519SecretKey))]);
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

function checkKeypair(kp) {
  if (!kp || kp.mlkemSecretKey?.length !== 2400 || kp.x25519SecretKey?.length !== 32)
    throw new Error("server key material has wrong length (fail-closed)");
  const mlkemSecretKey = Buffer.from(kp.mlkemSecretKey);
  const x25519SecretKey = Buffer.from(kp.x25519SecretKey);
  const publicKey = kp.publicKey?.length === SERVER_PUBLIC_KEY_BYTES
    ? Buffer.from(kp.publicKey)
    : Buffer.concat([Buffer.from(ml_kem768.getPublicKey(mlkemSecretKey)),
        Buffer.from(x25519.getPublicKey(x25519SecretKey))]);
  return { mlkemSecretKey, x25519SecretKey, publicKey };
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

// Deterministic per-artist envelope keypair for one key generation:
// HKDF-SHA256(ikm = master mlkemSecret||x25519Secret,
//   salt = SHA-256("BAV-ARTIST-ENVELOPE-v3|<keyId>|<artist>"),
//   info = domain string) -> 64B ML-KEM seed / 32B X25519 secret.
// Distinct per artist and per keyId; identical in the Worker.
export function deriveArtistKeypair(keyring, artist, keyId) {
  const ring = normalizeKeyring(keyring);
  const id = validateKeyId(keyId ?? ring.activeKeyId);
  const master = ring.keys[id];
  if (!master) throw new Error(`unknown server keyId "${id}" (fail-closed)`);
  const a = normalizeArtist(artist);
  const ikm = Buffer.concat([master.mlkemSecretKey, master.x25519SecretKey]);
  const salt = crypto.createHash("sha256")
    .update(`BAV-ARTIST-ENVELOPE-v3|${id}|${a}`, "utf8").digest();
  const seed = Buffer.from(crypto.hkdfSync("sha256", ikm, salt,
    "BAV-ARTIST-ENVELOPE-v3|ml-kem-768-seed", 64));
  const x25519SecretKey = Buffer.from(crypto.hkdfSync("sha256", ikm, salt,
    "BAV-ARTIST-ENVELOPE-v3|x25519-secret", 32));
  let mlkem;
  try { mlkem = ml_kem768.keygen(seed); }
  finally { seed.fill(0); ikm.fill(0); }
  const publicKey = Buffer.concat([Buffer.from(mlkem.publicKey),
    Buffer.from(x25519.getPublicKey(x25519SecretKey))]);
  return { keyId: id, artist: a,
    mlkemSecretKey: Buffer.from(mlkem.secretKey), x25519SecretKey,
    publicKey, fingerprint: sha256Hex(publicKey) };
}

// Wrap a 32-byte track key to the server hybrid public key. This is the
// reference implementation the app mirrors in-browser (same bytes out).
function wrapWithLabel(serverPublicKey, trackKey, label, versionByte) {
  const pub = Buffer.from(serverPublicKey);
  if (pub.length !== SERVER_PUBLIC_KEY_BYTES) throw new Error("bad server public key");
  if (trackKey.length !== 32) throw new Error("bad track key");
  const { cipherText, sharedSecret } = ml_kem768.encapsulate(pub.subarray(0, 1184));
  const ephSecret = x25519.utils.randomSecretKey();
  const ephPublic = x25519.getPublicKey(ephSecret);
  const xSS = x25519.getSharedSecret(ephSecret, pub.subarray(1184));
  ephSecret.fill(0);
  const kek = deriveKek(sharedSecret, xSS, pub, label);
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", kek, iv);
  cipher.setAAD(Buffer.concat([label, Buffer.from(cipherText), Buffer.from(ephPublic)]));
  const body = Buffer.concat([cipher.update(trackKey), cipher.final()]);
  kek.fill(0);
  return Buffer.concat([Buffer.from([versionByte]), Buffer.from(cipherText),
    Buffer.from(ephPublic), iv, body, cipher.getAuthTag()]);
}

function unwrapWithLabel(serverKeypair, wrapped, label) {
  const w = Buffer.from(wrapped);
  const mlkemCt = w.subarray(1, 1 + 1088);
  const ephPublic = w.subarray(1 + 1088, 1 + 1088 + 32);
  const iv = w.subarray(1 + 1088 + 32, 1 + 1088 + 32 + 12);
  const body = w.subarray(1 + 1088 + 32 + 12, w.length - 16);
  const tag = w.subarray(w.length - 16);
  const mlkemSS = ml_kem768.decapsulate(mlkemCt, serverKeypair.mlkemSecretKey);
  const xSS = x25519.getSharedSecret(serverKeypair.x25519SecretKey, ephPublic);
  const kek = deriveKek(mlkemSS, xSS, serverKeypair.publicKey, label);
  const decipher = crypto.createDecipheriv("aes-256-gcm", kek, iv);
  decipher.setAAD(Buffer.concat([label, mlkemCt, ephPublic]));
  decipher.setAuthTag(tag);
  try {
    return Buffer.concat([decipher.update(body), decipher.final()]);
  } finally { kek.fill(0); }
}

export function wrapTrackKey(serverPublicKey, trackKey, contentHash, sample) {
  return wrapWithLabel(serverPublicKey, trackKey,
    keyWrapLabel(contentHash, sample), 2);
}

// V3 wrap: to the per-artist public key from GET /server-key?artist=,
// label BAV-KEY-WRAP-v3|<keyId>|<artist>|<contentHash>|<role>, byte 3.
export function wrapTrackKeyV3(serverPublicKey, trackKey, keyId, artist, contentHash, sample) {
  return wrapWithLabel(serverPublicKey, trackKey,
    keyWrapLabelV3(keyId, artist, contentHash, sample), 3);
}

export function unwrapTrackKey(serverKeypair, wrapped, contentHash, sample) {
  const w = Buffer.from(wrapped);
  if (w.length !== WRAPPED_KEY_BYTES || w[0] !== 2) throw new Error("bad wrap");
  return unwrapWithLabel(serverKeypair, w, keyWrapLabel(contentHash, sample));
}

// Rotation-aware unwrap: v3 for this artist across every keyId in the
// ring (active first), then legacy v2 master label across every
// master. One generic refusal — no oracle for which generation failed.
export function unwrapTrackKeyAny(keyring, wrapped, artist, contentHash, sample) {
  const ring = normalizeKeyring(keyring);
  const a = normalizeArtist(artist);
  const h = normalizeContentHash(contentHash);
  const w = Buffer.from(wrapped ?? []);
  if (w.length !== WRAPPED_KEY_BYTES || (w[0] !== 2 && w[0] !== 3))
    throw new Error("bad wrap");
  const ids = [ring.activeKeyId,
    ...Object.keys(ring.keys).filter((id) => id !== ring.activeKeyId)];
  for (const id of ids) {
    const kp = deriveArtistKeypair(ring, a, id);
    try {
      return unwrapWithLabel(kp, w, keyWrapLabelV3(id, a, h, sample));
    } catch { /* try next generation */ }
    finally { kp.mlkemSecretKey.fill(0); kp.x25519SecretKey.fill(0); }
  }
  for (const id of ids) {
    try {
      return unwrapWithLabel(ring.keys[id], w, keyWrapLabel(h, sample));
    } catch { /* try next master */ }
  }
  throw new Error("bad wrap");
}

// Rotation migration: unwrap under whatever generation/label holds
// the wrap today, re-wrap v3 under the active keyId for this artist.
// Operator-side helper only — never an unauthenticated route.
export function rewrapTrackKey(keyring, wrapped, artist, contentHash, sample) {
  const ring = normalizeKeyring(keyring);
  const a = normalizeArtist(artist);
  const key = unwrapTrackKeyAny(ring, wrapped, a, contentHash, sample);
  const kp = deriveArtistKeypair(ring, a, ring.activeKeyId);
  try {
    return wrapTrackKeyV3(kp.publicKey, key, ring.activeKeyId, a,
      contentHash, sample);
  } finally {
    key.fill(0); kp.mlkemSecretKey.fill(0); kp.x25519SecretKey.fill(0);
  }
}

// ---- WOTS verification (w=16, Keccak-256; mirrors test/wots.test.js) ----

function chainStep(x, steps) {
  let v = x;
  for (let i = 0; i < steps; i++) v = ethers.keccak256(v);
  return v;
}

function nibbles(digestHex) {
  const b = ethers.getBytes(digestHex);
  const d = [];
  for (const byte of b) { d.push(byte >> 4, byte & 0x0f); }
  let checksum = 0;
  for (const n of d) checksum += 15 - n;
  d.push((checksum >> 8) & 0x0f, (checksum >> 4) & 0x0f, checksum & 0x0f);
  return d; // 67 nibbles
}

// challenge = keccak256(abi.encodePacked(
//   "BAV-UNLOCK-v1", registry, wallet, tokenId, trackId, 137))
export function unlockChallenge(registry, wallet, tokenId, trackId) {
  return ethers.keccak256(
    ethers.solidityPacked(
      ["string", "address", "address", "uint256", "uint256", "uint256"],
      ["BAV-UNLOCK-v1", registry, wallet, tokenId, trackId, CHAIN_ID]));
}

// Recover the pkHash a WOTS signature verifies to, or null if malformed.
export function wotsVerifyPkHash(signatureHex, challengeHex) {
  let sig;
  try { sig = ethers.getBytes(signatureHex); } catch { return null; }
  if (sig.length !== NUM_CHAINS * 32) return null;
  const d = nibbles(challengeHex);
  const pk = [];
  for (let j = 0; j < NUM_CHAINS; j++)
    pk.push(chainStep(ethers.hexlify(sig.slice(j * 32, j * 32 + 32)), 15 - d[j]));
  return ethers.keccak256(ethers.concat(pk));
}

const eq = (a, b) => String(a).toLowerCase() === String(b).toLowerCase();

// Verify the presented WOTS line against the NFT's anchored pattern.
// Throws one generic error on any mismatch — no partial information.
export function verifyWotsLine({ registry, wallet, tokenId, trackId, anchoredPkHash, line }) {
  const fail = () => { throw new Error(GENERIC_PLAY); };
  if (!line || typeof line !== "object") fail();
  if (String(line.tokenId) !== String(tokenId)) fail();
  if (String(line.trackId) !== String(trackId)) fail();
  if (!anchoredPkHash || eq(anchoredPkHash, ethers.ZeroHash)) fail(); // unanchored / cleared on transfer
  if (line.pkHash && !eq(line.pkHash, anchoredPkHash)) fail();
  const challenge = unlockChallenge(registry, wallet, tokenId, trackId);
  if (line.challenge && !eq(line.challenge, challenge)) fail();
  const recovered = wotsVerifyPkHash(line.signature, challenge);
  if (!recovered || !eq(recovered, anchoredPkHash)) fail();
}

// ---- EIP-712 wallet auth (ruling 26A; identical to Worker) ----
// Canonical payload: JSON, object keys sorted recursively, arrays
// in order, top-level signature/typed/message removed (nested keys
// preserved and bound, e.g. wots.signature).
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
  sha256Hex(Buffer.from(canonicalPayload(body), "utf8"));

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
export function bavActionMessage({ wallet, action, id, payloadHash,
    timestamp, nonce } = {}) {
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(wallet ?? "")) ||
      typeof action !== "string" || !action ||
      !/^0x[0-9a-fA-F]{64}$/.test(String(payloadHash ?? "")) ||
      !Number.isSafeInteger(timestamp) || timestamp < 0 ||
      typeof nonce !== "string" || !nonce)
    throw new Error("bad message");
  return { wallet: String(wallet), action, id: String(id),
    payloadHash: String(payloadHash).toLowerCase(), timestamp, nonce };
}
export function bavActionTypedData({ registry, ...fields }) {
  return { domain: eip712Domain(registry), types: BAV_ACTION_TYPES,
    primaryType: "BAVAction", message: bavActionMessage(fields) };
}
export function eip712DomainSeparator(registry) {
  return ethers.TypedDataEncoder.hashDomain(eip712Domain(registry));
}
export function eip712StructHash(fields) {
  return ethers.TypedDataEncoder.hashStruct(
    "BAVAction", BAV_ACTION_TYPES, bavActionMessage(fields));
}
export function eip712Digest({ registry, ...fields }) {
  return ethers.TypedDataEncoder.hash(
    eip712Domain(registry), BAV_ACTION_TYPES, bavActionMessage(fields));
}
export function recoverEip712Signer({ registry, ...fields }, signature) {
  return ethers.recoverAddress(
    eip712Digest({ registry, ...fields }), signature);
}

// ---- Real registry ABI (contracts/BoltedAudioValueRegistry.sol) ----

export const ABI = [
  "function tracks(uint256) view returns (address artist,uint8 mediaType,bytes32 contentHash,string description,string imageURI,string sampleURI,string mediaURI,uint256 price,bool exists)",
  "function profiles(address) view returns (string name,string metadataURI,uint256 createdAt,bool exists)",
  "function fileTrack(uint256) view returns (uint256)",
  "function ownerOf(uint256) view returns (address)",
  "function canPlay(uint256,address) view returns (bool)",
  "function tokenWotsPkHash(uint256) view returns (bytes32)",
  "function hasHeardSample(uint256,address) view returns (bool)",
  "function getPlaybackData(uint256,address) view returns (bool allowed,uint256 trackId,uint8 mediaType,bytes32 contentHash,string imageURI,string mediaURI,string description)",
  "function getSamplePlayback(uint256,address) view returns (bool unlocked,uint8 mediaType,bytes32 contentHash,string imageURI,string sampleURI)"
];

// Ruling 50A: V2 shapes, selected only with BAV_REGISTRY_V2=1 together
// with the V2 BAV_ADDRESS (same flip as app/worker). normalizeBav
// presents the V1-shaped interface createRoutes already consumes;
// mediaType normalized 0/1/2, description/profile name "" on V2.
export const ABI_V2 = [
  "function getTrack(uint256) view returns (address artist,uint256 price,bytes32 contentHash,uint8 mediaType,string mediaURI,string sampleURI,string coverURI,bytes32 bindingHash,bool attested,bool frozen,bool delisted,bool exists)",
  "function profiles(address) view returns (bool)",
  "function tokenTrack(uint256) view returns (uint256)",
  "function ownerOf(uint256) view returns (address)",
  "function canPlay(uint256,address) view returns (bool)",
  "function tokenWotsPkHash(uint256) view returns (bytes32)",
  "function hasHeardSample(address,uint256) view returns (bool)",
  "function sampleStatus(address,uint256) view returns (uint8)",
  "function partCount(uint256) view returns (uint256)",
  "function getPart(uint256,uint256) view returns (bytes32 contentHash,uint8 mediaType,string mediaURI,uint256 durationMinutes,uint256 version)",
  "function workMinutes(uint256) view returns (uint256)",
  "function workVersion(uint256) view returns (uint256)"
];
export function normalizeBav(contract, registryV2 = false) {
  if (!registryV2) return contract;
  const tracks = async (id) => {
    const t = await contract.getTrack(id);
    return { artist: t.artist, price: t.price, contentHash: t.contentHash,
      mediaType: Math.max(0, Number(t.mediaType) - 1), description: "",
      mediaURI: t.mediaURI, sampleURI: t.sampleURI, imageURI: t.coverURI,
      frozen: t.frozen, delisted: t.delisted, exists: t.exists,
      partCount: Number(await contract.partCount(id)),
      totalMinutes: Number(await contract.workMinutes(id)),
      workVersion: Number(await contract.workVersion(id)) };
  };
  return {
    tracks,
    profiles: async (addr) => ({ name: "", metadataURI: "",
      createdAt: 0n, exists: !!(await contract.profiles(addr)) }),
    fileTrack: (id) => contract.tokenTrack(id),
    ownerOf: (id) => contract.ownerOf(id),
    canPlay: (id, addr) => contract.canPlay(id, addr),
    tokenWotsPkHash: (id) => contract.tokenWotsPkHash(id),
    hasHeardSample: (id, addr) => contract.hasHeardSample(addr, id),
    getPlaybackData: async (id, addr) => {
      const trackId = await contract.tokenTrack(id);
      const [t, allowed] = await Promise.all(
        [tracks(trackId), contract.canPlay(id, addr)]);
      return { allowed, trackId, mediaType: t.mediaType,
        contentHash: t.contentHash, imageURI: t.imageURI,
        mediaURI: t.mediaURI, description: "" };
    },
    getPart: async (id, index) => {
      const p = await contract.getPart(id, index);
      return { contentHash: p.contentHash,
        mediaType: Math.max(0, Number(p.mediaType) - 1),
        mediaURI: p.mediaURI, durationMinutes: Number(p.durationMinutes),
        version: Number(p.version) };
    },
    getSamplePlayback: async (id, addr) => {
      const [status, t] = await Promise.all(
        [contract.sampleStatus(addr, id), tracks(id)]);
      return { unlocked: Number(status) !== 0, mediaType: t.mediaType,
        contentHash: t.contentHash, imageURI: t.imageURI,
        sampleURI: t.sampleURI };
    }
  };
}

// Resolve a registered URI to a fetchable https URL. ipfs://CID... goes
// through the configured gateway; https:// passes through unchanged.
export function resolveUri(uri, pinataGateway = "https://gateway.pinata.cloud") {
  if (typeof uri !== "string") return uri;
  if (uri.startsWith("ipfs://"))
    return `${pinataGateway.replace(/\/$/, "")}/ipfs/${uri.slice("ipfs://".length)}`;
  return uri;
}

// Does an on-chain URI point at the ciphertext this server issued?
// Same IPFS CID (any gateway / ipfs:// form), same server /media path
// (host may move), or exact string modulo the ?filename= marker.
export function uriMatchesIssued(onChainUri, issuedUri) {
  if (!issuedUri) return true; // legacy record: nothing issued to bind to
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

// ---- Server ----

// deps are injectable so tests can mock chain reads and pinning:
// createRoutes({ bav, registry, dataDir, pinataJwt, pinataGateway,
//                publicBaseUrl, sessionSecret, sessionTtlSeconds,
//                maxUploadBytes, pinFn, serverKeyJson, serverKeyPath })
// Server keypair: SERVER_KEY_JSON env, else SERVER_KEY_PATH, else
// DATA/server-key.json — generated ML-KEM-768+X25519 on first boot, 0600.
// Rotating it orphans every wrapped key: back it up with DATA.
export function createRoutes({
  bav, registry, dataDir = "./bav-data",
  pinataJwt, pinataGateway = "https://gateway.pinata.cloud",
  publicBaseUrl = "", sessionSecret, sessionTtlSeconds = 600,
  maxUploadBytes = 100e6, pinFn, serverKeyJson, serverKeyPath,
  registryV2 = false
}) {
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(registry ?? "")))
    throw new Error("BAV_ADDRESS must be the registry address (fail-closed)");
  const seen = new Set(); // used nonces (use Redis if you run more than one server)
  const mediaHits = new Map(); // 52: per-IP public-ciphertext egress cap
  // Env secret in production; per-boot random fallback means sessions die
  // on restart (safe) but cannot be verified across instances.
  const secret = sessionSecret || crypto.randomBytes(32).toString("hex");

  for (const d of ["keys", "media", "records"])
    fs.mkdirSync(path.join(dataDir, d), { recursive: true });

  // Server wrapping keypair (post-quantum hybrid). Secret keys never
  // leave this process/disk; artists wrap track keys to the public half
  // (GET /server-key) automatically inside the upload flow.
  const keyFile = serverKeyPath || path.join(dataDir, "server-key.json");
  // Legacy v2 single key or ruling 18A v3 keyring, from env or file;
  // first boot still generates a v2 single key (keyId "legacy-v2").
  let serverKeyring;
  if (serverKeyJson) {
    serverKeyring = parseServerKeyring(serverKeyJson);
  } else if (fs.existsSync(keyFile)) {
    serverKeyring = parseServerKeyring(fs.readFileSync(keyFile, "utf8"));
  } else {
    const generated = generateServerKeypair();
    fs.mkdirSync(path.dirname(keyFile), { recursive: true });
    fs.writeFileSync(keyFile, serializeServerKeypair(generated), { mode: 0o600 });
    serverKeyring = parseServerKeyring(serializeServerKeypair(generated));
  }
  const serverKeypair = serverKeyring.keys[serverKeyring.activeKeyId];
  const serverPublicKey = serverKeypair.publicKey;

  const recordPath = (h) => path.join(dataDir, "records", `${h}.json`);
  const wrappedKeyPath = (h, sample) =>
    path.join(dataDir, "keys", sample ? `${h}.sample.wrapped.key` : `${h}.wrapped.key`);
  const mediaPath = (h, sample) => path.join(dataDir, "media", sample ? `${h}.sample.boltenc` : `${h}.boltenc`);
  const readRecord = (h) => {
    try { return JSON.parse(fs.readFileSync(recordPath(h), "utf8")); } catch { return null; }
  };
  const writePrivate = (p, data) => fs.writeFileSync(p, data, { mode: 0o600 });

  // Pin ciphertext to public IPFS (useless without the key, so public is
  // fine; Pinata simple uploads: 100 MB max). Returns the CID.
  async function pin(cipher, name) {
    if (pinFn) return pinFn(cipher, name);
    const f = new FormData();
    f.append("network", "public");
    f.append("name", name);
    f.append("file", new Blob([cipher]), name);
    const r = await fetch("https://uploads.pinata.cloud/v3/files", {
      method: "POST", headers: { Authorization: `Bearer ${pinataJwt}` }, body: f
    });
    if (!r.ok) throw new Error("Pinata upload failed: " + await r.text());
    return (await r.json()).data.cid;
  }

  // URI the artist registers on-chain for a stored ciphertext. The
  // .boltenc marker stays visible so the app can tell encrypted masters
  // from plain ones. Local-only hosting needs PUBLIC_BASE_URL (https) for
  // createTrack's ipfs://|https:// rule; without it the path is returned
  // and cannot be registered until a public base is configured.
  async function issueUri(cipher, contentHash, sample) {
    const name = sample ? `${contentHash}.sample.boltenc` : `${contentHash}.boltenc`;
    if (pinataJwt || pinFn) {
      const cid = await pin(cipher, name);
      return `ipfs://${cid}?filename=${name}`;
    }
    return `${publicBaseUrl.replace(/\/$/, "")}/media/${name}`;
  }

  // Ruling 26A: EIP-712 ONLY (see header). Fresh (5 min),
  // single-use nonce namespaced by wallet+action, payloadHash over
  // the whole body minus signature/typed. Legacy `message` refused.
  function verify(b, action, id) {
    if (!b?.wallet || !b.signature ||
        !/^0x[0-9a-fA-F]{40}$/.test(b.wallet) ||
        b.message !== undefined ||
        !b.typed || typeof b.typed !== "object" || Array.isArray(b.typed))
      throw new Error("bad message");
    const t = b.typed;
    if (Object.keys(t).sort().join(",") !==
          "action,id,nonce,payloadHash,timestamp" ||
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
    const nonceKey =
      `${String(b.wallet).toLowerCase()}:${action}:${t.nonce}`;
    if (seen.has(nonceKey)) throw new Error("replayed request");
    let signer;
    try {
      signer = recoverEip712Signer({ registry, wallet: b.wallet,
        action: t.action, id: t.id, payloadHash: t.payloadHash,
        timestamp: t.timestamp, nonce: t.nonce }, b.signature);
    } catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    seen.add(nonceKey);
    if (seen.size > 10000) { // bound memory; nonces are single-use + fresh
      const it = seen.values();
      for (let i = 0; i < 5000; i++) seen.delete(it.next().value);
    }
  }

  function makeSession(scope, wallet, id, extra = {}) {
    const exp = Math.floor(Date.now() / 1000) + sessionTtlSeconds;
    const jti = crypto.randomBytes(8).toString("hex");
    const claims = { scope, wallet: String(wallet).toLowerCase(),
      id: String(id), exp, jti, ...extra };
    if (extra.stream === true)
      claims.watermarkId = crypto.createHmac("sha256", secret)
        .update(`BAV-WM-v1|${scope}|${claims.wallet}|${claims.id}|` +
          `${extra.contentHash}|${extra.sample ? "sample" : "master"}|${jti}`)
        .digest().subarray(0, 16).toString("hex");
    const payload = Buffer.from(JSON.stringify(claims)).toString("base64url");
    const sig = crypto.createHmac("sha256", secret).update(payload).digest("base64url");
    return { sessionToken: `${payload}.${sig}`, expiresAt: new Date(exp * 1000).toISOString(), expiresInSeconds: sessionTtlSeconds };
  }

  function verifySession(token) {
    const [payload, sig] = String(token ?? "").split(".");
    if (!payload || !sig) throw new Error("bad session");
    const want = crypto.createHmac("sha256", secret).update(payload).digest("base64url");
    const [a, b] = [Buffer.from(sig), Buffer.from(want)];
    if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) throw new Error("bad session");
    const claims = JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
    if (claims.exp <= Math.floor(Date.now() / 1000)) throw new Error("session expired");
    return claims;
  }

  // Ruling 13: unwrap the artist-wrapped track key ONLY internally
  // (after the alignment gate, for server-side decrypt+watermark
  // streaming) and verify stored ciphertext / key hashes. The return
  // value is a Buffer that must be zeroed by the caller and must
  // never be serialized into a response.
  function unwrapStoredKey(contentHash, record, sample) {
    if (fs.existsSync(mediaPath(contentHash, sample))) {
      const cipher = fs.readFileSync(mediaPath(contentHash, sample));
      const want = sample ? record.sampleCiphertextHash : record.ciphertextHash;
      if (want && !eq(sha256Hex(cipher), want)) throw new Error("ciphertext mismatch");
    }
    let key;
    if (fs.existsSync(wrappedKeyPath(contentHash, sample))) {
      const wrapped = Buffer.from(
        fs.readFileSync(wrappedKeyPath(contentHash, sample), "utf8").trim(), "base64");
      key = unwrapTrackKeyAny(serverKeyring, wrapped, record.artist,
        contentHash, sample);
    } else {
      throw new Error("no stored key");
    }
    if (key.length !== 32) throw new Error("bad stored key");
    const wantKeyHash = sample ? record.sampleKeyHash : record.keyHash;
    if (wantKeyHash && !eq(sha256Hex(key), wantKeyHash)) {
      key.fill(0); throw new Error("key mismatch");
    }
    return key;
  }

  // Per-session watermark trailer (same shapes as the Worker):
  // MP4 free box / WAV LIST INFO / MP3 ID3v1-style tag. Forensic
  // trace for leaked copies, not copy prevention; re-encoding or
  // metadata stripping defeats it, recording playback always works.
  function watermarkTrailer(mediaType, watermarkId) {
    const payload = Buffer.from(`BAVWM1:${watermarkId}`, "utf8");
    if (Number(mediaType) === 1) {
      const out = Buffer.alloc(8 + payload.length);
      out.writeUInt32BE(out.length, 0);
      out.write("free", 4, "ascii"); payload.copy(out, 8);
      return out;
    }
    if (Number(mediaType) === 2) {
      const body = Buffer.concat([Buffer.from("INFO"), payload]);
      const out = Buffer.alloc(8 + body.length + (body.length % 2));
      out.write("LIST", 0, "ascii");
      out.writeUInt32LE(body.length, 4); body.copy(out, 8);
      return out;
    }
    const out = Buffer.alloc(128, 0x20);
    out.write("TAG", 0, "ascii"); payload.copy(out, 3);
    return out;
  }
  function embedWavLsb(plain, watermarkId) {
    if (plain.length < 4096 || plain.toString("ascii", 0, 4) !== "RIFF" ||
        plain.toString("ascii", 8, 12) !== "WAVE") return plain;
    let dataAt = -1;
    for (let i = 12; i + 8 <= Math.min(plain.length, 4096); i++)
      if (plain.toString("ascii", i, i + 4) === "data") { dataAt = i + 8; break; }
    if (dataAt < 0) return plain;
    const id = Buffer.from(watermarkId, "hex");
    const out = Buffer.from(plain);
    for (let r = 0; r < 3; r++)
      for (let bit = 0; bit < 128; bit++) {
        const at = dataAt + (r * 128 + bit) * 2;
        if (at >= out.length) return out;
        out[at] = (out[at] & 0xfe) | ((id[bit >> 3] >> (7 - (bit & 7))) & 1);
      }
    return out;
  }

  // Validate one client-encrypted upload part (master or sample). The
  // artist attests plainHash = SHA-256(plaintext) by signed upload; the
  // server verifies everything checkable without plaintext: container
  // shape, ciphertext hash, and that the wrapped key unwraps (label-bound)
  // to a 32-byte key matching keyHash — unwrapped only for this check and
  // discarded, so a garbage wrap fails at upload, not at first play.
  function validateCipherPart(part, plainHash, label, labelHash = plainHash, artist) {
    if (!part || typeof part !== "object") throw new Error(`${label} ciphertext required`);
    if (part.plaintext !== undefined)
      throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
    const cipher = Buffer.from(String(part.ciphertext ?? ""), "base64");
    if (!isBoltencContainer(cipher))
      throw new Error(`${label} is not a .boltenc v1 container — encrypt in the app before upload`);
    if (cipher.length > maxUploadBytes + 36)
      throw new Error(`${label} is over ${Math.floor(maxUploadBytes / 1e6)} MB (upload limit)`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(plainHash ?? ""))
      throw new Error(`${label} plaintext hash (0x + 64 hex) required`);
    const ciphertextHash = sha256Hex(cipher);
    if (!eq(part.ciphertextHash ?? "", ciphertextHash))
      throw new Error(`${label} ciphertextHash does not match the uploaded ciphertext`);
    const wrapped = Buffer.from(String(part.wrappedKey ?? ""), "base64");
    if (wrapped.length !== WRAPPED_KEY_BYTES || (wrapped[0] !== 2 && wrapped[0] !== 3))
      throw new Error(`${label} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM}); RSA wraps are rejected`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part.keyHash ?? ""))
      throw new Error(`${label} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    let unwrapped;
    try {
      unwrapped = unwrapTrackKeyAny(serverKeyring, wrapped, artist,
        labelHash, label === "sample");
    } catch {
      throw new Error(`${label} wrappedKey does not unwrap under the BAV-KEY-WRAP-v3/v2 label for this artist and contentHash`);
    }
    const wrapOk = unwrapped.length === 32 && eq(sha256Hex(unwrapped), part.keyHash);
    unwrapped.fill(0);
    if (!wrapOk)
      throw new Error(`${label} wrappedKey does not match keyHash`);
    return { cipher, ciphertextHash, wrapped, keyHash: String(part.keyHash).toLowerCase() };
  }

  return {
    // GET /server-key — public wrapping key for artist-side encryption.
    // Artists pin the fingerprint out-of-band; a swapped server key would
    // let a fake server collect wrapped keys it can unwrap.
    // GET /server-key[?artist=0x..] — ruling 18A: with an artist, the
    // active generation's per-artist envelope public key (wrap v3);
    // without, the active master public key, labelled legacy v2 for
    // back-compat. A malformed artist fails closed, never falls back.
    serverKey(artist) {
      if (artist === undefined || artist === null) {
        return { json: {
          algorithm: WRAP_ALGORITHM,
          publicKey: serverPublicKey.toString("base64"),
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
        publicKey: kp.publicKey.toString("base64"),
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

    // POST /upload — ciphertext only, see flow in the header. Body:
    // { wallet, trackId (0 = pre-registration), signature, typed,
    //   contentHash, ciphertext: base64 .boltenc, wrappedKey: base64,
    //   keyHash, ciphertextHash,
    //   sample?: { sampleHash, ciphertext, wrappedKey, keyHash,
    //              ciphertextHash } }
    // Returns { contentHash, mediaURI, sampleURI, sampleHash,
    //           alreadyStored, nextStep }
    // Ruling 12A/6B/43A: attestation, tracklist store, and fiat
    // windows live on the Cloudflare Worker (production). This Node
    // server fails closed with a plain reason instead of 404, so an
    // app pointed here never silently falls back to plain paths
    // that revert once the on-chain attestor is set.
    async attest() {
      throw new Error("attestation is not configured on this server — use the Worker key server (ATTESTOR_PRIVATE_KEY) for ruling 12A attested paths");
    },
    async tracklist() {
      throw new Error("tracklist store is not configured on this server — use the Worker key server");
    },
    async fiatCheckout() {
      throw new Error("crypto-only launch: fiat window dormant/not wired — crypto wallet payment only; Stripe/PayPal/Plaid proceeds will escrow until the dispute window closes");
    },

    async upload(b) {
      const trackId = b.trackId ?? 0;
      // App-exact split: cover-only = upload/<trackId>, else the
      // commit is uploadCommit/0.
      if (b.coverOnly) verify(b, "upload", trackId);
      else verify(b, "uploadCommit", 0);
      if (b.plaintext !== undefined || b.fileBase64 !== undefined ||
          (b.sample && typeof b.sample === "string"))
        throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      const master = validateCipherPart(b, contentHash, "master", contentHash, b.wallet);
      const sample = b.sample
        ? { ...validateCipherPart(b.sample, b.sample.sampleHash, "sample", contentHash, b.wallet),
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

      let record = readRecord(contentHash);
      if (record && !eq(record.artist, b.wallet))
        throw new Error("upload rejected"); // same master, different artist: no key oracle
      const alreadyStored = !!record;

      if (!record) {
        const mediaURI = await issueUri(master.cipher, contentHash, false);
        writePrivate(mediaPath(contentHash, false), master.cipher);
        writePrivate(wrappedKeyPath(contentHash, false), master.wrapped.toString("base64"));
        record = {
          contentHash, artist: String(b.wallet).toLowerCase(),
          encryption: "client",
          mediaURI,
          ciphertextHash: master.ciphertextHash, keyHash: master.keyHash,
          sampleURI: null, sampleHash: null,
          sampleCiphertextHash: null, sampleKeyHash: null,
          createdAt: new Date().toISOString()
        };
      }
      // Re-upload by the same artist keeps the existing ciphertext + key:
      // copies already sold must stay decryptable, so the key never rotates.
      // 5B (supersedes 54 sample-lock, Worker parity): sample may be
      // replaced; changes append to record.sampleHistory, creator
      // records setSample on-chain and pays added storage (7A).
      if (sample && !eq(record.sampleHash ?? "", sample.sampleHash)) {
        record.sampleHistory = [...(record.sampleHistory ?? []), {
          oldSampleHash: record.sampleHash ?? null,
          newSampleHash: sample.sampleHash,
          at: new Date().toISOString() }];
        // Issue/pin first: if pinning fails, stored files and record stay
        // consistent with the previously registered sample.
        const newSampleURI = await issueUri(sample.cipher, contentHash, true);
        writePrivate(mediaPath(contentHash, true), sample.cipher);
        writePrivate(wrappedKeyPath(contentHash, true), sample.wrapped.toString("base64"));
        record.sampleURI = newSampleURI;
        record.sampleHash = sample.sampleHash;
        record.sampleCiphertextHash = sample.ciphertextHash;
        record.sampleKeyHash = sample.keyHash;
      }
      writePrivate(recordPath(contentHash), JSON.stringify(record, null, 2));
      return { json: {
        contentHash,
        mediaURI: record.mediaURI,
        sampleURI: record.sampleURI,
        sampleHash: record.sampleHash,
        alreadyStored,
        nextStep: Number(trackId) === 0
          ? "register with createTrack(mediaType, contentHash, description, imageURI, sampleURI, mediaURI, price)"
          : (registryV2
              ? "record a changed sample with setSample(trackId, sampleURI, sampleHash, storageBytes) and pay added storage (7A); cover via setCover"
              : "if these URIs differ from the track's, record them with updateTrackURIs(trackId, imageURI, sampleURI, mediaURI)")
      } };
    },

    // POST /play — body in docs/wots-content-unlock.md. Returns a
    // bound stream session (ruling 13, never the key):
    // { stream, watermark, mediaURI, contentHash, trackId, tokenId,
    //   mediaType, format, sessionToken, expiresAt, expiresInSeconds }
    async play(b) {
      verify(b, "play", b.tokenId); // (1) fresh wallet signature
      const fail = () => { throw new Error(GENERIC_PLAY); };
      if (!b.wots) fail(); // (2) .bolt line must be presented
      let data, owner, playable, anchoredPkHash, trackId;
      try {
        [data, owner, playable, anchoredPkHash, trackId] = await Promise.all([
          bav.getPlaybackData(b.tokenId, b.wallet),
          bav.ownerOf(b.tokenId),
          bav.canPlay(b.tokenId, b.wallet),
          bav.tokenWotsPkHash(b.tokenId),
          bav.fileTrack(b.tokenId)
        ]);
      } catch { fail(); }
      // trackId from the chain, cross-checked two ways; (3) ownership,
      // (4) canPlay/allowed (profile, frozen file/track, pause inside).
      if (!trackId || String(trackId) === "0" || String(data.trackId) !== String(trackId)) fail();
      if (!data.allowed || !playable || !eq(owner, b.wallet)) fail();
      if (!data.mediaURI || !data.contentHash || eq(data.contentHash, ethers.ZeroHash)) fail();
      // (2) line verifies against THIS NFT's anchored pattern (zero fails).
      verifyWotsLine({
        registry, wallet: b.wallet, tokenId: b.tokenId,
        trackId, anchoredPkHash, line: b.wots
      });
      // (5) binding: the registered mediaURI must be the ciphertext this
      // server issued (artist URI swap fails), the stored ciphertext and
      // wrapped key must match their recorded hashes. The player verifies
      // SHA-256(decrypted) == on-chain contentHash before playing.
      let track0;
      try { track0 = await bav.tracks(trackId); } catch { fail(); }
      const partIndex = b.partIndex === undefined ? 0 : Number(b.partIndex);
      const partCount = track0.partCount ?? 1;
      if (!Number.isSafeInteger(partIndex) || partIndex < 0 || partIndex >= partCount) fail();
      let part = null;
      if (bav.getPart) { try { part = await bav.getPart(trackId, partIndex); } catch { fail(); } }
      const contentHash = String(part?.contentHash ?? data.contentHash).toLowerCase();
      const mediaURI = part?.mediaURI ?? data.mediaURI;
      const mediaType = part?.mediaType ?? Number(data.mediaType);
      const record = readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash)) fail();
      // Artist binding: the track's on-chain artist must be the artist who
      // uploaded this ciphertext. Without this, a copycat could register
      // the same public mediaURI/contentHash as their own track and their
      // buyers would pass every other alignment and receive the key.
      let track;
      try { track = await bav.tracks(trackId); } catch { fail(); }
      if (!track.exists || !eq(track.artist, record.artist)) fail();
      if (!uriMatchesIssued(mediaURI, record.mediaURI)) fail();
      try { unwrapStoredKey(contentHash, record, false).fill(0); }
      catch { fail(); }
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
        format: "boltenc-v1",
        ...makeSession("play", b.wallet, b.tokenId, {
          stream: true, sample: false, contentHash,
          trackId: Number(trackId), mediaType })
      } };
    },

    // POST /sample — { wallet, trackId, signature, typed }
    // Returns a bound stream session for locked samples (never the
    // key), or the plain public-preview URL for artist-hosted ones.
    async sample(b) {
      verify(b, "sample", b.trackId); // fresh wallet signature
      const fail = () => { throw new Error(GENERIC_SAMPLE); };
      let t, profile, heard, playback;
      try {
        [t, profile, heard, playback] = await Promise.all([
          bav.tracks(b.trackId),
          bav.profiles(b.wallet),
          bav.hasHeardSample(b.trackId, b.wallet),
          bav.getSamplePlayback(b.trackId, b.wallet)
        ]);
      } catch { fail(); }
      if (!t.exists || !profile.exists) fail();
      // Entitlement is the on-chain record (once paid, forever entitled;
      // the artist hears their own sample free) — never event scanning.
      const entitled = heard || eq(t.artist, b.wallet);
      if (!entitled || !playback.unlocked || !playback.sampleURI) fail();
      if (!eq(playback.contentHash, t.contentHash)) fail();

      const contentHash = String(t.contentHash).toLowerCase();
      const record = readRecord(contentHash);
      let locked = false;
      if (/\.boltenc($|\?)/i.test(playback.sampleURI) && !record?.sampleURI) fail();
      // Artist binding (copycat protection, as in /play): an encrypted
      // sample key is released only for the uploading artist's own track.
      // A plain self-hosted sampleURI is the artist's public preview and
      // is returned as-is even if an encrypted record also exists.
      if (record?.sampleURI && /\.boltenc($|\?)/i.test(playback.sampleURI)) {
        if (!eq(t.artist, record.artist)) fail();
        // Client-encrypted sample: registered sampleURI must be the issued
        // ciphertext; stored ciphertext + wrapped key must match records.
        if (!uriMatchesIssued(playback.sampleURI, record.sampleURI)) fail();
        try { unwrapStoredKey(contentHash, record, true).fill(0); locked = true; }
        catch { fail(); }
      }
      return { json: {
        stream: locked, watermark: locked,
        url: locked ? null : resolveUri(playback.sampleURI, pinataGateway),
        sampleURI: playback.sampleURI,
        trackId: Number(b.trackId),
        mediaType: Number(playback.mediaType),
        contentHash,
        sampleHash: record?.sampleHash ?? null,
        format: locked ? "boltenc-v1" : "plain",
        ...makeSession("sample", b.wallet, b.trackId, locked ? {
          stream: true, sample: true, contentHash,
          trackId: Number(b.trackId),
          mediaType: Number(playback.mediaType) } : {})
      } };
    },

    // POST /stream { sessionToken } — ruling 13 D+watermark (v1
    // legacy containers here; the Worker streams v2 piece by piece).
    // Decrypts server-side, verifies SHA-256(plaintext) against the
    // bound hash before emitting, embeds the session watermark.
    async stream(b) {
      const claims = verifySession(b.sessionToken);
      if (claims.stream !== true ||
          (claims.scope !== "play" && claims.scope !== "sample") ||
          !/^0x[0-9a-f]{64}$/.test(String(claims.contentHash ?? "")) ||
          !/^[0-9a-f]{32}$/.test(String(claims.watermarkId ?? "")))
        throw new Error("bad stream session");
      const sample = claims.sample === true;
      const contentHash = String(claims.contentHash).toLowerCase();
      const record = readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash))
        throw new Error("locked media unavailable");
      const expectedHash = sample ? record.sampleHash : contentHash;
      if (!expectedHash || !fs.existsSync(mediaPath(contentHash, sample)))
        throw new Error("locked media unavailable");
      const key = unwrapStoredKey(contentHash, record, sample);
      let plain;
      try {
        plain = decryptBoltenc(
          fs.readFileSync(mediaPath(contentHash, sample)), key);
      } finally { key.fill(0); }
      if (!eq(sha256Hex(plain), expectedHash)) {
        plain.fill(0);
        throw new Error("decrypted media does not match its bound hash");
      }
      // 70: watermark trace only, 1-year retention, operator file
      // only (no endpoint, no listening history).
      try {
        const tracePath = path.join(dataDir, "watermark-traces.jsonl");
        const now = Date.now();
        let lines = [];
        try { lines = fs.readFileSync(tracePath, "utf8").split("\n").filter(Boolean)
          .filter((l) => { try { return JSON.parse(l).expiresAt > now; } catch { return false; } }); } catch {}
        lines.push(JSON.stringify({ watermarkId: claims.watermarkId,
          wallet: claims.wallet, contentHash, sample,
          createdAt: now, expiresAt: now + 365 * 24 * 3600_000 }));
        writePrivate(tracePath, lines.join("\n") + "\n");
      } catch {}
      const mediaType = Number(claims.mediaType ?? 0);
      const marked = mediaType === 2
        ? embedWavLsb(plain, claims.watermarkId) : plain;
      const raw = Buffer.concat(
        [marked, watermarkTrailer(mediaType, claims.watermarkId)]);
      plain.fill(0);
      return { raw,
        type: ["audio/mpeg", "video/mp4", "audio/wav"][mediaType] ??
          "application/octet-stream",
        headers: { "Cache-Control": "no-store",
          "X-Content-Type-Options": "nosniff",
          "X-BAV-Watermark": "session",
          "Content-Disposition": "inline" } };
    },

    // POST /session — { sessionToken } -> { valid, scope, wallet, id,
    // expiresAt }. Lets the app confirm a stream session is in-window.
    async session(b) {
      const claims = verifySession(b.sessionToken);
      return { json: {
        valid: true, scope: claims.scope, wallet: claims.wallet, id: claims.id,
        expiresAt: new Date(claims.exp * 1000).toISOString()
      } };
    },

    // GET /media/<contentHash>[.sample].boltenc — public ciphertext for
    // local hosting (useless without the key). Hash-shaped names only.
    media(name, ip = "unknown") {
      const m = String(name).match(/^(0x[0-9a-fA-F]{64})(\.sample)?\.boltenc$/);
      if (!m) throw new Error("not found");
      // 52: public ciphertext, per-IP egress cap (Worker parity).
      const now = Date.now(), key = String(ip).slice(0, 64);
      const hits = (mediaHits.get(key) ?? []).filter((t) => t > now - 3600_000);
      if (hits.length >= 600) throw new Error("rate limit: too many media requests this hour — wait and retry");
      hits.push(now); mediaHits.set(key, hits);
      const p = mediaPath(m[1].toLowerCase(), !!m[2]);
      if (!fs.existsSync(p)) throw new Error("not found");
      return { raw: fs.readFileSync(p), type: "application/octet-stream" };
    }
  };
}

function main() {
  const {
    RPC_URL, BAV_ADDRESS, PINATA_JWT,
    PINATA_GATEWAY = "https://gateway.pinata.cloud",
    PUBLIC_BASE_URL = "", SESSION_SECRET,
    SESSION_TTL_SECONDS = "600", MAX_UPLOAD_BYTES = "100000000",
    SERVER_KEY_JSON, SERVER_KEY_PATH, BAV_REGISTRY_V2 = "0",
    PORT = 8787, DATA = "./bav-data"
  } = process.env;
  if (!RPC_URL || !BAV_ADDRESS) throw new Error("Set RPC_URL and BAV_ADDRESS");
  if (!PINATA_JWT && !PUBLIC_BASE_URL)
    console.warn("warning: no PINATA_JWT and no PUBLIC_BASE_URL — uploads return /media paths that cannot be registered on-chain until one is set");
  if (!SESSION_SECRET)
    console.warn("warning: no SESSION_SECRET — using a per-boot random secret; sessions die on restart");
  const registryV2 = BAV_REGISTRY_V2 === "1";
  const bav = normalizeBav(new ethers.Contract(BAV_ADDRESS,
    registryV2 ? ABI_V2 : ABI, new ethers.JsonRpcProvider(RPC_URL)),
    registryV2);
  const routes = createRoutes({
    bav, registry: BAV_ADDRESS, dataDir: DATA,
    pinataJwt: PINATA_JWT, pinataGateway: PINATA_GATEWAY,
    publicBaseUrl: PUBLIC_BASE_URL, sessionSecret: SESSION_SECRET,
    // 59: NaN config fails closed, never immortal sessions / no cap.
    sessionTtlSeconds: (() => { const n = Number(SESSION_TTL_SECONDS);
      if (!Number.isInteger(n) || n < 1 || n > 86400)
        throw new Error("SESSION_TTL_SECONDS invalid (fail-closed)");
      return n; })(),
    maxUploadBytes: (() => { const n = Number(MAX_UPLOAD_BYTES);
      if (!Number.isInteger(n) || n < 1 || n > 2e9)
        throw new Error("MAX_UPLOAD_BYTES invalid (fail-closed)");
      return n; })(),
    serverKeyJson: SERVER_KEY_JSON, serverKeyPath: SERVER_KEY_PATH,
    registryV2
  });

  http.createServer(async (req, res) => {
    const cors = { "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "Content-Type",
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY",
      "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
      "Cache-Control": "no-store" };
    const end = (code, body, type = "text/plain", extra = {}) => { res.writeHead(code, { ...cors, "Content-Type": type, ...extra }); res.end(body); };
    try {
      if (req.method === "OPTIONS") return end(204, "");
      const url = new URL(req.url, "http://localhost");
      if (req.method === "GET" && url.pathname === "/server-key") {
        const artist = url.searchParams.get("artist");
        const out = routes.serverKey(artist === null ? undefined : artist);
        return end(200, JSON.stringify(out.json), "application/json");
      }
      if (req.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = routes.media(decodeURIComponent(url.pathname.slice("/media/".length)),
          req.socket?.remoteAddress || "unknown");
        return end(200, out.raw, out.type);
      }
      const name = url.pathname.slice(1);
      // 57: allowlist only — inherited Object properties
      // (toString/constructor) are never dispatchable endpoints.
      const POST = new Set(["upload", "play", "sample", "stream", "session",
        "attest", "tracklist", "fiatCheckout"]);
      if (req.method !== "POST" || !POST.has(name))
        return end(404, "not found");
      // 51: capped while reading; cover base64 rides /upload only.
      const cap = name === "upload" ? 64 * 1024 * 1024 : 1024 * 1024; // legacy direct upload; larger masters use Worker streaming
      let size = 0; const chunks = [];
      for await (const c of req) {
        if ((size += c.length) > cap) return end(413, "request body too large");
        chunks.push(c);
      }
      const out = await routes[name](JSON.parse(Buffer.concat(chunks)));
      out.json ? end(200, JSON.stringify(out.json), "application/json") : end(200, out.raw, out.type, out.headers);
    } catch (e) {
      // 61: no internal error oracle (paths/RPC/SQL never leak).
      const m = String(e?.message || "request failed");
      end(400, m.length <= 300 && !/https?:\/\/|\/(home|Users|var|tmp)\//.test(m)
        ? m : "request failed — wait a minute and retry");
    }
  }).listen(PORT, () => console.log("BAV key server on :" + PORT));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
