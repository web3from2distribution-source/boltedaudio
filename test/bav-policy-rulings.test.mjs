// Rulings 7-8 reserve, 41C campaigns off, 43A fiat escrow.
import assert from "node:assert";
import fs from "node:fs";
import { reserveState, reserveClearsLastTx, escrowRelease, escrowState,
  FIAT_DISPUTE_WINDOWS, FIAT_WINDOWS_WIRED,
  LAUNCH_PAYMENT_MODE, FIAT_LAUNCH_BLOCKER, STORAGE_LEDGER_DEPLOY_WITH_BAV,
  CAMPAIGNS_ENABLED, RESERVE_USDC_MIN, RESERVE_POL_MIN }
  from "../app/bav-policy.mjs";

let passed = 0;
const ok = (n, c) => { assert(c, n); passed++; console.log("ok -", n); };
const U = RESERVE_USDC_MIN, P = RESERVE_POL_MIN;

ok("7 open above both minimums",
  reserveState(U + 1n, P + 1n, false).state === "open");
ok("8 exact USDC minimum = one last tx",
  reserveState(U, P + 1n, false).state === "last-tx");
ok("8 exact POL minimum = one last tx",
  reserveState(U + 1n, P, false).state === "last-tx");
ok("8 both exact = one last tx",
  reserveState(U, P, false).state === "last-tx");
ok("8 last tx used at exact minimum = locked top-up",
  reserveState(U, P, true).state === "locked" &&
  reserveState(U, P, true).topUpRequired === true);
ok("8 below either minimum = locked immediately",
  reserveState(U - 1n, P + 1n, false).state === "locked" &&
  reserveState(U + 1n, P - 1n, false).state === "locked");
ok("8 exact + below = locked, no last tx",
  reserveState(U, P - 1n, false).state === "locked");
ok("8 top-up above both clears/re-arms",
  reserveClearsLastTx(U + 1n, P + 1n) &&
  !reserveClearsLastTx(U, P + 1n) && !reserveClearsLastTx(U + 1n, P));

ok("41C campaigns disabled", CAMPAIGNS_ENABLED === false);
const app = fs.readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
ok("41C app: no campaigns tab, router never wired, resale is commission",
  !app.includes('<button data-tab="campaigns">') &&
  app.includes("const CAMPAIGNS_ENABLED = false") &&
  app.includes("const campaignsDeployed = false") &&
  app.includes("resale/P2P is the commission sale"));
ok("7-8 app: reserve gate, mandatory top-up, MetaMask swap, no custody",
  app.includes("refreshReserveGate") &&
  app.includes("Mandatory top-up") &&
  app.includes("Swapping in MetaMask is fully functional") &&
  app.includes("Bolted holds none of your tokens") &&
  app.includes("consumeReserveLastTxIfNeeded"));

ok("43A crypto settles instantly",
  escrowRelease({ rail: "crypto", paidAt: 0, now: 0,
    disputeWindowSeconds: 999, chargeback: false }).release === true);
for (const rail of ["stripe", "paypal", "plaid", "card"]) {
  assert(escrowRelease({ rail, paidAt: 100, now: 150,
    disputeWindowSeconds: 100, chargeback: false }).release === false, rail);
  assert(escrowRelease({ rail, paidAt: 100, now: 200,
    disputeWindowSeconds: 100, chargeback: false }).release === true, rail);
  const cb = escrowRelease({ rail, paidAt: 100, now: 150,
    disputeWindowSeconds: 100, chargeback: true });
  assert(cb.release === false && cb.refund === true, rail + " chargeback");
}
passed++; console.log("ok - 43A fiat escrow holds, releases, chargeback refunds");
ok("43A unknown rail never releases",
  escrowRelease({ rail: "wire", paidAt: 0, now: 10 ** 9,
    disputeWindowSeconds: 0, chargeback: false }).release === false);

ok("43A escrowState held/released/refunded, released terminal",
  escrowState({ rail: "stripe", paidAt: 0, now: 10 }).state === "held" &&
  escrowState({ rail: "stripe", paidAt: 0,
    now: FIAT_DISPUTE_WINDOWS.stripe }).state === "released" &&
  escrowState({ rail: "paypal", paidAt: 0, now: 10,
    chargebackAt: 5 }).state === "refunded" &&
  escrowState({ rail: "paypal", paidAt: 0,
    now: FIAT_DISPUTE_WINDOWS.paypal + 10,
    chargebackAt: FIAT_DISPUTE_WINDOWS.paypal + 5 }).state === "released" &&
  escrowState({ rail: "crypto", paidAt: 0, now: 0 }).state === "released" &&
  FIAT_WINDOWS_WIRED === false);
ok("crypto-only launch ruled: fiat dormant, not a blocker",
  LAUNCH_PAYMENT_MODE === "crypto-only" &&
  FIAT_LAUNCH_BLOCKER === false &&
  fs.readFileSync("deploy/V2-DEPLOYMENT-DIRECTIONS.md","utf8")
    .includes("Fiat is NOT a launch blocker") &&
  fs.readFileSync("docs/POLICY-UNDECIDED.md","utf8")
    .includes("Fiat provider is not a blocker") &&
  fs.readFileSync("app/index.html","utf8")
    .includes("crypto-only at launch"));

ok("storage ledger deploys with BAV ruled", STORAGE_LEDGER_DEPLOY_WITH_BAV===true && fs.readFileSync("deploy/V2-DEPLOYMENT-DIRECTIONS.md","utf8").includes("DEPLOYS WITH BAV"));
console.log(`bav-policy-rulings: ${passed} passed`);

// Living-work rulings 1-4 policy helpers.
{
  const { livingPriceFloor, livingPriceOk, sequenceOrder,
    nextSequencePosition, storageQuoteUsdc, shouldNotifyWorkUpdate,
    offlineCacheOk, STORAGE_GRACE_DAYS, STORAGE_GRACE_SECONDS,
    OWNER_MULTISIG_THRESHOLD, OWNER_MULTISIG_SIGNERS, storageStateAt } =
    await import("../app/bav-policy.mjs");
  assert.equal(livingPriceFloor(45), 450_000n, "45min floor $0.45");
  assert.equal(livingPriceFloor(57), 570_000n, "57min floor $0.57");
  assert.equal(livingPriceFloor(67), 670_000n, "grown work floor follows minutes");
  assert.ok(livingPriceOk(2_000_000n, 67), "creator may price above floor");
  assert.ok(!livingPriceOk(669_999n, 67), "below penny floor refused");
  assert.deepEqual(sequenceOrder(4), [0, 1, 2, 3], "creator order default");
  const shuffled = sequenceOrder(4, true, () => 0);
  assert.deepEqual([...shuffled].sort(), [0, 1, 2, 3], "shuffle is permutation only");
  assert.equal(nextSequencePosition(0, 3, "off"), 1);
  assert.equal(nextSequencePosition(2, 3, "off"), -1, "repeat off ends");
  assert.equal(nextSequencePosition(2, 3, "all"), 0, "repeat all wraps");
  assert.equal(nextSequencePosition(1, 3, "one"), 1, "repeat one stays");
  // Residual 3 parity: MB-ceil x 450, $0.01 min == ledger quotePrepay(b,1).
  assert.equal(storageQuoteUsdc(1), 10_000n, "min $0.01");
  assert.equal(storageQuoteUsdc(1_000_000), 10_000n, "1MB min");
  assert.equal(storageQuoteUsdc(22_000_000), 10_000n, "22MB min edge");
  assert.equal(storageQuoteUsdc(22_000_001), 10_350n, "23MB above min");
  assert.equal(storageQuoteUsdc(23_000_001), 10_800n, "24MB ceil");
  assert.equal(storageQuoteUsdc(500_000_000), 225_000n, "0.5GB yr $0.225");
  assert.equal(storageQuoteUsdc(1_000_000_000), 450_000n, "1GB yr $0.45");
  assert.equal(storageQuoteUsdc(1_000_000_001), 450_450n, "1GB+1B MB-ceil");
  assert.throws(() => storageQuoteUsdc(0), "zero bytes refused");
  assert.throws(() => storageQuoteUsdc(1_000_000_000_001), ">1e12 refused");
  assert.ok(shouldNotifyWorkUpdate(2, 3), "17A version move notifies");
  assert.ok(!shouldNotifyWorkUpdate(3, 3), "17A same version silent");
  assert.ok(offlineCacheOk("https://x/a.boltenc", false), "18B encrypted cache");
  assert.ok(!offlineCacheOk("https://x/a.mp3", false), "18B plaintext refused");
  assert.ok(!offlineCacheOk("https://x/a.boltenc", true), "18B raw key refused");
  assert.equal(STORAGE_GRACE_DAYS,90); assert.equal(STORAGE_GRACE_SECONDS,7776000);
  assert.equal(OWNER_MULTISIG_THRESHOLD,2); assert.equal(OWNER_MULTISIG_SIGNERS,3);
  assert.equal(storageStateAt(1000,1000),"Active");
  assert.equal(storageStateAt(1000,1000+7776000),"Grace");
  assert.equal(storageStateAt(1000,1001+7776000),"ExportOnly");
  const cfg=JSON.parse(fs.readFileSync(new URL("../deploy/owner-config.json",import.meta.url),"utf8"));
  assert.equal(cfg.ownerMultisig.threshold,2); assert.equal(cfg.ownerMultisig.signers.length,3);
  assert.deepEqual(cfg.ownerMultisig.signers,["0x118Fc9f45223FF1D2a0D4631E141938b2160BB27", "0x12c1cb2e979DDcE21330B48bB11db8e62F417150", "0xa5aEe6680F78250833A474e86597e22463c8E581"]); assert.equal(cfg.attestorAddress,"0x1215E8828EDFAcd908e862Ca15965C6966EB836E"); assert.equal(cfg.ownerMultisig.safeAddress,"0xeEb96268A6343d15e15266F4A5D8A6CAFf88ad13"); assert.equal(cfg.reportedLibraryAddresses20261229_PROVEN_WRONG_DO_NOT_USE.BavCoreLib,"0xD7ACd2a9FD159E69Bb102A1ca21C9a3e3A5F771B"); assert.equal(cfg.reportedLibraryAddresses20261229_PROVEN_WRONG_DO_NOT_USE.QuoteLib,"0x7EF2e0048f5bAeDe046f6BF797943daF4ED8CB47"); assert.equal(cfg.reportedLibraryAddresses20261229_PROVEN_WRONG_DO_NOT_USE.ValidationLib,"0xDA0bab807633f07f013f94DD0E6A4F96F8742B53"); assert.equal(cfg.reportedLibraryAddresses20261229_PROVEN_WRONG_DO_NOT_USE.BavMoveLib,"0x358AA13c52544ECCEF6B0ADD0f801012ADAD5eE3"); assert.equal(cfg.reportedLibraryAddresses20261229_PROVEN_WRONG_DO_NOT_USE.BavTradeLib,"0xd2a5bC10698FD955D1Fe6cb468a17809A08fd005"); assert.deepEqual(cfg.notYetDeployed,["QuoteLib","ValidationLib","BavMoveLib","BavCoreLib","BavTradeLib","BavStorageLedger","BoltedAudioValueRegistryV2","BavProfileIdentity"]); assert.ok(cfg.status.includes("NO V2 library or contract is deployed")); assert.ok(cfg.optionA20261230_SUPERSEDED.includes("proven false"));
  console.log("living-work policy ok");
}
