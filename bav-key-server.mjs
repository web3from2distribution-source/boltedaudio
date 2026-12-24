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
// KEY CUSTODY, stated honestly: the wrapped key can be unwrapped only with
// this server's private key, and the server unwraps it only inside /play
// or /sample after the full alignment gate, to release it session-bound to
// the aligned owner. In normal operation the server never sees plaintext
// and never decrypts a master. But whoever holds the server private key
// (operator, or an attacker who steals it) plus the public ciphertext
// could unwrap a track key and decrypt that master. That is the remaining
// trust: protect SERVER_KEY_JSON / DATA like money, back them up (losing
// them loses every key), run behind HTTPS. Threshold/HSM custody is the
// later hardening; see docs/encryption-format.md.
//
// UPLOAD FLOW (artist, authenticated by fresh wallet signature):
//   0. GET /server-key -> { algorithm, publicKey (base64: ML-KEM-768 pk ||
//      X25519 pk), fingerprint }. The app encrypts locally, self-tests the
//      container, and hybrid-wraps the track key automatically, bound to
//      label "BAV-KEY-WRAP-v2|<contentHash>|master" (sample: "|sample").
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
// NFT must both align or the player does not start — enforced HERE, at key
// release, not only in the app. POST /play requires ALL of:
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
// with key: null (public preview, artist's choice).
//
// Key release is session-bound: /play and /sample return a short-lived
// HMAC session token (default 10 min) alongside the key. The app must hold
// the key in memory only and clear it on lock/logout/track change/expiry;
// re-play after expiry re-runs the full alignment gate.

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
export const WRAP_ALGORITHM = "ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM";
export const SERVER_PUBLIC_KEY_BYTES = 1184 + 32;
export const WRAPPED_KEY_BYTES = 1 + 1088 + 32 + 12 + 32 + 16;

export const keyWrapLabel = (contentHash, sample) =>
  Buffer.from(`BAV-KEY-WRAP-v2|${String(contentHash).toLowerCase()}|${sample ? "sample" : "master"}`, "utf8");

const isAllZero = (b) => b.every((x) => x === 0);

function deriveKek(mlkemSS, x25519SS, serverPublicKey, label) {
  if (isAllZero(x25519SS)) throw new Error("bad wrap"); // RFC 7748 contributory check
  return Buffer.from(crypto.hkdfSync(
    "sha256",
    Buffer.concat([Buffer.from(mlkemSS), Buffer.from(x25519SS)]),
    crypto.createHash("sha256").update(serverPublicKey).digest(),
    label, 32));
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
  const o = typeof json === "string" ? JSON.parse(json) : json;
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

// Wrap a 32-byte track key to the server hybrid public key. This is the
// reference implementation the app mirrors in-browser (same bytes out).
export function wrapTrackKey(serverPublicKey, trackKey, contentHash, sample) {
  const pub = Buffer.from(serverPublicKey);
  if (pub.length !== SERVER_PUBLIC_KEY_BYTES) throw new Error("bad server public key");
  const { cipherText, sharedSecret } = ml_kem768.encapsulate(pub.subarray(0, 1184));
  const ephSecret = x25519.utils.randomSecretKey();
  const ephPublic = x25519.getPublicKey(ephSecret);
  const xSS = x25519.getSharedSecret(ephSecret, pub.subarray(1184));
  const label = keyWrapLabel(contentHash, sample);
  const kek = deriveKek(sharedSecret, xSS, pub, label);
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", kek, iv);
  cipher.setAAD(Buffer.concat([label, Buffer.from(cipherText), Buffer.from(ephPublic)]));
  const body = Buffer.concat([cipher.update(trackKey), cipher.final()]);
  kek.fill(0);
  return Buffer.concat([Buffer.from([2]), Buffer.from(cipherText),
    Buffer.from(ephPublic), iv, body, cipher.getAuthTag()]);
}

export function unwrapTrackKey(serverKeypair, wrapped, contentHash, sample) {
  const w = Buffer.from(wrapped);
  if (w.length !== WRAPPED_KEY_BYTES || w[0] !== 2) throw new Error("bad wrap");
  const mlkemCt = w.subarray(1, 1 + 1088);
  const ephPublic = w.subarray(1 + 1088, 1 + 1088 + 32);
  const iv = w.subarray(1 + 1088 + 32, 1 + 1088 + 32 + 12);
  const body = w.subarray(1 + 1088 + 32 + 12, w.length - 16);
  const tag = w.subarray(w.length - 16);
  const mlkemSS = ml_kem768.decapsulate(mlkemCt, serverKeypair.mlkemSecretKey);
  const xSS = x25519.getSharedSecret(serverKeypair.x25519SecretKey, ephPublic);
  const label = keyWrapLabel(contentHash, sample);
  const kek = deriveKek(mlkemSS, xSS, serverKeypair.publicKey, label);
  const decipher = crypto.createDecipheriv("aes-256-gcm", kek, iv);
  decipher.setAAD(Buffer.concat([label, mlkemCt, ephPublic]));
  decipher.setAuthTag(tag);
  const key = Buffer.concat([decipher.update(body), decipher.final()]);
  kek.fill(0);
  return key;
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
  maxUploadBytes = 100e6, pinFn, serverKeyJson, serverKeyPath
}) {
  const seen = new Set(); // used nonces (use Redis if you run more than one server)
  // Env secret in production; per-boot random fallback means sessions die
  // on restart (safe) but cannot be verified across instances.
  const secret = sessionSecret || crypto.randomBytes(32).toString("hex");

  for (const d of ["keys", "media", "records"])
    fs.mkdirSync(path.join(dataDir, d), { recursive: true });

  // Server wrapping keypair (post-quantum hybrid). Secret keys never
  // leave this process/disk; artists wrap track keys to the public half
  // (GET /server-key) automatically inside the upload flow.
  const keyFile = serverKeyPath || path.join(dataDir, "server-key.json");
  let serverKeypair;
  if (serverKeyJson) {
    serverKeypair = parseServerKeypair(serverKeyJson);
  } else if (fs.existsSync(keyFile)) {
    serverKeypair = parseServerKeypair(fs.readFileSync(keyFile, "utf8"));
  } else {
    serverKeypair = generateServerKeypair();
    fs.mkdirSync(path.dirname(keyFile), { recursive: true });
    fs.writeFileSync(keyFile, serializeServerKeypair(serverKeypair), { mode: 0o600 });
  }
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

  // message = "BAV|action|id|timestampMs|nonce", signed by the wallet.
  // Must be fresh (60 s) and single-use.
  function verify(b, action, id) {
    const [tag, act, mid, ts, nonce] = String(b?.message ?? "").split("|");
    if (tag !== "BAV" || act !== action || mid !== String(id) || !nonce || !b.wallet || !b.signature)
      throw new Error("bad message");
    if (!/^\d+$/.test(ts ?? "") || Math.abs(Date.now() - Number(ts)) > 300_000)
      throw new Error("stale request");
    if (seen.has(nonce)) throw new Error("replayed request");
    let signer;
    try { signer = ethers.verifyMessage(b.message, b.signature); }
    catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    seen.add(nonce);
    if (seen.size > 10000) { // bound memory; nonces are single-use + 60s-fresh
      const it = seen.values();
      for (let i = 0; i < 5000; i++) seen.delete(it.next().value);
    }
  }

  function makeSession(scope, wallet, id) {
    const exp = Math.floor(Date.now() / 1000) + sessionTtlSeconds;
    const payload = Buffer.from(JSON.stringify({
      scope, wallet: String(wallet).toLowerCase(), id: String(id),
      exp, jti: crypto.randomBytes(8).toString("hex")
    })).toString("base64url");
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

  // Key custody at release: unwrap the artist-wrapped track key (only
  // here, only after the alignment gate) and verify the binding the
  // server CAN check without plaintext: stored ciphertext still hashes to
  // the recorded ciphertextHash, and SHA-256(unwrapped key) is the
  // recorded keyHash. Plaintext-hash verification happens in the player
  // after decryption, against the on-chain contentHash.
  function releaseKey(contentHash, record, sample) {
    if (fs.existsSync(mediaPath(contentHash, sample))) {
      const cipher = fs.readFileSync(mediaPath(contentHash, sample));
      const want = sample ? record.sampleCiphertextHash : record.ciphertextHash;
      if (want && !eq(sha256Hex(cipher), want)) throw new Error("ciphertext mismatch");
    }
    let key;
    if (fs.existsSync(wrappedKeyPath(contentHash, sample))) {
      const wrapped = Buffer.from(
        fs.readFileSync(wrappedKeyPath(contentHash, sample), "utf8").trim(), "base64");
      key = unwrapTrackKey(serverKeypair, wrapped, contentHash, sample);
    } else {
      throw new Error("no stored key");
    }
    if (key.length !== 32) throw new Error("bad stored key");
    const wantKeyHash = sample ? record.sampleKeyHash : record.keyHash;
    if (wantKeyHash && !eq(sha256Hex(key), wantKeyHash)) throw new Error("key mismatch");
    return key.toString("base64");
  }

  // Validate one client-encrypted upload part (master or sample). The
  // artist attests plainHash = SHA-256(plaintext) by signed upload; the
  // server verifies everything checkable without plaintext: container
  // shape, ciphertext hash, and that the wrapped key unwraps (label-bound)
  // to a 32-byte key matching keyHash — unwrapped only for this check and
  // discarded, so a garbage wrap fails at upload, not at first play.
  function validateCipherPart(part, plainHash, label, labelHash = plainHash) {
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
    if (wrapped.length !== WRAPPED_KEY_BYTES || wrapped[0] !== 2)
      throw new Error(`${label} wrappedKey must be the track key hybrid-wrapped to GET /server-key (${WRAP_ALGORITHM}); RSA wraps are rejected`);
    if (!/^0x[0-9a-fA-F]{64}$/.test(part.keyHash ?? ""))
      throw new Error(`${label} keyHash (SHA-256 of the track key, 0x + 64 hex) required`);
    let unwrapped;
    try {
      unwrapped = unwrapTrackKey(serverKeypair, wrapped, labelHash, label === "sample");
    } catch {
      throw new Error(`${label} wrappedKey does not unwrap under the BAV-KEY-WRAP-v2 label for this contentHash`);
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
    serverKey() {
      return { json: {
        algorithm: WRAP_ALGORITHM,
        publicKey: serverPublicKey.toString("base64"),
        fingerprint: sha256Hex(serverPublicKey),
        wrapLabel: "BAV-KEY-WRAP-v2|<contentHash>|master (sample: |sample)"
      } };
    },

    // POST /upload — ciphertext only, see flow in the header. Body:
    // { wallet, trackId (0 = pre-registration), message, signature,
    //   contentHash, ciphertext: base64 .boltenc, wrappedKey: base64,
    //   keyHash, ciphertextHash,
    //   sample?: { sampleHash, ciphertext, wrappedKey, keyHash,
    //              ciphertextHash } }
    // Returns { contentHash, mediaURI, sampleURI, sampleHash,
    //           alreadyStored, nextStep }
    async upload(b) {
      const trackId = b.trackId ?? 0;
      verify(b, "upload", trackId);
      if (b.plaintext !== undefined || b.fileBase64 !== undefined ||
          (b.sample && typeof b.sample === "string"))
        throw new Error("plaintext uploads are rejected — encrypt in the app before upload");
      const contentHash = String(b.contentHash ?? "").toLowerCase();
      const master = validateCipherPart(b, contentHash, "master");
      const sample = b.sample
        ? { ...validateCipherPart(b.sample, b.sample.sampleHash, "sample", contentHash),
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
      if (sample && !eq(record.sampleHash ?? "", sample.sampleHash)) {
        // New/changed preview: fresh sample ciphertext + wrapped key; the
        // artist records the new sampleURI via updateTrackURIs.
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
          : "if these URIs differ from the track's, record them with updateTrackURIs(trackId, imageURI, sampleURI, mediaURI)"
      } };
    },

    // POST /play — body in docs/wots-content-unlock.md. Returns
    // { key (base64, 32 bytes), url, mediaURI, contentHash, trackId,
    //   tokenId, mediaType, format, sessionToken, expiresAt,
    //   expiresInSeconds }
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
      const contentHash = String(data.contentHash).toLowerCase();
      const record = readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash)) fail();
      // Artist binding: the track's on-chain artist must be the artist who
      // uploaded this ciphertext. Without this, a copycat could register
      // the same public mediaURI/contentHash as their own track and their
      // buyers would pass every other alignment and receive the key.
      let track;
      try { track = await bav.tracks(trackId); } catch { fail(); }
      if (!track.exists || !eq(track.artist, record.artist)) fail();
      if (!eq(track.contentHash, contentHash)) fail();
      if (!uriMatchesIssued(data.mediaURI, record.mediaURI)) fail();
      let key;
      try { key = releaseKey(contentHash, record, false); }
      catch { fail(); }
      return { json: {
        key, // base64 32-byte AES-256 key; app holds in memory only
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

    // POST /sample — { wallet, trackId, message, signature }
    // Returns { key (base64 or null for artist-hosted plain sample), url,
    //   sampleURI, trackId, mediaType, contentHash, format,
    //   sessionToken, expiresAt, expiresInSeconds }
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
      let key = null;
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
        try { key = releaseKey(contentHash, record, true); }
        catch { fail(); }
      }
      return { json: {
        key, // null = artist-hosted plain sampleURI (public preview)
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

    // POST /session — { sessionToken } -> { valid, scope, wallet, id,
    // expiresAt }. Lets the app confirm a released key is still in-window.
    async session(b) {
      const claims = verifySession(b.sessionToken);
      return { json: {
        valid: true, scope: claims.scope, wallet: claims.wallet, id: claims.id,
        expiresAt: new Date(claims.exp * 1000).toISOString()
      } };
    },

    // GET /media/<contentHash>[.sample].boltenc — public ciphertext for
    // local hosting (useless without the key). Hash-shaped names only.
    media(name) {
      const m = String(name).match(/^(0x[0-9a-fA-F]{64})(\.sample)?\.boltenc$/);
      if (!m) throw new Error("not found");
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
    SERVER_KEY_JSON, SERVER_KEY_PATH,
    PORT = 8787, DATA = "./bav-data"
  } = process.env;
  if (!RPC_URL || !BAV_ADDRESS) throw new Error("Set RPC_URL and BAV_ADDRESS");
  if (!PINATA_JWT && !PUBLIC_BASE_URL)
    console.warn("warning: no PINATA_JWT and no PUBLIC_BASE_URL — uploads return /media paths that cannot be registered on-chain until one is set");
  if (!SESSION_SECRET)
    console.warn("warning: no SESSION_SECRET — using a per-boot random secret; sessions die on restart");
  const bav = new ethers.Contract(BAV_ADDRESS, ABI, new ethers.JsonRpcProvider(RPC_URL));
  const routes = createRoutes({
    bav, registry: BAV_ADDRESS, dataDir: DATA,
    pinataJwt: PINATA_JWT, pinataGateway: PINATA_GATEWAY,
    publicBaseUrl: PUBLIC_BASE_URL, sessionSecret: SESSION_SECRET,
    sessionTtlSeconds: Number(SESSION_TTL_SECONDS),
    maxUploadBytes: Number(MAX_UPLOAD_BYTES),
    serverKeyJson: SERVER_KEY_JSON, serverKeyPath: SERVER_KEY_PATH
  });

  http.createServer(async (req, res) => {
    const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "Content-Type" };
    const end = (code, body, type = "text/plain") => { res.writeHead(code, { ...cors, "Content-Type": type }); res.end(body); };
    try {
      if (req.method === "OPTIONS") return end(204, "");
      const url = new URL(req.url, "http://localhost");
      if (req.method === "GET" && url.pathname === "/server-key") {
        const out = routes.serverKey();
        return end(200, JSON.stringify(out.json), "application/json");
      }
      if (req.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = routes.media(decodeURIComponent(url.pathname.slice("/media/".length)));
        return end(200, out.raw, out.type);
      }
      const name = url.pathname.slice(1);
      if (req.method !== "POST" || !routes[name] || name === "media" || name === "serverKey")
        return end(404, "not found");
      let size = 0; const chunks = [];
      for await (const c of req) { if ((size += c.length) > 300e6) return end(413, "too large"); chunks.push(c); }
      const out = await routes[name](JSON.parse(Buffer.concat(chunks)));
      out.json ? end(200, JSON.stringify(out.json), "application/json") : end(200, out.raw, out.type);
    } catch (e) { end(400, e.reason || e.message); }
  }).listen(PORT, () => console.log("BAV key server on :" + PORT));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
