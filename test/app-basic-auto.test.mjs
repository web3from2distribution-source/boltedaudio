import assert from 'node:assert/strict';
import fs from 'node:fs';
import { ethers } from 'ethers';
const html = fs.readFileSync(new URL('../app/index.html', import.meta.url), 'utf8');
const needles = [
  'const MIN_PRICE_USDC = 450000n', 'const PIN_FEE_USDC = 10000n',
  'Minimum price is <b>$0.45 across the board', 'cannot be below <b>$0.45</b>',
  'Exact blocker: wallet signature.', 'No second confirm click',
  'autoSyncLoadedKeyFile("entry")', 'autoSyncLoadedKeyFile("play")',
  'autoSyncLoadedKeyFile("key-file upload")',
  'syncKeyFile({ background: true, reason })',
  'grantSyncConsent(); await downloadKeyFile(); clearPendingSync();',
  'pending-key — background sync anchors on entry/play',
  'hasSyncConsent()','grantSyncConsent()','markPendingSync','pending-sync marker',
  'No gas was spent and your key file was not changed',
  'Anchor refused: key-file line','does not prove possession',
  'FAIL-CLOSED (Exodus residual)','no loaded line proves possession',
  'is not bound to this wallet/token/track unlock challenge',
  'duplicate NFT #',
  'state.binding !== binding','session.storedParts && session.resumed',
  'await loadMarketplace(); await loadLibrary();',
  'How to use Bolted — step by step', 'Browser and wallet only. No terminal',
  'Commit retry is necessary and automatic', 'Finishing upload/commit retry',
  'Minimum work:</b> 45 minutes', 'Pin:</b> $0.01 + gas',
  'Exact blocker: wallet signature.', 'Errors and exact blockers',
  'const CONTRACT_MAX_BATCH = 10000', 'const APP_MAX_BATCH = 100',
  'quantity > APP_MAX_BATCH', 'Math.min(count, APP_MAX_BATCH)',
  'Math.min(slot.tokenIds.length, APP_MAX_BATCH)',
  'app shows at most <b>100 copies</b> per batch for now',
  'roughly <b>one-third of the $0.01-per-copy artist mint fees</b>',
  'estimate at that rate, not a guarantee',
  'copies you already own keep playing (locked to your buyers)',
  'function anchorBatch(uint256[] tokenIds, bytes32[] pkHashes)',
  'SYNC_CONSENT_MS','restorePendingSync(); renderKeyFileCollection();','bav-pending-sync:',
  'if (e.key === pendingSyncKey())',
  'consent expires after 30 days','file on disk is stale',
  'exit send fees are waived while paused/frozen/delisted',
  'Price changes are prospective only','copies already minted keep the price they were minted at',
  'function setPrice(uint256 trackId, uint256 price)','function tokenMintPrice(uint256) view returns (uint256)',
  'function setCover(uint256 trackId, string coverURI, uint256 storageBytes)','event CoverChanged(uint256 indexed trackId',
  'presentation only','never an unlock proof','permanent cover history',
  'coverMethod = "setCoverAttested"',
  // Loophole-scan High fixes: ABI split, fail-closed entry, SRI/CSP.
  'const REGISTRY_ABI_V1 = [', 'const REGISTRY_ABI_V2 = [',
  'const CAMPAIGNS_ABI_V1 = [', 'const CAMPAIGNS_ABI_V2 = [',
  'function anchorTokenWotsBatch(uint256[] tokenIds, bytes32[] wotsPkHashes)',
  'REGISTRY_V2 ? "anchorBatch" : "anchorTokenWotsBatch"',
  'function registerProfile()',
  'function createCampaign(uint256 trackId, uint256 pricePerCopy, uint256 bps, uint256 expiry)',
  'FAIL-CLOSED (loophole scan High)', 'entry gate config not loaded yet',
  'member actions are blocked until it can',
  'gate.code !== "config-error" && gate.code !== "rpc-error"',
  'Content-Security-Policy', "script-src 'self' 'unsafe-inline'", // ruling 17A self-host, no CDN
  'integrity="sha384-6Zl0Pc8zjSz8KvmNeXRvUQgY4ryFb+BwDvKCmLYcBME0joAaru491tQgi9B7zsMM"',
  'crossorigin="anonymous"',
  'bolt-key-file-v4|', 'verifyKeyFileLines(keyFile);',
  'normalizeKeyFile(keyFile, { reprint: true })',
  // Ruling 13 D+watermark: server decrypts/streams, no raw key browser.
  'async function playStreamed(released, mediaType, label, onEnded = null)',
  'async function requestPlayStream(tokenId, line, partIndex = 0)',
  // Living-work rulings 1-7.
  'function addPart(uint256 trackId, bytes32 contentHash, uint8 mediaType, string mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit)',
  'function replacePart(uint256 trackId, uint256 partIndex, bytes32 contentHash, uint8 mediaType, string mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit)',
  'function setSample(uint256 trackId, string sampleURI, bytes32 sampleHash, uint256 storageBytes)',
  'function setTracklist(uint256 trackId, string tracklistURI, uint256 storageBytes)',
  'Added storage (you pay, 1 year)', 'owners pay nothing',
  // Residuals 2-4: ledger escrow spender, quote parity, pull refund.
  'const STORAGE_LEDGER_ADDRESS', 'function storageQuoteUsdc(storageBytes)',
  'spender: STORAGE_LEDGER_ADDRESS', 'escrowed in the BavStorageLedger',
  'pendingUnearnedRefund(address)', 'withdrawUnearnedRefund()',
  'id="claimStorageRefundBtn"', 'rounded up to whole decimal MB, $0.01 minimum',
  'bool explicit, uint256 storageBytes) returns (uint256 id)',
  'existing owners get additions free and hear the newest sequence',
  'no part can be silently deleted', 'id="shuffleBtn"', 'id="repeatBtn"',
  'buyers cannot reorder the work', 'async function updateLivingWork(track, file, mode, partNumber, priceText, explicit)',
  'decrypted and watermarked on the server',
  'the track key never reached this browser',
  'refusing playback: server sent a raw key (ruling 13 violation)',
  'Just press Play — no extra step',
  // Rulings 26A/28A/30A/31A/24B.
  'signTypedData(', 'BAVAction', 'uploadChunk', 'uploadCommit',
  'body.manifestHash = await canonicalPayloadHash(body)',
  'X-BAV-Typed', 'X-BAV-Part-Sha256', 'X-BAV-Session-Id',
  'Key-file passphrase (required — every download is encrypted)',
  'id="keyFilePassphraseConfirm"',
  'Covers are uploaded only — cover links are not accepted',
  'assertWorkerCoverUri(uploaded.imageURI)',
  'Batch send is $0.02 flat total up to 100',
  'one fee for the whole batch, not per copy',
];
for (const n of needles) assert.ok(html.includes(n), `missing ${n}`);
const goneList = ['450000n + 999999999n','playEncrypted','requestPlayKey','currentKeyBytes','decrypts in memory only','id="refreshMarket"','id="refreshLibrary"','id="anchorKeyFileBtn"',
  'nothing auto-syncs','pinned sales minimum $0.10','Frozen — playback blocked',
  'playback is blocked','function createAccount',
  // 26A: no blind message signing; 31A: no external cover input/path;
  // 30A: no plain key-file download.
  'signMessage(', 'signedServerMessage', 'id="imageURI"',
  'paste a cover link', 'assertCoverLinkLoads',
  'Leave blank to download the plain key file',
  'passphrase ? await encryptKeyFileJson'];
for (const gone of goneList)
  assert.ok(!html.includes(gone), `extra/manual step remains ${gone}`);
console.log(`app-basic-auto: ${needles.length + goneList.length} assertions passed`);

// restorePendingSync actually restores per-account marker (not just defined)
{
  const fn = html.match(/function pendingSyncKey\(\)[^}]+}/)[0] +
    html.match(/function restorePendingSync\(\) \{[\s\S]*?\n}/)[0];
  const store = new Map([['bav-pending-sync:0xabc', JSON.stringify({reason:'background sync',detail:'1 added'})]]);
  const run = new Function('account','localStorage','pendingSyncMarker', fn + '; return restorePendingSync();');
  const marker = run('0xABC', {getItem:k=>store.get(k)??null}, null);
  assert.equal(marker.reason, 'background sync');
  assert.equal(run('0xDEF', {getItem:k=>store.get(k)??null}, null), null);
  console.log('restorePendingSync behavioral: per-account restore + isolation passed');
}

// ABI split behavioral: V1/V2 fragments parse and stay generation-true.
{
  const start = html.indexOf('const REGISTRY_ABI_V1 = [');
  const end = html.indexOf('const ERC20_ABI = [', start);
  assert.ok(start > 0 && end > start, 'ABI block extractable');
  const abis = new Function('REGISTRY_V2',
    html.slice(start, end) +
    '; return { REGISTRY_ABI_V1, REGISTRY_ABI_V2, CAMPAIGNS_ABI_V1, CAMPAIGNS_ABI_V2, REGISTRY_ABI, CAMPAIGNS_ABI };'
  )(false);
  for (const [name, abi] of Object.entries(abis))
    assert.ok(new ethers.Interface(abi), `${name} parses as an ethers Interface`);
  const has = (abi, frag) => abi.some((x) => x.includes(frag));
  assert.ok(has(abis.REGISTRY_ABI_V1, 'anchorTokenWotsBatch(uint256[],bytes32[])') ||
            has(abis.REGISTRY_ABI_V1, 'anchorTokenWotsBatch(uint256[] tokenIds'));
  assert.ok(!has(abis.REGISTRY_ABI_V1, 'function anchorBatch('), 'V1 has no anchorBatch');
  assert.ok(!has(abis.REGISTRY_ABI_V1, 'function setPrice('), 'V1 has no setPrice');
  assert.ok(!has(abis.REGISTRY_ABI_V1, 'function setCover('), 'V1 has no setCover');
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function anchorBatch(uint256[] tokenIds, bytes32[] pkHashes)'));
  assert.ok(!has(abis.REGISTRY_ABI_V2, 'anchorTokenWotsBatch'), 'V2 has no anchorTokenWotsBatch');
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function setPrice(uint256 trackId, uint256 price)'));
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function setCover(uint256 trackId, string coverURI, uint256 storageBytes)'));
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function registerProfile()'), 'V2 profile is registerProfile(), no createAccount');
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function addPart('), 'V2 living addPart');
  assert.ok(has(abis.REGISTRY_ABI_V2, 'function replacePart('), 'V2 living replacePart');
  assert.ok(!has(abis.REGISTRY_ABI_V1, 'function addPart('), 'V1 no living parts');
  assert.equal(abis.REGISTRY_ABI, abis.REGISTRY_ABI_V1, 'flag off selects V1 registry ABI');
  assert.equal(abis.CAMPAIGNS_ABI, abis.CAMPAIGNS_ABI_V1, 'flag off selects V1 campaigns ABI');
  console.log('ABI split behavioral: V1/V2 generation-true + parseable');
}

// Entry gate fail-closed behavioral: config/RPC error blocks member
// actions; creator bypass only; explicit dormant opens.
{
  const start = html.indexOf('let entryConfig = null;');
  const end = html.indexOf('/* ---------- Wallet / profile ---------- */', start);
  assert.ok(start > 0 && end > start, 'entry gate extractable');
  const creator = '0x' + '1'.repeat(40);
  const member = '0x' + '2'.repeat(40);
  let fetchImpl = async () => { throw new Error('network down'); };
  let syncCalls = 0;
  const gate = new Function(
    'KEY_SERVER_URL', 'ethers', 'account', 'registry', 'keyFile',
    'unlockChallenge', 'wotsVerifyPkHash', 'errText', 'REGISTRY_V2',
    'SCAN_LIMIT', 'ENTRY_MINUTES', 'ENTRY_PRICE_USDC', 'fetch', 'esc', '$',
    'mintCopy', 'autoSyncLoadedKeyFile', 'regOwnedIds', 'regTokenTrack',
    html.slice(start, end) +
    '; return { refreshEntryGate, requireEntry, state: () => entryState,' +
    ' setAccount: (a) => { account = a; }, setRegistry: (r) => { registry = r; } };'
  )('https://key.example', ethers, member,
    { balanceOf: async () => { throw new Error('rpc down'); } }, null,
    () => '0x' + '0'.repeat(64), () => null, (e) => e.message, false,
    1000, 45, '0.45', (...a) => fetchImpl(...a), (x) => String(x),
    () => ({ hidden: false, innerHTML: '', onclick: null }),
    async () => {}, async () => { syncCalls++; return true; },
    async () => { throw new Error('rpc down'); }, async () => 0n);

  // 1. Config unreachable, no known-good config: blocked, no auto-sync gas.
  let st = await gate.refreshEntryGate();
  assert.equal(st.allowed, false); assert.equal(st.code, 'config-error');
  await assert.rejects(() => gate.requireEntry('mint copies'), /Entry key required/);
  assert.equal(syncCalls, 0, 'no background sync while gate unverifiable');

  // 2. Malformed config: blocked.
  fetchImpl = async () => ({ ok: true, json: async () => ({ configured: 'yes' }) });
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, false); assert.equal(st.code, 'config-error');

  // 3. Explicit dormant gate: the one open state.
  fetchImpl = async () => ({ ok: true, json: async () => ({ configured: false }) });
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, true); assert.equal(st.code, 'disabled');

  // 4. Configured gate, RPC down: member blocked, creator bypass only.
  fetchImpl = async () => ({ ok: true, json: async () =>
    ({ configured: true, entryTrackId: 3, creatorWallet: creator }) });
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, false); assert.equal(st.code, 'rpc-error');
  gate.setAccount(creator);
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, true); assert.equal(st.via, 'creator');

  // 5. Config then becomes unreachable: creator still in, member blocked.
  fetchImpl = async () => { throw new Error('network down'); };
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, true); assert.equal(st.code, 'creator-config-error');
  gate.setAccount(member);
  st = await gate.refreshEntryGate();
  assert.equal(st.allowed, false); assert.equal(st.code, 'config-error');
  console.log('entry gate behavioral: fail-closed config/RPC, creator-only bypass, dormant opens');
}
