// Ruling 17A (self-hosted SRI/CSP vendor) + 18A app side (per-artist
// wrapping key request + v3 wrap label). Static checks over
// app/index.html + app/vendor/**, plus functional checks: the vendored
// noble closure actually loads and wraps/unwraps under the exact v3 and
// legacy v2 labels, and fetchServerWrapKey validates artist/keyId.
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { register } from 'node:module';
import { fileURLToPath } from 'node:url';

let passed = 0;
const ok = (name, cond) => { assert.ok(cond, name); passed++; };
const eq = (name, a, b) => { assert.equal(a, b, name); passed++; };

const appDir = fileURLToPath(new URL('../app/', import.meta.url));
const vendorDir = path.join(appDir, 'vendor');
const html = fs.readFileSync(path.join(appDir, 'index.html'), 'utf8');

// ---------- 17A: no remote / CDN scripts ----------
ok('no jsdelivr anywhere in app', !/jsdelivr/i.test(html));
ok('no cdn host anywhere in app', !/cdn\./i.test(html));
const scriptSrcs = [...html.matchAll(/<script[^>]*\ssrc="([^"]+)"/g)].map((m) => m[1]);
ok('at least one external script (ethers)', scriptSrcs.length >= 1);
for (const src of scriptSrcs) {
  ok(`script src is local vendor path: ${src}`,
    src.startsWith('vendor/') && !/^(https?:)?\/\//.test(src));
  ok(`script src exists: ${src}`, fs.existsSync(path.join(appDir, src)));
}
const dynImports = [...html.matchAll(/\bimport\("([^"]+)"\)/g)].map((m) => m[1]);
eq('three noble + one local policy dynamic imports', dynImports.length, 4);
for (const spec of dynImports) {
  ok(`dynamic import is local path: ${spec}`, spec.startsWith('./vendor/') || spec === './bav-policy.mjs');
  ok(`dynamic import target exists: ${spec}`,
    fs.existsSync(path.join(appDir, spec.slice(2))));
}
ok('noble entry points are the pinned modules',
  dynImports.includes('./vendor/@noble/post-quantum/ml-kem.js') &&
  dynImports.includes('./vendor/@noble/curves/ed25519.js') &&
  dynImports.includes('./vendor/@noble/hashes/sha2.js'));

// ---------- 17A: CSP ----------
const csp = html.match(/<meta http-equiv="Content-Security-Policy" content="([^"]+)">/)?.[1];
ok('CSP meta present', !!csp);
const directives = Object.fromEntries(csp.split(';').map((d) => {
  const [name, ...rest] = d.trim().split(/\s+/);
  return [name, rest.join(' ')];
}));
// 'unsafe-inline' remains only for the single inline app script/style
// and cover onerror; no remote script origin is allowed.
eq("script-src is 'self' + 'unsafe-inline' only",
  directives['script-src'], "'self' 'unsafe-inline'");
ok('no http(s) origin in script-src', !/https?:/.test(directives['script-src']));
eq('object-src none', directives['object-src'], "'none'");
eq('base-uri none', directives['base-uri'], "'none'");

// ---------- 17A: ethers SRI matches vendored file ----------
const ethersTag = html.match(/<script src="(vendor\/ethers-6\.13\.4\/ethers\.umd\.min\.js)" integrity="(sha384-[^"]+)"/);
ok('ethers script is vendored 6.13.4 with SRI', !!ethersTag);
const ethersBytes = fs.readFileSync(path.join(appDir, ethersTag[1]));
const sri = 'sha384-' + crypto.createHash('sha384').update(ethersBytes).digest('base64');
eq('SRI sha384 matches vendored ethers bytes', ethersTag[2], sri);

// ---------- 17A: importmap ----------
const importmapRaw = html.match(/<script type="importmap">([\s\S]*?)<\/script>/)?.[1];
ok('importmap present', !!importmapRaw);
const importmap = JSON.parse(importmapRaw).imports;
ok('importmap has entries', Object.keys(importmap).length >= 1);
for (const [spec, target] of Object.entries(importmap)) {
  ok(`importmap key is @noble bare specifier: ${spec}`, spec.startsWith('@noble/'));
  ok(`importmap target is local: ${target}`, target.startsWith('./vendor/'));
  ok(`importmap target exists: ${target}`,
    fs.existsSync(path.join(appDir, target.slice(2))));
}
// Importmap must precede the module loads it resolves (it is in <head>,
// before the inline app script that dynamic-imports noble).
ok('importmap before inline app script',
  html.indexOf('type="importmap"') < html.indexOf('loadWrapLibs'));

// ---------- 17A: MANIFEST.json ----------
const manifest = JSON.parse(
  fs.readFileSync(path.join(vendorDir, 'MANIFEST.json'), 'utf8'));
assert.deepEqual(manifest.packages, {
  ethers: '6.13.4',
  '@noble/post-quantum': '0.8.0',
  '@noble/curves': '2.5.0',
  '@noble/hashes': '2.5.0',
}, 'manifest pinned versions');
passed++;
const walk = (dir, base = '') => fs.readdirSync(dir, { withFileTypes: true })
  .flatMap((e) => e.isDirectory()
    ? walk(path.join(dir, e.name), base + e.name + '/')
    : [base + e.name]);
const actualFiles = walk(vendorDir).filter((f) => f !== 'MANIFEST.json').sort();
assert.deepEqual(Object.keys(manifest.files).sort(), actualFiles,
  'manifest lists exactly the vendored files (except itself)');
passed++;
for (const [rel, entry] of Object.entries(manifest.files)) {
  const bytes = fs.readFileSync(path.join(vendorDir, rel));
  eq(`manifest bytes: ${rel}`, entry.bytes, bytes.length);
  eq(`manifest sha256: ${rel}`, entry.sha256,
    crypto.createHash('sha256').update(bytes).digest('hex'));
  eq(`manifest version: ${rel}`, entry.version, manifest.packages[entry.package]);
}
for (const lic of ['ethers-6.13.4/LICENSE.md', '@noble/post-quantum/LICENSE',
  '@noble/curves/LICENSE', '@noble/hashes/LICENSE'])
  ok(`LICENSE vendored: ${lic}`, lic in manifest.files);

// ---------- 17A: vendored closure completeness ----------
// Every real import in a vendored JS file resolves inside vendor/:
// relative specifiers to a vendored file, bare @noble/* via importmap.
const realSpecs = (src) => [
  ...src.matchAll(/^(?:import|export)\b[^;]*?\bfrom\s*['"]([^'"]+)['"]/gm),
  ...src.matchAll(/^import\s*['"]([^'"]+)['"]/gm),
].map((m) => m[1]);
for (const rel of actualFiles.filter((f) => f.endsWith('.js'))) {
  const src = fs.readFileSync(path.join(vendorDir, rel), 'utf8');
  for (const spec of realSpecs(src)) {
    if (spec.startsWith('.')) {
      const target = path.normalize(path.join(path.dirname(rel), spec));
      ok(`closure: ${rel} -> ${spec} vendored`, target in manifest.files);
    } else {
      ok(`closure: ${rel} -> ${spec} in importmap`, spec in importmap);
    }
  }
}

// ---------- 17A functional: vendored noble loads and works ----------
// Node has no importmap; register the same @noble/hashes/* mapping the
// browser importmap declares, then import the vendored entry points.
const hashesBase = new URL('../app/vendor/@noble/hashes/', import.meta.url).href;
register('data:text/javascript,' + encodeURIComponent(
  `export async function resolve(spec, ctx, next) {
     if (spec.startsWith('@noble/hashes/'))
       return { url: ${JSON.stringify(hashesBase)} +
         spec.slice('@noble/hashes/'.length), shortCircuit: true };
     return next(spec, ctx);
   }`));
const kem = await import(new URL(
  '../app/vendor/@noble/post-quantum/ml-kem.js', import.meta.url).href);
const curves = await import(new URL(
  '../app/vendor/@noble/curves/ed25519.js', import.meta.url).href);
const hashes = await import(new URL(
  '../app/vendor/@noble/hashes/sha2.js', import.meta.url).href);
ok('vendored ml_kem768 exported', !!kem.ml_kem768);
ok('vendored x25519 exported', !!curves.x25519);
eq('vendored sha256 empty vector',
  Buffer.from(hashes.sha256(new Uint8Array())).toString('hex'),
  'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
{
  const kp = kem.ml_kem768.keygen();
  const { cipherText, sharedSecret } = kem.ml_kem768.encapsulate(kp.publicKey);
  assert.deepEqual(kem.ml_kem768.decapsulate(cipherText, kp.secretKey),
    sharedSecret, 'vendored ML-KEM-768 roundtrip');
  passed++;
  const a = curves.x25519.utils.randomSecretKey();
  const b = curves.x25519.utils.randomSecretKey();
  assert.deepEqual(
    curves.x25519.getSharedSecret(a, curves.x25519.getPublicKey(b)),
    curves.x25519.getSharedSecret(b, curves.x25519.getPublicKey(a)),
    'vendored X25519 agreement');
  passed++;
}

// ---------- 18A: extract app functions and run them ----------
function extractFn(name) {
  const start = html.indexOf(`async function ${name}(`);
  assert.ok(start >= 0, `${name} defined in app`);
  let depth = 0, i = html.indexOf('{', start);
  const from = i;
  for (; i < html.length; i++) {
    if (html[i] === '{') depth++;
    else if (html[i] === '}' && --depth === 0) break;
  }
  return html.slice(start, i + 1);
}
ok('fetchServerWrapKey takes artistWallet',
  html.includes('async function fetchServerWrapKey(artistWallet)'));
ok('upload threads connected wallet (account) into fetchServerWrapKey',
  html.includes('await fetchServerWrapKey(account)'));
ok('wrapInfo threaded to master and sample uploads',
  (html.match(/cacheBase \+ "\|(master|sample)", wrapInfo\)/g) || []).length === 2);
ok('v3 label format in app',
  html.includes('"BAV-KEY-WRAP-v3|" + wrapInfo.keyId + "|"'));
ok('legacy v2 label retained in app',
  html.includes('"BAV-KEY-WRAP-v2|" + labelHash.toLowerCase() + "|" + role'));

const ARTIST = '0xAbC0000000000000000000000000000000001234';
const serverKem = kem.ml_kem768.keygen();
const serverXSecret = curves.x25519.utils.randomSecretKey();
const serverPublicKey = new Uint8Array(1216);
serverPublicKey.set(serverKem.publicKey, 0);
serverPublicKey.set(curves.x25519.getPublicKey(serverXSecret), 1184);
const fingerprint = '0x' + crypto.createHash('sha256')
  .update(serverPublicKey).digest('hex');
const WRAP_ALGORITHM = 'ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM';

function makeFetchServerWrapKey({ info, pinned = '' }) {
  const calls = [];
  const fetchStub = async (url) => {
    calls.push(url);
    return { ok: true, json: async () => info };
  };
  const fn = new Function(
    'fetch', 'ethers', 'base64ToBytes', 'sha256HexOf',
    'KEY_SERVER_URL', 'WRAP_ALGORITHM', 'EXPECTED_SERVER_KEY_FINGERPRINT',
    extractFn('fetchServerWrapKey') + '; return fetchServerWrapKey;')(
    fetchStub,
    { isAddress: (a) => /^0x[0-9a-fA-F]{40}$/.test(a) },
    (s) => new Uint8Array(Buffer.from(s, 'base64')),
    async (bytes) => '0x' + crypto.createHash('sha256').update(bytes).digest('hex'),
    'https://key.example/', WRAP_ALGORITHM, pinned);
  return { fn, calls };
}
const baseInfo = {
  algorithm: WRAP_ALGORITHM,
  publicKey: Buffer.from(serverPublicKey).toString('base64'),
  fingerprint,
};
{
  // v3: artist + keyId returned and validated; URL carries lowercase artist.
  const { fn, calls } = makeFetchServerWrapKey({
    info: { ...baseInfo, artist: ARTIST.toLowerCase(), keyId: 'key-2026-01' },
    pinned: '0x' + '00'.repeat(32), // legacy pin must not block per-artist key
  });
  const out = await fn(ARTIST);
  eq('GET /server-key?artist=<lowercase>',
    calls[0], 'https://key.example/server-key?artist=' + ARTIST.toLowerCase());
  eq('returned artist is lowercase connected wallet', out.artist, ARTIST.toLowerCase());
  eq('returned keyId threaded', out.keyId, 'key-2026-01');
  eq('public key decoded', out.publicKey.length, 1216);
}
{
  // Artist mismatch refuses.
  const { fn } = makeFetchServerWrapKey({
    info: { ...baseInfo, artist: '0x' + '11'.repeat(20), keyId: 'k1' } });
  await assert.rejects(fn(ARTIST), /different artist/); passed++;
}
{
  // Label-unsafe keyId refuses.
  const { fn } = makeFetchServerWrapKey({
    info: { ...baseInfo, artist: ARTIST, keyId: 'bad|key' } });
  await assert.rejects(fn(ARTIST), /invalid keyId/); passed++;
}
{
  // Legacy server (no artist/keyId): works, keyId null, pin enforced.
  const { fn } = makeFetchServerWrapKey({ info: baseInfo, pinned: fingerprint });
  const out = await fn(ARTIST);
  eq('legacy keyId is null', out.keyId, null);
  const { fn: fn2 } = makeFetchServerWrapKey({
    info: baseInfo, pinned: '0x' + '00'.repeat(32) });
  await assert.rejects(fn2(ARTIST), /pinned fingerprint/); passed++;
}
{
  const { fn } = makeFetchServerWrapKey({ info: baseInfo });
  await assert.rejects(fn(''), /connect the artist wallet/); passed++;
  await assert.rejects(fn('not-an-address'), /connect the artist wallet/); passed++;
}

// ---------- 18A functional: wrap label v3 vs legacy v2 ----------
const loadWrapLibs = async () => ({
  ml_kem768: kem.ml_kem768, x25519: curves.x25519, sha256: hashes.sha256 });
const hybridWrapTrackKey = new Function('loadWrapLibs',
  extractFn('hybridWrapTrackKey') + '; return hybridWrapTrackKey;')(loadWrapLibs);

async function unwrap(wrapped, labelText) {
  eq('wrapped version byte', wrapped[0], labelText.includes('-v3|') ? 3 : 2);
  const ct = wrapped.subarray(1, 1 + 1088);
  const eph = wrapped.subarray(1 + 1088, 1 + 1088 + 32);
  const iv = wrapped.subarray(1 + 1088 + 32, 1 + 1088 + 32 + 12);
  const body = wrapped.subarray(1 + 1088 + 32 + 12);
  const label = new TextEncoder().encode(labelText);
  const ikm = new Uint8Array(64);
  ikm.set(kem.ml_kem768.decapsulate(ct, serverKem.secretKey), 0);
  ikm.set(curves.x25519.getSharedSecret(serverXSecret, eph), 32);
  const salt = new Uint8Array(
    await crypto.webcrypto.subtle.digest('SHA-256', serverPublicKey));
  const hkdfKey = await crypto.webcrypto.subtle.importKey(
    'raw', ikm, 'HKDF', false, ['deriveBits']);
  const kek = new Uint8Array(await crypto.webcrypto.subtle.deriveBits(
    { name: 'HKDF', hash: 'SHA-256', salt, info: label }, hkdfKey, 256));
  const aad = new Uint8Array(label.length + ct.length + eph.length);
  aad.set(label, 0); aad.set(ct, label.length);
  aad.set(eph, label.length + ct.length);
  const kekKey = await crypto.webcrypto.subtle.importKey(
    'raw', kek, { name: 'AES-GCM' }, false, ['decrypt']);
  return new Uint8Array(await crypto.webcrypto.subtle.decrypt(
    { name: 'AES-GCM', iv, additionalData: aad }, kekKey, body));
}
{
  const trackKey = crypto.randomBytes(32);
  const labelHash = '0x' + 'AB'.repeat(32);
  const wrappedV3 = await hybridWrapTrackKey(serverPublicKey, trackKey,
    labelHash, 'master', { keyId: 'key-2026-01', artist: ARTIST });
  assert.deepEqual(await unwrap(wrappedV3,
    `BAV-KEY-WRAP-v3|key-2026-01|${ARTIST.toLowerCase()}|${labelHash.toLowerCase()}|master`),
    new Uint8Array(trackKey), 'v3 label unwraps');
  passed++;
  await assert.rejects(unwrap(wrappedV3,
    `BAV-KEY-WRAP-v2|${labelHash.toLowerCase()}|master`),
    'v3 wrap must not unwrap under legacy v2 label');
  passed++;
  const wrappedV2 = await hybridWrapTrackKey(serverPublicKey, trackKey,
    labelHash, 'sample', { keyId: null, artist: ARTIST.toLowerCase() });
  assert.deepEqual(await unwrap(wrappedV2,
    `BAV-KEY-WRAP-v2|${labelHash.toLowerCase()}|sample`),
    new Uint8Array(trackKey), 'legacy v2 label unwraps when no keyId');
  passed++;
  await assert.rejects(hybridWrapTrackKey(serverPublicKey, trackKey,
    labelHash, 'master', { keyId: 'k1' }), /no artist/);
  passed++;
}

console.log(`app-vendor-sri: ${passed} assertions passed`);
