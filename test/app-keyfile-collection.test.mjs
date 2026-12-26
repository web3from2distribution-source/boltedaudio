import assert from 'node:assert/strict';
import fs from 'node:fs';
import { ethers } from 'ethers';
const html = fs.readFileSync(new URL('../app/index.html', import.meta.url), 'utf8');
for (const needle of [
  'id="keyFileCollection"', 'Last NFT lock used:', 'Whole collection in this one file',
  'keyFileMeta = { name: file.name, size: file.size', 'formatBytes(keyFileMeta.size)',
  'markLastLock(tokenId, data.trackId, "played/unlocked")',
  'Exact blocker: approve the background anchor signature',
  'version: 3, epoch:', 'duplicate WOTS lines',
  // Loophole-scan High: full-coverage mandatory checksum + verify-or-reject.
  'bolt-key-file-v4|', 'Legacy verify-or-reject', 'verifyKeyFileLines(keyFile);',
  'does not derive from the file\'s seed',
]) assert.ok(html.includes(needle), `missing ${needle}`);
// Extract WOTS + key-file helpers and exercise them with real ethers:
// lines below are genuinely derived/signed, so tamper cases prove the
// load-time verification, not just string shapes.
const start = html.indexOf('const WOTS_CHAINS');
const end = html.indexOf('function keyFileStatus', start);
assert.ok(start > 0 && end > start, 'key-file helpers extractable');
const src = html.slice(start, end);
const ctx = {
  SCAN_LIMIT: 1000, POLYGON_CHAIN_ID: 137,
  CONTRACT_ADDRESS: '0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd',
  ethers, $: () => null, esc: (x) => String(x),
};
const fn = new Function(...Object.keys(ctx),
  `${src}; return {formatBytes, normalizeKeyFile, keyFileChecksum, keyFileMac, legacyKeyFileChecksum, verifyKeyFileLines, tokenPatternPkHash, tokenPatternSign, unlockChallenge};`);
const { formatBytes, normalizeKeyFile, keyFileChecksum, keyFileMac, legacyKeyFileChecksum,
  verifyKeyFileLines, tokenPatternPkHash, tokenPatternSign, unlockChallenge } =
  fn(...Object.values(ctx));
assert.equal(formatBytes(512), '512 B');
assert.equal(formatBytes(1536), '1.5 KB');
const wallet = '0x' + '1'.repeat(40);
const seed = '0x' + 'c'.repeat(64);
const line = (tokenId) => {
  const challenge = unlockChallenge(wallet, tokenId, 4);
  return { tokenId, trackId: 4, pkHash: tokenPatternPkHash(seed, tokenId, 4),
    challenge, signature: tokenPatternSign(seed, tokenId, 4, challenge),
    wrappedTrackKey: null, issuedAt: '2026-12-25T00:00:00.000Z' };
};
const legacy = () => ({ format: 'bolt-key-file', wallet, seed, chainId: 137,
  registry: ctx.CONTRACT_ADDRESS, lines: [line(9), line(3)],
  lastLock: { tokenId: 9, trackId: 4, action: 'played/unlocked', at: 'x' } });

// Legacy file, no checksum: accepted ONLY because every line proves
// itself against the seed; upgraded to v4 in memory.
const file = normalizeKeyFile(legacy());
assert.deepEqual(file.lines.map(l => l.tokenId), [3, 9]);
assert.equal(file.version, 3); assert.equal(file.lineCount, 2);
assert.equal(file.epoch, 1); assert.equal(file.checksumVersion, 4);
assert.match(file.checksum, /^0x[0-9a-f]{64}$/);
assert.equal(keyFileChecksum(file), file.checksum);
// 30A MAC: legacy import gains a MAC over the canonical body, keyed by
// the seed-derived key; reloading the printing verifies it.
assert.match(file.mac, /^0x[0-9a-f]{64}$/);
assert.equal(keyFileMac(file), file.mac);
// Reloading the upgraded printing verifies the v4 checksum.
assert.equal(normalizeKeyFile(structuredClone(file)).checksum, file.checksum);
// Legacy file carrying a correct v3 checksum: same verify-or-reject path.
const legacyChecked = legacy();
legacyChecked.checksum = legacyKeyFileChecksum(legacyChecked);
assert.equal(normalizeKeyFile(legacyChecked).checksumVersion, 4);
// Legacy lines omitting challenge: proven against the bound challenge, filled.
const noChallenge = legacy();
for (const l of noChallenge.lines) delete l.challenge;
assert.ok(normalizeKeyFile(noChallenge).lines.every(l => /^0x[0-9a-f]{64}$/.test(l.challenge)));

// Tamper cases the old optional/partial checksum let through:
const tamperedSeed = legacy(); tamperedSeed.seed = '0x' + 'd'.repeat(64);
assert.throws(() => normalizeKeyFile(tamperedSeed), /does not derive from the file's seed/,
  'edited seed rejected on legacy load');
const tamperedSig = legacy();
tamperedSig.lines[0].signature = '0x' + 'b'.repeat(4288);
assert.throws(() => normalizeKeyFile(tamperedSig), /signature does not prove/,
  'edited signature rejected');
const tamperedChallenge = legacy();
tamperedChallenge.lines[0].challenge = '0x' + 'e'.repeat(64);
assert.throws(() => normalizeKeyFile(tamperedChallenge), /not bound to this wallet/,
  'edited challenge rejected');
const tamperedV4 = structuredClone(file); tamperedV4.seed = '0x' + 'd'.repeat(64);
assert.throws(() => normalizeKeyFile(tamperedV4), /checksum mismatch/,
  'v4 checksum covers the seed');
const tamperedMac = structuredClone(file); tamperedMac.mac = '0x' + 'f'.repeat(64);
assert.throws(() => normalizeKeyFile(tamperedMac), /MAC mismatch/,
  'present MAC is verified on import, mismatch rejects');
const legacyBadMac = legacy(); legacyBadMac.mac = '0x' + 'f'.repeat(64);
assert.throws(() => normalizeKeyFile(legacyBadMac), /MAC mismatch/,
  'legacy file carrying a MAC is verified too');
const noMacV4 = structuredClone(file); delete noMacV4.mac;
assert.equal(normalizeKeyFile(noMacV4).mac, file.mac,
  'pre-MAC v4 printing still imports and gains the MAC');
const missingV4Checksum = structuredClone(file); delete missingV4Checksum.checksum;
assert.throws(() => normalizeKeyFile(missingV4Checksum), /checksum mismatch/,
  'v4 checksum is mandatory, not optional');
const emptyLegacy = legacy(); emptyLegacy.lines = [];
assert.throws(() => normalizeKeyFile(emptyLegacy), /seed cannot be verified/,
  'legacy empty file refused: seed unprovable');
// Sync-time re-verification catches an in-memory seed swap too.
const swapped = structuredClone(file); swapped.seed = '0x' + 'd'.repeat(64);
assert.throws(() => verifyKeyFileLines(swapped), /does not derive/);

// Reprint mode: legitimate in-memory mutation (new line) re-verifies
// lines and recomputes the checksum instead of comparing the stale one.
const reprinted = structuredClone(file);
reprinted.lines.push(line(12));
reprinted.updatedAt = '2026-12-26T00:00:00.000Z';
normalizeKeyFile(reprinted, { reprint: true });
assert.equal(reprinted.mac, keyFileMac(reprinted), 'reprint recomputes MAC');
assert.equal(normalizeKeyFile(structuredClone(reprinted)).lineCount, 3);

assert.throws(() => normalizeKeyFile({ ...legacy(), lines: [line(3), line(3)] }), /duplicate/);
assert.throws(() => normalizeKeyFile({ ...legacy(), chainId: 1 }), /chain/);
assert.throws(() => normalizeKeyFile({ ...legacy(), lines: [{ ...line(3), signature: '0x1234' }] }), /damaged/);
assert.throws(() => normalizeKeyFile({ ...structuredClone(file), checksum: '0x' + 'f'.repeat(64) }), /checksum mismatch/);
assert.throws(() => normalizeKeyFile({ ...legacy(), epoch: 0 }), /epoch/);
for (const needle of ['pending-key — background sync anchors on entry/play','Epoch ','per-token alignment only'.toLowerCase()])
  assert.ok(html.toLowerCase().includes(needle.toLowerCase()), `missing ${needle}`);
// 30A passphrase requirement: blank/short/unconfirmed refuse, matching
// 12+ passes; download path always encrypts (static, exact source).
{
  const start = html.indexOf('/* ---- key-file passphrase requirement (30A) ---- */');
  const end = html.indexOf('/* ---- end key-file passphrase requirement ---- */', start);
  assert.ok(start > 0 && end > start, 'passphrase requirement extractable');
  const fields = { keyFilePassphrase: { value: '' }, keyFilePassphraseConfirm: { value: '' } };
  const { requireKeyFilePassphrase, KEY_FILE_MIN_PASSPHRASE } =
    new Function('$', html.slice(start, end) +
      '; return { requireKeyFilePassphrase, KEY_FILE_MIN_PASSPHRASE };')((id) => fields[id] || null);
  assert.equal(KEY_FILE_MIN_PASSPHRASE, 12);
  assert.throws(() => requireKeyFilePassphrase(), /passphrase is required/);
  fields.keyFilePassphrase.value = 'short';
  fields.keyFilePassphraseConfirm.value = 'short';
  assert.throws(() => requireKeyFilePassphrase(), /too short/);
  fields.keyFilePassphrase.value = 'correct horse battery';
  fields.keyFilePassphraseConfirm.value = 'correct horse batterx';
  assert.throws(() => requireKeyFilePassphrase(), /confirmation does not match/);
  fields.keyFilePassphraseConfirm.value = 'correct horse battery';
  assert.equal(requireKeyFilePassphrase(), 'correct horse battery');
  for (const needle of [
    'const passphrase = requireKeyFilePassphrase();',
    'const payload = await encryptKeyFileJson(jsonText, passphrase);',
    'a.download = "bolted-key-file.encrypted.json";',
    'id="keyFilePassphraseConfirm"',
  ]) assert.ok(html.includes(needle), `missing ${needle}`);
  assert.ok(!html.includes('passphrase ? await encryptKeyFileJson'),
    'no plain-download branch remains');
}
console.log('app-keyfile-collection: assertions passed');
