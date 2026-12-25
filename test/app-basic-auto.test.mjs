import assert from 'node:assert/strict';
import fs from 'node:fs';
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
];
for (const n of needles) assert.ok(html.includes(n), `missing ${n}`);
for (const gone of ['id="refreshMarket"','id="refreshLibrary"','id="anchorKeyFileBtn"',
  'nothing auto-syncs','pinned sales minimum $0.10','Frozen — playback blocked',
  'anchorTokenWotsBatch','playback is blocked'])
  assert.ok(!html.includes(gone), `extra/manual step remains ${gone}`);
console.log(`app-basic-auto: ${needles.length + 8} assertions passed`);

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
