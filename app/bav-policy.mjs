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
 * release. No fiat window is wired yet — this is the binding release
 * rule any window must implement before it may settle a sale.
 */
export const FIAT_RAILS = ["stripe", "paypal", "plaid", "card"];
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
