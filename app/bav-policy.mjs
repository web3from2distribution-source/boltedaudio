// BAV policy rulings 7-8, 41C, 43A (Mr. Redd, 2026-12-25).
// Pure logic, no custody: reserve balances stay in the user's wallet;
// this module only decides whether the app may operate.

export const RESERVE_USDC_MIN = 500_000n; // 0.50 USDC (6dp); must stay ABOVE
export const RESERVE_POL_MIN = 3_000_000_000_000_000_000n; // 3 POL (18dp)
export const CAMPAIGNS_ENABLED = false; // 41C: resale/P2P is the commission

/**
 * Rulings 7-8 reserve state.
 * - "open":     USDC > 0.50 and POL > 3 — normal operation.
 * - "last-tx":  neither below its minimum and at least one exactly at
 *               it, last transaction not yet used — ONE more app
 *               transaction, then mandatory top-up lock.
 * - "locked":   either below minimum, or last transaction already used
 *               at the exact minimum. All app functions lock until the
 *               wallet is topped up above both minimums. Swapping in
 *               MetaMask stays fully functional; BAV holds no tokens.
 */
export function reserveState(usdcBalance, polBalance, lastTxUsed) {
  const usdc = BigInt(usdcBalance), pol = BigInt(polBalance);
  if (usdc > RESERVE_USDC_MIN && pol > RESERVE_POL_MIN)
    return { state: "open", canTransact: true, topUpRequired: false };
  if (usdc < RESERVE_USDC_MIN || pol < RESERVE_POL_MIN)
    return { state: "locked", canTransact: false, topUpRequired: true,
      reason: "below-minimum" };
  // At least one balance is exactly at its minimum, neither below.
  if (!lastTxUsed)
    return { state: "last-tx", canTransact: true, topUpRequired: false,
      reason: "exact-minimum-one-last-transaction" };
  return { state: "locked", canTransact: false, topUpRequired: true,
    reason: "last-transaction-used" };
}

/** Top-up above BOTH minimums is the only unlock; it also re-arms the
 *  one-last-transaction allowance for a future exact-minimum landing. */
export function reserveClearsLastTx(usdcBalance, polBalance) {
  return BigInt(usdcBalance) > RESERVE_USDC_MIN &&
    BigInt(polBalance) > RESERVE_POL_MIN;
}

/**
 * Ruling 43A fiat escrow: crypto settles instantly (final, no
 * chargeback). Fiat windows (Stripe/PayPal/Plaid/card) hold proceeds
 * in escrow until the provider dispute window closes; a chargeback
 * inside the window refunds from escrow, never from the artist after
 * release. Launch ruled crypto-only (Mr. Redd, 2026-12-27): no fiat
 * window is wired, the escrow stub stays dormant, and a fiat provider
 * is NOT a launch blocker. This remains the binding release rule any
 * future window must implement before it may settle a sale.
 */
export const LAUNCH_PAYMENT_MODE = "crypto-only";
export const FIAT_LAUNCH_BLOCKER = false;
export const FIAT_RAILS = ["stripe", "paypal", "plaid", "card"];
/** Operator-set dispute windows (seconds) a fiat window must
 *  escrow for before release. Defaults are conservative planning
 *  values, NOT provider terms: the operator must confirm each
 *  provider's actual dispute window at integration and may only
 *  lengthen, never shorten below the provider window. No fiat
 *  window is wired (no provider account); checkout fails closed. */
export const FIAT_DISPUTE_WINDOWS = {
  stripe: 120 * 86400, paypal: 180 * 86400,
  plaid: 60 * 86400, card: 120 * 86400
};
export const FIAT_WINDOWS_WIRED = false;
/** Escrow state for one fiat sale: held -> released (window closed,
 *  no chargeback) or held -> refunded (chargeback inside window,
 *  from escrow only). Released is terminal: a later chargeback is
 *  the provider/platform's loss, never clawed from the artist. */
export function escrowState({ rail, paidAt, now, chargebackAt = null,
  disputeWindowSeconds }) {
  if (rail === "crypto")
    return { state: "released", reason: "crypto-final" };
  if (!FIAT_RAILS.includes(rail))
    return { state: "held", reason: "unknown-rail" };
  const window = disputeWindowSeconds ?? FIAT_DISPUTE_WINDOWS[rail];
  if (chargebackAt !== null && chargebackAt < paidAt + window)
    return { state: "refunded", reason: "chargeback-in-escrow" };
  if (now < paidAt + window)
    return { state: "held", reason: "dispute-window-open",
      releaseAt: paidAt + window };
  return { state: "released", reason: "dispute-window-closed" };
}
export function escrowRelease({ rail, paidAt, now, disputeWindowSeconds,
  chargeback }) {
  if (rail === "crypto")
    return { release: true, refund: false, reason: "crypto-final" };
  if (!FIAT_RAILS.includes(rail))
    return { release: false, refund: false, reason: "unknown-rail" };
  if (chargeback)
    return { release: false, refund: true, reason: "chargeback-in-escrow" };
  if (now < paidAt + disputeWindowSeconds)
    return { release: false, refund: false, reason: "dispute-window-open" };
  return { release: true, refund: false, reason: "dispute-window-closed" };
}

/**
 * Living-work rulings 1-4 (Mr. Redd, 2026-12-26).
 * 1A existing owners gain additions free; 2B creator may replace a
 * part (newest plays, history kept, no silent deletion); 3A+C parts
 * play in creator order, shuffle/repeat allowed, buyer cannot
 * reorder; 4C creator resets prospective price, floor is $0.45 and
 * one penny per current minute, existing owners never pay again.
 */
export const LIVING_MIN_MINUTES = 45;
export const LIVING_PENNY_USDC = 10_000n; // $0.01 in USDC base units
export function livingPriceFloor(totalMinutes) {
  const minutes = BigInt(totalMinutes);
  const byMinutes = minutes * LIVING_PENNY_USDC;
  return byMinutes > 450_000n ? byMinutes : 450_000n;
}
export function livingPriceOk(price, totalMinutes) {
  return BigInt(price) >= livingPriceFloor(totalMinutes);
}
/** Creator order is the default sequence. Shuffle returns a playback
 * order only — it never edits the registry order. */
export function sequenceOrder(partCount, shuffle = false, random = Math.random) {
  const order = Array.from({ length: Math.max(0, Math.floor(partCount) || 0) },
    (_, i) => i);
  if (shuffle) {
    for (let i = order.length - 1; i > 0; i--) {
      const j = Math.floor(random() * (i + 1));
      [order[i], order[j]] = [order[j], order[i]];
    }
  }
  return order;
}
/** Next position in a playback order. repeat: "off" | "all" | "one". */
/** Living-work rulings 5B/6B/7A (Mr. Redd, 2026-12-26): sample and
 * cover/tracklist may update, every change in public history (5B
 * supersedes ruling 54 sample-lock); creator pays added storage,
 * buyers/existing owners never do. Quote = 1 year at unified
 * $0.45/GB-year (Mr. Redd 2026-12-27; ruling 76), residual 3 parity:
 * rounded up to whole decimal MB x 450 micro-USDC, $0.01 minimum —
 * identical to BavStorageLedger.quotePrepay(bytes, 1), escrowed there. */
export function storageQuoteUsdc(storageBytes) {
  const bytes = BigInt(storageBytes);
  if (bytes <= 0n || bytes > 1_000_000_000_000n)
    throw new Error("storageBytes must be 1..1e12");
  const mb = (bytes + 999_999n) / 1_000_000n;
  const amt = mb * 450n;
  return amt < 10_000n ? 10_000n : amt;
}
/** Ruling 17A notify: owners are notified when workVersion moves. */
export function shouldNotifyWorkUpdate(seenVersion, currentVersion) {
  return Number(currentVersion) > Number(seenVersion);
}
/** Ruling 18B encrypted offline: offline cache may hold ONLY the
 * encrypted .boltenc container — never plaintext, never a raw track
 * key. Playback still needs the bound stream/key ceremony online. */
export function offlineCacheOk(uri, hasRawKey) {
  return !hasRawKey && /\.boltenc($|\?)/i.test(String(uri || ""));
}
export function nextSequencePosition(position, orderLength, repeat = "off") {
  if (orderLength <= 0) return -1;
  if (repeat === "one") return position;
  if (position + 1 < orderLength) return position + 1;
  return repeat === "all" ? 0 : -1;
}

/** Mr. Redd 2026-12-27: storage grace 90 days after paidUntil
 * (Active -> Grace -> ExportOnly, never delete committed media);
 * platform owner is a 2-of-3 multisig. Signer/Safe addresses recorded in deploy/owner-config.json; Safe supplied 2026-12-29, unverified
 * placeholders in deploy/owner-config.json — never invented here. */
export const STORAGE_GRACE_DAYS = 90;
export const STORAGE_GRACE_SECONDS = 90 * 86400;
export const OWNER_MULTISIG_THRESHOLD = 2;
export const OWNER_MULTISIG_SIGNERS = 3;
export const STORAGE_LEDGER_DEPLOY_WITH_BAV = true; // ruled 2026-12-27
export function storageStateAt(paidUntil, now) {
  if (now <= paidUntil) return "Active";
  if (now <= paidUntil + STORAGE_GRACE_SECONDS) return "Grace";
  return "ExportOnly";
}
