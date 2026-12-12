// BAV key server. Node 18+.  npm i ethers
//
//   RPC_URL=... BAV_ADDRESS=0x... [PINATA_JWT=...] [PUBLIC_BASE_URL=https://keys.example]
//   [SESSION_SECRET=...] [DATA=./bav-data] [PORT=8787] node bav-key-server.mjs
//
// Encryption format: docs/encryption-format.md (.boltenc v1, AES-256-GCM,
// per-track key, server encrypts on upload, contentHash = SHA-256 of the
// PLAINTEXT master). The chain decides everything: trackId, contentHash,
// mediaURI/sampleURI and entitlement are read from BoltedAudioValueRegistry
// using its real ABI — there is no `cid` field and no setContentCid; the
// artist registers the URIs this server returns via createTrack /
// updateTrackURIs. This server never sends a chain transaction.
//
// UPLOAD FLOW (artist, authenticated by fresh wallet signature):
//   A. Preferred, before registration: create a free on-chain profile, then
//      POST /upload {trackId: 0, plaintext, sample?}. The server encrypts,
//      stores/pins the ciphertext and returns {contentHash, mediaURI,
//      sampleURI}. The artist then calls createTrack(mediaType, contentHash,
//      description, imageURI, sampleURI, mediaURI, price) themselves.
//   B. Existing track: POST /upload {trackId: N, plaintext, sample?}. The
//      server checks tracks(N).artist == wallet and
//      SHA-256(plaintext) == tracks(N).contentHash, then returns the URIs
//      for the artist to record with updateTrackURIs if they differ.
//   Plaintext is never stored. Re-upload of the same master by the same
//   artist returns the existing record and does NOT rotate the key.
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
//   5. plaintext-hash binding: decrypting the stored ciphertext with the
//      stored key hashes (SHA-256) to the on-chain contentHash, and the
//      on-chain mediaURI is the URI this server issued for that content.
// Any failure = no key, no URL, one generic "unlock alignment failed".
// trackId always comes from the chain (fileTrack / getPlaybackData), never
// from the caller. The seed NEVER leaves the owner's device.
//
// POST /sample requires a fresh wallet signature, an on-chain profile, and
// sample entitlement: hasHeardSample(trackId, wallet) (or the track's
// artist), cross-checked with getSamplePlayback().unlocked. No event
// scanning. Samples uploaded through this server are encrypted with their
// own key, released only here; a sampleURI the artist registered elsewhere
// is returned as-is with key: null (public preview, artist's choice).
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
      header.readUInt16BE(6) !== BOLTENC_HEADER_LEN)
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
//                maxUploadBytes, pinFn })
export function createRoutes({
  bav, registry, dataDir = "./bav-data",
  pinataJwt, pinataGateway = "https://gateway.pinata.cloud",
  publicBaseUrl = "", sessionSecret, sessionTtlSeconds = 600,
  maxUploadBytes = 100e6, pinFn
}) {
  const seen = new Set(); // used nonces (use Redis if you run more than one server)
  // Env secret in production; per-boot random fallback means sessions die
  // on restart (safe) but cannot be verified across instances.
  const secret = sessionSecret || crypto.randomBytes(32).toString("hex");

  for (const d of ["keys", "media", "records"])
    fs.mkdirSync(path.join(dataDir, d), { recursive: true });

  const recordPath = (h) => path.join(dataDir, "records", `${h}.json`);
  const keyPath = (h, sample) => path.join(dataDir, "keys", sample ? `${h}.sample.key` : `${h}.key`);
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
    if (Math.abs(Date.now() - Number(ts)) > 60_000) throw new Error("stale request");
    if (seen.has(nonce)) throw new Error("replayed request");
    let signer;
    try { signer = ethers.verifyMessage(b.message, b.signature); }
    catch { throw new Error("bad signature"); }
    if (!eq(signer, b.wallet)) throw new Error("bad signature");
    seen.add(nonce);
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

  // Strongest feasible plaintext binding before key release: decrypt the
  // stored ciphertext with the stored key and hash the plaintext. If the
  // local ciphertext is gone (e.g. Pinata-only recovery), fall back to the
  // hash recorded at upload — still compared to the chain, never trusted
  // from the caller.
  function checkPlaintextBinding(contentHash, record, sample, expectedHash) {
    const keyB64 = fs.readFileSync(keyPath(contentHash, sample), "utf8").trim();
    const key = Buffer.from(keyB64, "base64");
    if (key.length !== 32) throw new Error("bad stored key");
    if (fs.existsSync(mediaPath(contentHash, sample))) {
      const plain = decryptBoltenc(fs.readFileSync(mediaPath(contentHash, sample)), key);
      if (!eq(sha256Hex(plain), expectedHash)) throw new Error("hash mismatch");
    } else if (!eq(sample ? record.sampleHash : record.contentHash, expectedHash)) {
      throw new Error("hash mismatch");
    }
    return keyB64;
  }

  return {
    // POST /upload — see flow A/B in the header. Body:
    // { wallet, trackId (0 = pre-registration), message, signature,
    //   plaintext: base64 master, sample?: base64 preview }
    // Returns { contentHash, mediaURI, sampleURI, sampleHash,
    //           alreadyStored, nextStep }
    async upload(b) {
      const trackId = b.trackId ?? 0;
      verify(b, "upload", trackId);
      if (typeof b.plaintext !== "string" || !b.plaintext)
        throw new Error("plaintext (base64 master) required");
      const plaintext = Buffer.from(b.plaintext, "base64");
      if (!plaintext.length) throw new Error("plaintext (base64 master) required");
      if (plaintext.length > maxUploadBytes)
        throw new Error(`file is over ${Math.floor(maxUploadBytes / 1e6)} MB (upload limit)`);
      const samplePlain = b.sample ? Buffer.from(b.sample, "base64") : null;
      if (samplePlain && samplePlain.length > maxUploadBytes)
        throw new Error(`sample is over ${Math.floor(maxUploadBytes / 1e6)} MB (upload limit)`);

      const profile = await bav.profiles(b.wallet);
      if (!profile.exists) throw new Error("no on-chain profile for this wallet");

      const contentHash = sha256Hex(plaintext); // SHA-256 of PLAINTEXT
      if (Number(trackId) !== 0) {
        const t = await bav.tracks(trackId);
        if (!t.exists || !eq(t.artist, b.wallet)) throw new Error("not this track's artist");
        if (!eq(t.contentHash, contentHash))
          throw new Error("plaintext does not match on-chain contentHash");
      }

      let record = readRecord(contentHash);
      if (record && !eq(record.artist, b.wallet))
        throw new Error("upload rejected"); // same master, different artist: no key oracle
      const alreadyStored = !!record;

      if (!record) {
        const key = crypto.randomBytes(32); // per-track AES-256 key
        const cipher = encryptBoltenc(plaintext, key);
        writePrivate(mediaPath(contentHash, false), cipher);
        writePrivate(keyPath(contentHash, false), key.toString("base64"));
        record = {
          contentHash, artist: String(b.wallet).toLowerCase(),
          mediaURI: await issueUri(cipher, contentHash, false),
          sampleURI: null, sampleHash: null,
          createdAt: new Date().toISOString()
        };
      }
      if (samplePlain) {
        const sampleHash = sha256Hex(samplePlain);
        if (!eq(record.sampleHash ?? "", sampleHash)) {
          // New/changed preview: fresh sample key + ciphertext; the artist
          // records the new sampleURI via updateTrackURIs.
          const sKey = crypto.randomBytes(32);
          const sCipher = encryptBoltenc(samplePlain, sKey);
          writePrivate(mediaPath(contentHash, true), sCipher);
          writePrivate(keyPath(contentHash, true), sKey.toString("base64"));
          record.sampleURI = await issueUri(sCipher, contentHash, true);
          record.sampleHash = sampleHash;
        }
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
      // (5) plaintext-hash + URI binding: the stored ciphertext must
      // decrypt to the on-chain contentHash, and the registered mediaURI
      // must be the ciphertext this server issued (artist URI swap fails).
      const contentHash = String(data.contentHash).toLowerCase();
      const record = readRecord(contentHash);
      if (!record || !eq(record.contentHash, contentHash)) fail();
      if (!uriMatchesIssued(data.mediaURI, record.mediaURI)) fail();
      let key;
      try { key = checkPlaintextBinding(contentHash, record, false, contentHash); }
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
      if (record?.sampleURI) {
        // Server-encrypted sample: registered sampleURI must be the issued
        // ciphertext, and it must decrypt to the recorded sample hash.
        if (!uriMatchesIssued(playback.sampleURI, record.sampleURI)) fail();
        try { key = checkPlaintextBinding(contentHash, record, true, record.sampleHash); }
        catch { fail(); }
      }
      return { json: {
        key, // null = artist-hosted plain sampleURI (public preview)
        url: resolveUri(playback.sampleURI, pinataGateway),
        sampleURI: playback.sampleURI,
        trackId: Number(b.trackId),
        mediaType: Number(playback.mediaType),
        contentHash,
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
    maxUploadBytes: Number(MAX_UPLOAD_BYTES)
  });

  http.createServer(async (req, res) => {
    const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "Content-Type" };
    const end = (code, body, type = "text/plain") => { res.writeHead(code, { ...cors, "Content-Type": type }); res.end(body); };
    try {
      if (req.method === "OPTIONS") return end(204, "");
      const url = new URL(req.url, "http://localhost");
      if (req.method === "GET" && url.pathname.startsWith("/media/")) {
        const out = routes.media(decodeURIComponent(url.pathname.slice("/media/".length)));
        return end(200, out.raw, out.type);
      }
      const name = url.pathname.slice(1);
      if (req.method !== "POST" || !routes[name] || name === "media") return end(404, "not found");
      let size = 0; const chunks = [];
      for await (const c of req) { if ((size += c.length) > 300e6) return end(413, "too large"); chunks.push(c); }
      const out = await routes[name](JSON.parse(Buffer.concat(chunks)));
      out.json ? end(200, JSON.stringify(out.json), "application/json") : end(200, out.raw, out.type);
    } catch (e) { end(400, e.reason || e.message); }
  }).listen(PORT, () => console.log("BAV key server on :" + PORT));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
