# BAV V2 deployment decision pack — prepared, NOT deployed

Direction carried (Mr. Redd, 2026-12-24): E2E staging first; V2 becomes
canonical; pending-key + recipient background sync default; source-verify same day.
Nothing here authorizes push/deploy/gas. Exact deploy word still required.

## Recommended decisions (yes/change, not blank page)
1. **Canonical:** new V2 Registry + V2 Campaigns pair is canonical on
   Polygon (chainId 137). Old registry `0x1Fe1A0F7cA892bCd1Ab12ba9BDe25E461F499dfd`
   and Campaigns `0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63` become legacy
   read-only; app/server/catalog pin V2 address + FEE_VERSION 2.
2. **Migration:** no state migration. Workpiece (57 min, $0.57) and track-4
   MP4 re-register on V2 from existing ciphertext/hash if server record
   verifies, else fresh upload. Old copies stay playable legacy only if
   app keeps legacy read path; they are not entry keys on V2.
3. **Recipient pattern:** default plain gift = pending-key; after recipient
   uploads their one collection file, basic sync auto-anchors behind scenes.
   Anchored gift only when recipient pattern is already known/trusted.
   No public pattern-exchange UI in V2 launch (avoids pattern harvesting).
4. **Entry gate:** register workpiece on V2, artist bulk-mints key deck
   (10 = $0.10), then `setEntryGate(trackId)` once, set Worker
   `ENTRY_TRACK_ID` to that id, creator wallet sole bypass.
5. **Batch ceiling / app cap:** V2 `MAX_BATCH=10,000` is mint-quote/bulk
   headroom only. App `APP_MAX_BATCH=100` is the only user-facing batch and
   checkout cap until a later revenue/operations unlock. Send, anchor,
   campaign settlement, and collection paging stay operationally capped at
   100. Local measurement at 100 copies was ~15.96M gas (~159k/copy); at
   325 gwei and POL $0.056, gas was about one-third of artist mint fees
   ($0.29 gas vs $1.00 fees at 100; estimate, not guarantee). Extrapolated
   10,000-copy single-call gas (~1.59B) will exceed ordinary Polygon block
   and wallet/RPC limits, so unlocking above 100 requires chunked,
   resumable app orchestration, indexer/scan-cap work, live gas estimation,
   and a separate decision — never just raising the UI number.
6. **Audit/source verify:** Exodus uniform-key review reconsidered
   2026-12-24 (docs/rebuild/UNIFORM-KEY-RECONSIDERED.md: PendingKey/
   Revoked states, key-file epoch+checksum, receipt truth; same-hash
   rejected, per-token lines kept) + PolygonScan Standard-JSON verify same day for
   RegistryV2, CampaignsV2, storage/identity if deployed; Sourcify too.
   Compiler solc 0.8.24, optimizer 200, viaIR, Cancun (foundry.toml).

## Exact deploy contents (when word is given)
Contracts, in order, Polygon mainnet, deployer = owner wallet:
1. `BoltedAudioValueRegistryV2(usdc, FeeSchedule(10000×5), 450000) [no treasury arg: owner/treasury pinned CREATOR]` (no WOTS verifier contract — anchor proof is local-only, signature never on-chain)
   - usdc = native Polygon USDC `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359`
   - treasury = pay wallet `0x118Fc9f45223FF1D2a0D4631E141938b2160BB27`
   - fees all $0.01 (pin fee $0.01); `minPinPrice=450000` locked:
     minimum price $0.45 across board (45 min × $0.01/min). Constructor
     rejects any other floor; create/set-price/pin/campaign enforce it.
2. `BoltedCommissionCampaignsV2(registryV2)`
3. `registry.setCommissionRouter(campaignsV2)` (initial set; later rotation timelocked 2 days). Owner should be multisig; two-step owner transfer.
4. Optional, separate word: `BavStorageLedger(usdc, pricePerByteYear,
   graceSeconds)` + `BavProfileIdentity()` — storage price must encode
   Mr Redd ruling4 simulation arg: `BavStorageLedger(usdc, 9, 7776000)` — pricePerByteYear=9 scaled by PRICE_SCALE=20000, exact $0.45/GB/year (1,000,000,000 bytes -> 450,000 micro-USDC; 10MB -> 4,500). Upfront wallet prepay per entry; each prepay/top-up is a continuous vesting addition. Ledger has NO top-up mandate: mandate requirement = wallet-level bounded cap + expiry + revocable (session-key/allowance), never unlimited approve, no custody; until that exists top-up is payer-initiated prepay only.
5. Register workpiece + MP4, mint deck, `setEntryGate`, pin first copies.
App/server flip, same release:
- `app/index.html`: `CONTRACT_ADDRESS`=V2, `REGISTRY_V2=true`, campaigns
  address V2, entry price/minutes match registered workpiece ($0.57/57).
- Worker vars: `BAV_ADDRESS`=V2, `ENTRY_TRACK_ID`=V2 workpiece id,
  `ENTRY_CREATOR_WALLET` unchanged; bindings DB/MEDIA/MEDIA_R2 unchanged;
  server-key fingerprint must read back unchanged before/after.
- README deployed wording + catalog pin (registry, chainId, feeVersion).

## Pre-deploy checklist
- [ ] E2E staging green + full Foundry/app/Worker suites (reconsidered
      run recorded exodus-reconsidered.md; rerun at exact deploy commit)
- [ ] Browser staging: real upload→register→mint→play→gift on local/fork
- [ ] Exodus re-review of fix-first commit (paid playback, vesting storage, governance, indexes, self-dealing, badge, anchor proof, sync consent, resume binding)
- [ ] Storage/identity in or out decided (pin/min price locked $0.45)
- [ ] Deployer/treasury/creator wallets confirmed; POL+USDC balances read
- [ ] Standard-JSON packs generated from exact commit; verify same day
- [ ] Rollback: app/server vars revert to legacy; V2 gate stays dormant
      until deck minted; no funds move in rollback
- [ ] Mr. Redd exact deploy word naming contracts above

## Known gaps not solved by deploying
Recipient-pattern exchange UI, indexer beyond scan cap, chargeback/card
rails, hot-wallet/GPay/vault (back-burner), canonical legacy proof,
mobile MetaMask matrix, corrupt-piece scrub in live Worker.
