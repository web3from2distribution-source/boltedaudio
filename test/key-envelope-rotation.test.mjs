// Ruling 18A per-artist envelope rotation tests.
// Run: node test/key-envelope-rotation.test.mjs
// Covers Worker + Node parity: v3 keyring parsing, deterministic
// per-artist derivation, v3 wrap/unwrap, wrong-artist refusal,
// rotation (old keyId still opens, rewrap lands on the active keyId),
// legacy v2 wraps still opening, and GET /server-key shapes.
import assert from "node:assert";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { ethers } from "ethers";
import * as W from "../cloudflare/worker.mjs";
import * as N from "../bav-key-server.mjs";

let passed = 0;
const ok = (name, cond) => { assert(cond, name); passed++; console.log("ok -", name); };
const eqBytes = (a, b) => Buffer.from(a).equals(Buffer.from(b));

const artistWallet = ethers.Wallet.createRandom();
const artist = artistWallet.address.toLowerCase();
const otherArtist = "0x" + "bb".repeat(20);
const masterHash = N.sha256Hex(Buffer.from("PLAINTEXT MASTER"));
const sampleHash = N.sha256Hex(Buffer.from("PLAINTEXT SAMPLE"));
const trackKey = crypto.randomBytes(32);

// Two master generations: the pre-rotation legacy secret (kept under
// keyId "legacy-v2") and the new active generation "k2".
const legacyKp = N.generateServerKeypair();
const activeKp = N.generateServerKeypair();
const legacyObj = JSON.parse(N.serializeServerKeypair(legacyKp));
const activeObj = JSON.parse(N.serializeServerKeypair(activeKp));
const ringJson = JSON.stringify({
  version: 3, algorithm: N.WRAP_ALGORITHM, activeKeyId: "k2",
  keys: { "legacy-v2": legacyObj, k2: activeObj }
});
const wRing = W.parseServerKeyring(ringJson);
const nRing = N.parseServerKeyring(ringJson);

// --- keyring parsing: legacy v2, v3, fail-closed on bad rings ---
{
  const legacyOnly = W.parseServerKeyring(N.serializeServerKeypair(legacyKp));
  ok("legacy v2 JSON parses as one-key ring under legacy-v2",
    legacyOnly.activeKeyId === "legacy-v2" && legacyOnly.legacy === true &&
    Object.keys(legacyOnly.keys).length === 1);
  ok("v3 keyring parses with active k2 + retained legacy-v2",
    wRing.activeKeyId === "k2" && wRing.legacy === false &&
    Object.keys(wRing.keys).sort().join(",") === "k2,legacy-v2");
  const bad = [
    ["not json", /not valid JSON/],
    [JSON.stringify({ version: 3, algorithm: N.WRAP_ALGORITHM,
      activeKeyId: "nope", keys: { k2: activeObj } }), /activeKeyId is not in keys/],
    [JSON.stringify({ version: 3, algorithm: N.WRAP_ALGORITHM,
      activeKeyId: "k2", keys: {} }), /1\.\.32 keys/],
    [JSON.stringify({ version: 3, algorithm: "RSA",
      activeKeyId: "k2", keys: { k2: activeObj } }), /not a v3/],
    [JSON.stringify({ version: 3, algorithm: N.WRAP_ALGORITHM,
      activeKeyId: "bad|id", keys: { "bad|id": activeObj } }), /bad server keyId/],
    [JSON.stringify({ version: 3, algorithm: N.WRAP_ALGORITHM,
      activeKeyId: "k2", keys: { k2: { version: 2, algorithm: N.WRAP_ALGORITHM,
        mlkemSecretKey: "AA==", x25519SecretKey: "AA==" } } }), /wrong length/],
    [JSON.stringify({ version: 3, algorithm: N.WRAP_ALGORITHM,
      activeKeyId: "k2",
      keys: Object.fromEntries(Array.from({ length: 33 },
        (_, i) => [`k${i}`, activeObj])) }), /1\.\.32 keys/]
  ];
  for (const [json, pattern] of bad) {
    assert.throws(() => W.parseServerKeyring(json), pattern);
    assert.throws(() => N.parseServerKeyring(json), pattern);
  }
  ok("bad keyrings fail closed in Worker and Node", true);
}

// --- per-artist derivation: deterministic, distinct, parity ---
{
  const a1 = W.deriveArtistKeypair(wRing, artist);
  const a2 = W.deriveArtistKeypair(wRing, artistWallet.address); // checksummed
  const other = W.deriveArtistKeypair(wRing, otherArtist);
  const oldGen = W.deriveArtistKeypair(wRing, artist, "legacy-v2");
  const nodeA = N.deriveArtistKeypair(nRing, artist);
  ok("per-artist keypair is deterministic + artist case-insensitive",
    eqBytes(a1.publicKey, a2.publicKey) && a1.artist === artist &&
    a1.keyId === "k2" && a1.publicKey.length === 1216);
  ok("per-artist keys differ across artists", !eqBytes(a1.publicKey, other.publicKey));
  ok("per-artist keys differ across keyIds (generations)",
    !eqBytes(a1.publicKey, oldGen.publicKey));
  ok("Worker and Node derive the identical artist keypair",
    eqBytes(a1.publicKey, nodeA.publicKey) &&
    a1.fingerprint === nodeA.fingerprint &&
    eqBytes(a1.mlkemSecretKey, nodeA.mlkemSecretKey));
  ok("legacy-v2 derivation survives migration into the ring unchanged",
    eqBytes(oldGen.publicKey,
      W.deriveArtistKeypair(W.parseServerKeyring(
        N.serializeServerKeypair(legacyKp)), artist).publicKey));
  assert.throws(() => W.deriveArtistKeypair(wRing, "not-an-address"),
    /bad artist/);
  assert.throws(() => N.deriveArtistKeypair(nRing, artist, "missing"),
    /unknown server keyId/);
  ok("bad artist / unknown keyId fail closed", true);
}

// --- v3 wrap label + round-trip, wrong artist/role/hash refuse ---
{
  ok("v3 label is exactly BAV-KEY-WRAP-v3|<keyId>|<artist>|<hash>|<role>",
    Buffer.from(W.keyWrapLabelV3("k2", artistWallet.address, masterHash, false))
      .toString() === `BAV-KEY-WRAP-v3|k2|${artist}|${masterHash}|master` &&
    N.keyWrapLabelV3("k2", artist, masterHash, true).toString() ===
      `BAV-KEY-WRAP-v3|k2|${artist}|${masterHash}|sample`);

  const kp = W.deriveArtistKeypair(wRing, artist);
  const wrapped = await W.wrapTrackKeyV3(kp.publicKey, trackKey,
    "k2", artist, masterHash, false);
  ok("v3 wrap is byte 3, same envelope length",
    wrapped[0] === 3 && wrapped.length === W.WRAPPED_KEY_BYTES);
  ok("v3 wrap unwraps via unwrapTrackKeyAny (Worker)",
    eqBytes(await W.unwrapTrackKeyAny(wRing, wrapped, artist, masterHash, false),
      trackKey));
  ok("Worker v3 wrap unwraps in Node (parity)",
    N.unwrapTrackKeyAny(nRing, Buffer.from(wrapped), artist, masterHash, false)
      .equals(trackKey));
  const nodeWrapped = N.wrapTrackKeyV3(
    N.deriveArtistKeypair(nRing, artist).publicKey, trackKey,
    "k2", artist, masterHash, true);
  ok("Node v3 sample wrap unwraps in Worker (parity)",
    eqBytes(await W.unwrapTrackKeyAny(wRing, nodeWrapped, artist, masterHash, true),
      trackKey));

  await assert.rejects(
    W.unwrapTrackKeyAny(wRing, wrapped, otherArtist, masterHash, false),
    /bad wrap/);
  assert.throws(
    () => N.unwrapTrackKeyAny(nRing, Buffer.from(wrapped), otherArtist,
      masterHash, false), /bad wrap/);
  ok("wrong artist cannot open a v3 wrap", true);
  await assert.rejects(
    W.unwrapTrackKeyAny(wRing, wrapped, artist, masterHash, true), /bad wrap/);
  await assert.rejects(
    W.unwrapTrackKeyAny(wRing, wrapped, artist, sampleHash, false), /bad wrap/);
  await assert.rejects(
    W.unwrapTrackKeyAny(wRing, wrapped, "0x1234", masterHash, false),
    /bad artist/);
  ok("wrong role / hash / malformed artist refuse", true);
}

// --- rotation: old keyId wrap still opens; rewrap lands on active ---
{
  const oldKp = N.deriveArtistKeypair(nRing, artist, "legacy-v2");
  const oldWrap = N.wrapTrackKeyV3(oldKp.publicKey, trackKey,
    "legacy-v2", artist, masterHash, false);
  ok("pre-rotation (legacy-v2) v3 wrap still opens after rotation",
    eqBytes(await W.unwrapTrackKeyAny(wRing, oldWrap, artist, masterHash, false),
      trackKey));

  const rewrapped = await W.rewrapTrackKey(wRing, oldWrap, artist, masterHash, false);
  ok("rewrapTrackKey output opens under the full ring",
    N.unwrapTrackKeyAny(nRing, Buffer.from(rewrapped), artist, masterHash, false)
      .equals(trackKey));
  const activeOnly = N.parseServerKeyring(JSON.stringify({
    version: 3, algorithm: N.WRAP_ALGORITHM, activeKeyId: "k2",
    keys: { k2: activeObj } }));
  const oldOnly = N.parseServerKeyring(JSON.stringify({
    version: 3, algorithm: N.WRAP_ALGORITHM, activeKeyId: "legacy-v2",
    keys: { "legacy-v2": legacyObj } }));
  ok("rewrapped key opens under active-only ring (migration complete)",
    N.unwrapTrackKeyAny(activeOnly, Buffer.from(rewrapped), artist,
      masterHash, false).equals(trackKey));
  assert.throws(() => N.unwrapTrackKeyAny(oldOnly, Buffer.from(rewrapped),
    artist, masterHash, false), /bad wrap/);
  ok("rewrapped key no longer needs the old generation", true);
  const nodeRewrapped = N.rewrapTrackKey(nRing, oldWrap, artist, masterHash, false);
  ok("Node rewrapTrackKey parity: opens in Worker under active generation",
    eqBytes(await W.unwrapTrackKeyAny(wRing, nodeRewrapped, artist,
      masterHash, false), trackKey));
}

// --- legacy v2 wraps still open, and rewrap migrates them to v3 ---
{
  const legacyWrap = N.wrapTrackKey(legacyKp.publicKey, trackKey, masterHash, false);
  ok("legacy v2 master wrap still unwraps via unwrapTrackKeyAny",
    eqBytes(await W.unwrapTrackKeyAny(wRing, legacyWrap, artist, masterHash, false),
      trackKey));
  ok("legacy v2 wrap still unwraps via the old unwrapTrackKey",
    N.unwrapTrackKey(legacyKp, legacyWrap, masterHash, false).equals(trackKey) &&
    eqBytes(await W.unwrapTrackKey(W.parseServerKeypair(
      N.serializeServerKeypair(legacyKp)), legacyWrap, masterHash, false), trackKey));
  const migrated = N.rewrapTrackKey(nRing, legacyWrap, artist, masterHash, false);
  ok("legacy v2 wrap rewraps to a byte-3 v3 wrap under the active keyId",
    migrated[0] === 3 &&
    eqBytes(await W.unwrapTrackKeyAny(wRing, migrated, artist, masterHash, false),
      trackKey));
  await assert.rejects(
    W.unwrapTrackKeyAny(wRing, legacyWrap, artist, masterHash, true), /bad wrap/);
  ok("legacy wrap role binding still enforced", true);
}

// --- GET /server-key shapes (Worker routes + Node routes) ---
{
  const wRoutes = W.createRoutes({
    bav: {}, registry: "0x" + "11".repeat(20), db: {}, media: {},
    sessionSecret: "test", serverKeyJson: ringJson
  });
  const legacy = wRoutes.serverKey().json;
  ok("Worker /server-key without artist = active master, labelled v2",
    legacy.wrapLabelVersion === 2 && legacy.keyId === "k2" &&
    legacy.perArtist === false &&
    Buffer.from(legacy.publicKey, "base64").equals(activeKp.publicKey) &&
    legacy.fingerprint === N.sha256Hex(activeKp.publicKey));
  const perArtist = wRoutes.serverKey(artistWallet.address).json;
  ok("Worker /server-key?artist= = per-artist v3 envelope key",
    perArtist.wrapLabelVersion === 3 && perArtist.keyId === "k2" &&
    perArtist.artist === artist && perArtist.perArtist === true &&
    eqBytes(Buffer.from(perArtist.publicKey, "base64"),
      W.deriveArtistKeypair(wRing, artist).publicKey) &&
    perArtist.fingerprint ===
      N.sha256Hex(Buffer.from(perArtist.publicKey, "base64")));
  assert.throws(() => wRoutes.serverKey("0x1234"), /bad artist/);
  assert.throws(() => wRoutes.serverKey(""), /bad artist/);
  ok("Worker /server-key malformed artist fails closed (no fallback)", true);

  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), "bav-18a-"));
  const nRoutes = N.createRoutes({
    bav: { profiles: async () => ({ exists: true }) },
    registry: "0x" + "11".repeat(20), dataDir,
    sessionSecret: "test", serverKeyJson: ringJson,
    pinFn: async () => "bafyTEST18A"
  });
  const nPerArtist = nRoutes.serverKey(artist).json;
  ok("Node /server-key?artist= matches Worker per-artist key",
    nPerArtist.publicKey === perArtist.publicKey &&
    nPerArtist.fingerprint === perArtist.fingerprint &&
    nPerArtist.keyId === "k2" && nPerArtist.wrapLabelVersion === 3);
  ok("Node /server-key without artist = active master, labelled v2",
    nRoutes.serverKey().json.publicKey === legacy.publicKey &&
    nRoutes.serverKey().json.wrapLabelVersion === 2);
  assert.throws(() => nRoutes.serverKey("nope"), /bad artist/);
  ok("Node /server-key malformed artist fails closed", true);

  // Node upload path accepts v3 wraps bound to the uploading artist
  // (master + sample), and refuses a wrap bound to another artist.
  const plain = Buffer.from("PLAINTEXT MASTER AUDIO ".repeat(32));
  const plainHash = N.sha256Hex(plain);
  const samplePlain = Buffer.from("PLAINTEXT SAMPLE ".repeat(8));
  const samplePlainHash = N.sha256Hex(samplePlain);
  const part = (bytes, labelHash, role, wrapArtist) => {
    const key = crypto.randomBytes(32);
    const cipher = N.encryptBoltenc(bytes, key);
    const info = nRoutes.serverKey(wrapArtist).json;
    return {
      ciphertext: cipher.toString("base64"),
      wrappedKey: N.wrapTrackKeyV3(Buffer.from(info.publicKey, "base64"),
        key, info.keyId, wrapArtist, labelHash, role === "sample")
        .toString("base64"),
      keyHash: N.sha256Hex(key), ciphertextHash: N.sha256Hex(cipher)
    };
  };
  let nonce = 0;
  const signedUpload = async (extra) => {
    // Ruling 26A EIP-712 body (registry is the nRoutes registry).
    const body = { wallet: artistWallet.address, trackId: 0, ...extra };
    const typed = { action: "uploadCommit", id: "0",
      payloadHash: N.canonicalPayloadHash(body), timestamp: Date.now(),
      nonce: `nonce-18a-${String(++nonce).padStart(4, "0")}` };
    const td = N.bavActionTypedData({
      registry: "0x" + "11".repeat(20),
      wallet: artistWallet.address, ...typed });
    return { ...body, typed,
      signature: await artistWallet.signTypedData(
        td.domain, td.types, td.message) };
  };
  await assert.rejects(
    nRoutes.upload(await signedUpload({
      contentHash: plainHash,
      ...part(plain, plainHash, "master", otherArtist)
    })), /does not unwrap/);
  ok("Node upload refuses a v3 wrap bound to another artist", true);
  const up = await nRoutes.upload(await signedUpload({
    contentHash: plainHash,
    ...part(plain, plainHash, "master", artist),
    sample: { sampleHash: samplePlainHash,
      ...part(samplePlain, plainHash, "sample", artist) }
  }));
  ok("Node upload accepts artist-bound v3 master + sample wraps",
    up.json.contentHash === plainHash && !!up.json.mediaURI);
  const stored = Buffer.from(fs.readFileSync(
    path.join(dataDir, "keys", `${plainHash}.wrapped.key`), "utf8"), "base64");
  ok("stored wrap is byte-3 v3 and opens for the record artist",
    stored[0] === 3 &&
    N.unwrapTrackKeyAny(nRing, stored, artist, plainHash, false).length === 32);
  fs.rmSync(dataDir, { recursive: true, force: true });
}

console.log(`\n${passed} passed`);
