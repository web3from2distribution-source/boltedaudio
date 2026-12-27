// Rulings 49A exact receipt + 50A retire V1 at flip (adapter level).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { ethers } from 'ethers';
const html = fs.readFileSync(new URL('../app/index.html', import.meta.url), 'utf8');
let n = 0; const ok = (c, m) => { assert.ok(c, m); n++; };

// 49A app display + ABI carry affiliate leg and gross/back/net.
for (const needle of [
  'uint256 affiliateAmt, uint256 treasuryAmt, uint256 total)"',
  'Exact receipt on-chain: artist ',
  'total actually paid ',
  'Mint receipt: gross ',
  'received back (self-legs) ',
  // 50A flip is one commit, flag+address together, worker too.
  'Ruling 50A retire V1 at flip',
  'set Worker REGISTRY_V2="1" + BAV_ADDRESS to the same address',
  'live V1 registry keeps no cover history; history begins at the V2 flip',
  'async function regOwnedIds(addr)',
  'method: REGISTRY_V2 ? "mintCopy(uint256,uint256,uint256,bytes32)"',
  'method: REGISTRY_V2 ? "bulkMint(uint256,uint256,uint256,uint256,bytes32[])"',
  'method: REGISTRY_V2 ? "sendCopy(uint256,address)" : "transferFile"',
]) ok(html.includes(needle), `missing ${needle}`);

// Adapter behavioral: extract reg* helpers, run against V2 mock.
{
  const start = html.indexOf('/* ---- Ruling 50A V1/V2 adapter');
  const end = html.indexOf('const ERC20_ABI = [', start);
  ok(start > 0 && end > start, 'adapter extractable');
  const src = html.slice(start, end);
  const mk = (REGISTRY_V2, registry) => new Function(
    'REGISTRY_V2', 'registry', 'account', 'SCAN_LIMIT',
    src + '; return { regProfile, regTokenTrack, regListing, regOwnedIds,' +
      ' regQuoteMint, regQuoteBuyPinned, regQuoteTransfer, regPinFee, regSampleFee };'
  )(REGISTRY_V2, registry, '0x' + '2'.repeat(40), 1000);

  const v2 = mk(true, {
    profiles: async () => true,
    tokenTrack: async () => 7n,
    pins: async () => ({ seller: '0xS', price: 570000n, active: true }),
    balanceOf: async () => 3n,
    collectionPage: async (a, cursor) => cursor === 0n
      ? { ids: [1n, 2n], nextCursor: 2n } : { ids: [3n], nextCursor: 3n },
    quoteMint: async () => ({ artistAmt: 570000n, treasuryAmt: 10000n, total: 580000n }),
    quoteBuyPinned: async () => ({ artistAmt: 0n, sellerAmt: 570000n, treasuryAmt: 10000n, total: 580000n }),
    quoteTransfer: async () => ({ artistAmt: 10000n, treasuryAmt: 10000n, total: 20000n }),
    fees: async () => ({ mintFee: 10000n, sampleFee: 10000n, pinFee: 10000n }),
  });
  assert.deepEqual(await v2.regProfile('0x2'),
    { exists: true, name: '', metadataURI: '' }); n++;
  ok(await v2.regTokenTrack(1) === 7n, 'V2 tokenTrack');
  ok((await v2.regListing(1)).price === 570000n, 'V2 pins listing');
  assert.deepEqual((await v2.regOwnedIds('0x2')).ids, [1n, 2n, 3n]); n++;
  ok((await v2.regQuoteMint(7, 1)).artistAmount === 570000n, 'V2 quoteMint normalized');
  ok((await v2.regQuoteBuyPinned(1)).sellerAmount === 570000n, 'V2 quoteBuyPinned normalized');
  ok((await v2.regQuoteTransfer(1)).total === 20000n, 'V2 quoteTransfer normalized');
  ok(await v2.regPinFee() === 10000n && await v2.regSampleFee() === 10000n, 'V2 fees()');

  const v1 = mk(false, {
    profiles: async () => ({ exists: true, name: 'A', metadataURI: 'u' }),
    fileTrack: async () => 3n,
    listings: async () => ({ seller: '0xS', price: 1n, active: false }),
    balanceOf: async () => 2n,
    tokenOfOwnerByIndex: async (a, i) => BigInt(i + 1),
    quoteMint: async () => ({ artistAmount: 1n, treasuryAmount: 2n, total: 3n }),
    quoteBuyPinned: async () => ({ seller: '0xS', sellerAmount: 5n, artistAmount: 6n, treasuryAmount: 7n, total: 18n }),
    quoteTransfer: async () => ({ artist: '0xA', artistAmount: 1n, treasuryAmount: 1n, total: 2n }),
    PIN_FEE: async () => 10000n,
  });
  ok((await v1.regProfile('0x2')).name === 'A', 'V1 profile name kept until flip');
  assert.deepEqual((await v1.regOwnedIds('0x2')).ids, [1n, 2n]); n++;
  const qb = await v1.regQuoteBuyPinned(1);
  ok(qb.sellerAmount === 5n && qb.artistAmount === 6n && qb.total === 18n,
    'V1 quoteBuyPinned field order normalized');
}

// Worker chain adapter V2 decode (mock RPC, quorum 1).
{
  const { createChain } = await import('../cloudflare/worker.mjs');
  const coder = ethers.AbiCoder.defaultAbiCoder();
  const sel = (sig) => ethers.id(sig).slice(0, 10);
  const artist = '0x' + 'a'.repeat(40);
  const results = new Map([
    [sel('getTrack(uint256)'), coder.encode(
      ['address','uint256','bytes32','uint8','string','string','string','bytes32','bool','bool','bool','bool'],
      [artist, 570000n, '0x' + '11'.repeat(32), 2,
       'https://x/m.boltenc', 'https://x/s.boltenc',
       'https://x/cover/' + 'a'.repeat(64) + '.png',
       '0x' + '22'.repeat(32), false, false, false, true])],
    [sel('profiles(address)'), coder.encode(['bool'], [true])],
    [sel('tokenTrack(uint256)'), coder.encode(['uint256'], [7n])],
    [sel('canPlay(uint256,address)'), coder.encode(['bool'], [true])],
    [sel('hasHeardSample(address,uint256)'), coder.encode(['bool'], [true])],
    [sel('sampleStatus(address,uint256)'), coder.encode(['uint8'], [2])],
    [sel('partCount(uint256)'), coder.encode(['uint256'], [2n])],
    [sel('workMinutes(uint256)'), coder.encode(['uint256'], [67n])],
    [sel('workVersion(uint256)'), coder.encode(['uint256'], [2n])],
    [sel('getPart(uint256,uint256)'), coder.encode(
      ['bytes32','uint8','string','uint256','uint256'],
      ['0x' + '44'.repeat(32), 3, 'https://x/part2.boltenc', 10n, 2n])],
    [sel('collectionPage(address,uint256,uint256)'), coder.encode(
      ['uint256[]','uint256[]','bytes32[]','uint8[]','uint256'],
      [[9n], [7n], ['0x' + '33'.repeat(32)], [0], 1n])],
  ]);
  const fetchFn = async (url, opts) => {
    const { method, params } = JSON.parse(opts.body);
    const result = method === 'eth_chainId' ? '0x89'
      : method === 'eth_blockNumber' ? '0x10'
      : results.get(params[0].data.slice(0, 10));
    assert.ok(result, `unexpected rpc ${method} ${params?.[0]?.data}`);
    return { ok: true, json: async () => ({ result }) };
  };
  const chain = createChain({ rpcUrl: 'https://rpc.example',
    registry: '0x' + '1'.repeat(40), fetchFn, rpcQuorum: 1,
    rpcRetryDelaysMs: [], registryV2: true });
  const t = await chain.tracks(7);
  ok(t.mediaType === 1 && t.price === 570000n && t.exists && t.description === '',
    'worker V2 getTrack normalized (MP4=1)');
  ok(t.imageURI.includes('/cover/'), 'worker V2 coverURI as imageURI');
  ok((await chain.profiles(artist)).exists === true, 'worker V2 profile bool');
  ok(await chain.fileTrack(9) === 7n, 'worker V2 tokenTrack');
  ok(await chain.hasHeardSample(7, artist) === true, 'worker V2 heard arg order');
  const pb = await chain.getPlaybackData(9, artist);
  ok(pb.allowed && pb.trackId === 7n && pb.mediaURI.endsWith('.boltenc'),
    'worker V2 playback composed');
  ok(t.partCount === 2 && t.totalMinutes === 67 && t.workVersion === 2,
    'worker living-work sequence meta');
  const part = await chain.getPart(7, 1);
  ok(part.mediaType === 2 && part.durationMinutes === 10 &&
    part.mediaURI.endsWith('part2.boltenc'), 'worker getPart newest sequence');
  ok((await chain.getSamplePlayback(7, artist)).unlocked === true,
    'worker V2 sampleStatus unlocked');
  ok(await chain.tokenOfOwnerByIndex(artist, 0) === 9n,
    'worker V2 collectionPage index');
}

// Node key-server normalizeBav V2.
{
  const { normalizeBav, ABI_V2 } = await import('../bav-key-server.mjs');
  ok(ABI_V2.some((x) => x.includes('getTrack(uint256)')), 'node ABI_V2 getTrack');
  const bav = normalizeBav({
    getTrack: async () => ({ artist: '0xA', price: 1n, contentHash: '0xh',
      mediaType: 3n, mediaURI: 'm', sampleURI: 's', coverURI: 'c',
      frozen: false, delisted: false, exists: true }),
    profiles: async () => true,
    tokenTrack: async () => 7n,
    canPlay: async () => true,
    hasHeardSample: async (addr, id) => addr === '0xW' && id === 7,
    sampleStatus: async () => 1n,
    partCount: async () => 2n, workMinutes: async () => 67n,
    workVersion: async () => 2n,
    getPart: async () => ({ contentHash: '0x44', mediaType: 3n,
      mediaURI: 'p2', durationMinutes: 10n, version: 2n }),
    ownerOf: async () => '0xW', tokenWotsPkHash: async () => '0xp',
  }, true);
  const t = await bav.tracks(7);
  ok(t.mediaType === 2 && t.imageURI === 'c' && t.description === '',
    'node V2 track normalized (WAV=2)');
  ok(t.partCount === 2 && t.totalMinutes === 67, 'node living-work meta');
  ok((await bav.getPart(7, 1)).mediaURI === 'p2', 'node getPart');
  ok((await bav.profiles('0xW')).exists, 'node V2 profile');
  ok(await bav.fileTrack(9) === 7n, 'node V2 fileTrack');
  ok(await bav.hasHeardSample(7, '0xW'), 'node V2 heard arg order');
  ok((await bav.getPlaybackData(9, '0xW')).trackId === 7n, 'node V2 playback');
  ok((await bav.getSamplePlayback(7, '0xW')).unlocked, 'node V2 sample');
}

console.log(`rulings-49-50: ${n} assertions passed`);
