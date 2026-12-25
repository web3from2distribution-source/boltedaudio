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
  'if (!options.background) await downloadKeyFile()',
  'pending-key — background sync anchors on entry/play',
  'await loadMarketplace(); await loadLibrary();',
  'How to use Bolted — step by step', 'Browser and wallet only. No terminal',
  'Commit retry is necessary and automatic', 'Finishing upload/commit retry',
  'Minimum work:</b> 45 minutes', 'Pin:</b> $0.01 + gas',
  'Exact blocker: wallet signature.', 'Errors and exact blockers',
];
for (const n of needles) assert.ok(html.includes(n), `missing ${n}`);
for (const gone of ['id="refreshMarket"','id="refreshLibrary"','id="anchorKeyFileBtn"',
  'Press Sync once','nothing auto-syncs','pinned sales minimum $0.10'])
  assert.ok(!html.includes(gone), `extra/manual step remains ${gone}`);
console.log(`app-basic-auto: ${needles.length + 6} assertions passed`);
