import assert from 'node:assert/strict';
import fs from 'node:fs';
const html = fs.readFileSync(new URL('../app/index.html', import.meta.url), 'utf8');
for (const needle of [
  'id="keyFileCollection"', 'Last NFT lock used:', 'Whole collection in this one file',
  'keyFileMeta = { name: file.name, size: file.size', 'formatBytes(keyFileMeta.size)',
  'markLastLock(tokenId, data.trackId, "played/unlocked")',
  'Exact blocker: approve the background anchor signature',
  'version: 3, epoch:', 'duplicate WOTS lines',
]) assert.ok(html.includes(needle), `missing ${needle}`);
// Extract and exercise pure helpers with minimal stubs.
const start = html.indexOf('function formatBytes');
const end = html.indexOf('function keyFileStatus', start);
const src = html.slice(start, end);
const ctx = {
  SCAN_LIMIT: 1000, POLYGON_CHAIN_ID: 137,
  CONTRACT_ADDRESS: '0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd',
  ethers: { isAddress: (a) => /^0x[0-9a-fA-F]{40}$/.test(a), toUtf8Bytes: (x) => x, keccak256: (x) => '0x' + [...String(x)].reduce((h,c)=>(h*31+c.charCodeAt(0))>>>0,7).toString(16).padStart(64,'0') },
  keyFile: null, keyFileAlignmentCache: null,
  $: () => null, esc: (x) => String(x),
};
const fn = new Function(...Object.keys(ctx), `${src}; return {formatBytes, normalizeKeyFile, keyFileChecksum};`);
const { formatBytes, normalizeKeyFile, keyFileChecksum } = fn(...Object.values(ctx));
assert.equal(formatBytes(512), '512 B');
assert.equal(formatBytes(1536), '1.5 KB');
const line = (tokenId) => ({ tokenId, trackId: 4, pkHash: '0x' + 'a'.repeat(64),
  signature: '0x' + 'b'.repeat(4288) });
const file = normalizeKeyFile({ format: 'bolt-key-file', wallet: '0x' + '1'.repeat(40),
  seed: '0x' + 'c'.repeat(64), chainId: 137, registry: ctx.CONTRACT_ADDRESS,
  lines: [line(9), line(3)], lastLock: { tokenId: 9, trackId: 4, action: 'played/unlocked', at: 'x' } });
assert.deepEqual(file.lines.map(l => l.tokenId), [3, 9]);
assert.equal(file.version, 3); assert.equal(file.lineCount, 2);
assert.throws(() => normalizeKeyFile({ ...file, lines: [line(3), line(3)] }), /duplicate/);
assert.throws(() => normalizeKeyFile({ ...file, chainId: 1 }), /chain/);
assert.throws(() => normalizeKeyFile({ ...file, lines: [{ ...line(3), signature: '0x1234' }] }), /damaged/);
assert.equal(file.epoch, 1); assert.match(file.checksum, /^0x[0-9a-f]{64}$/);
assert.equal(keyFileChecksum(file), file.checksum);
assert.throws(() => normalizeKeyFile({ ...file, checksum: '0x' + 'f'.repeat(64) }), /checksum mismatch/);
assert.throws(() => normalizeKeyFile({ ...file, epoch: 0 }), /epoch/);
for (const needle of ['pending-key — background sync anchors on entry/play','Epoch ','per-token alignment only'.toLowerCase()])
  assert.ok(html.toLowerCase().includes(needle.toLowerCase()), `missing ${needle}`);
console.log('app-keyfile-collection: 17 assertions passed');
