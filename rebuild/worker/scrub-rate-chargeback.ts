// Manifest scrub/repair (18), rate/quota/attestation (20), chargeback
// escrow design (4), storage grace enforcement (5). INTEGRATE: R2/D1/cron
// bindings are the Worker's existing ones; pure logic below is sim-tested.
export interface Manifest { version: number; contentHash: string; plainBytes: number;
  pieces: { index: number; cipherHash: string; plainHash?: string }[];
  mediaType: string; committedAt: number; }
export type ScrubVerdict = "OK" | "PIECE_MISSING" | "PIECE_CORRUPT" | "MANIFEST_CORRUPT" | "REPAIRABLE_FROM_BAK";
export function scrubManifest(m: Manifest | null, present: Map<number, string>,
  bakPresent: Map<number, string>): { verdict: ScrubVerdict; badPieces: number[]; action: string } {
  if (!m || m.version < 1 || !m.contentHash || m.pieces.length === 0)
    return { verdict: "MANIFEST_CORRUPT", badPieces: [], action: "quarantine: no key release, alert, restore manifest from .bak/ledger record" };
  const bad: number[] = [], missing: number[] = [];
  for (const p of m.pieces) {
    const got = present.get(p.index);
    if (got === undefined) missing.push(p.index);
    else if (got.toLowerCase() !== p.cipherHash.toLowerCase()) bad.push(p.index);
  }
  const allBad = [...missing, ...bad];
  if (allBad.length === 0) return { verdict: "OK", badPieces: [], action: "attest stored (bytes+manifestHash) to ledger" };
  const repairable = allBad.every(i => {
    const bak = bakPresent.get(i); const want = m.pieces.find(p => p.index === i)?.cipherHash;
    return bak !== undefined && want !== undefined && bak.toLowerCase() === want.toLowerCase();
  });
  if (repairable) return { verdict: "REPAIRABLE_FROM_BAK", badPieces: allBad,
    action: "copy .bak pieces over primary, re-scrub, only then resume key release" };
  return { verdict: missing.length ? "PIECE_MISSING" : "PIECE_CORRUPT", badPieces: allBad,
    action: "quarantine track: no key/play, artist+owner notice, remedy path (docs layout 25)" };
}
// ---- Rate / quota: token bucket per (wallet,action) and per IP ----
export class TokenBucket {
  private state = new Map<string, { tokens: number; updatedAt: number }>();
  constructor(private limit: number, private windowSeconds: number) {}
  consume(key: string, nowSec: number, cost = 1): { allowed: boolean; retryAfterSeconds: number } {
    const s = this.state.get(key) ?? { tokens: this.limit, updatedAt: nowSec };
    const refill = ((nowSec - s.updatedAt) / this.windowSeconds) * this.limit;
    s.tokens = Math.min(this.limit, s.tokens + refill); s.updatedAt = nowSec;
    if (s.tokens < cost) { this.state.set(key, s);
      return { allowed: false, retryAfterSeconds: Math.ceil(((cost - s.tokens) / this.limit) * this.windowSeconds) }; }
    s.tokens -= cost; this.state.set(key, s);
    return { allowed: true, retryAfterSeconds: 0 };
  }
}
// ---- Chargeback (4): D-CHARGEBACK decides the rail first ----
// USDC on-chain transfer has no chargeback. IF card/off-chain payment is
// ever added: proceeds sit in escrow for the hold window, unlock is a
// revocable session (not the raw track key), and loss allocation is:
// buyer chargeback -> escrow clawback first -> artist/treasury pro-rata
// only after escrow exhausted -> buyer anchor/session revoked, token
// remedy per D-REMEDY. Repeat play after chargeback must fail key release.
export interface EscrowOrder { orderId: string; payer: string; payee: string;
  amount: number; releaseAt: number; state: "held" | "released" | "clawed-back"; }
export function chargebackDecision(order: EscrowOrder, nowSec: number, chargebackAmount: number):
  { fromEscrow: number; shortfall: number; revokeSession: boolean; action: string } {
  if (order.state === "held" && nowSec < order.releaseAt) {
    const fromEscrow = Math.min(order.amount, chargebackAmount);
    return { fromEscrow, shortfall: chargebackAmount - fromEscrow, revokeSession: true,
      action: "claw back from escrow, revoke play session/anchor check, artist not yet paid" };
  }
  return { fromEscrow: 0, shortfall: chargebackAmount, revokeSession: true,
    action: "already released: loss allocation D-CHARGEBACK-LOSS (artist/treasury pro-rata vs platform reserve) — must be decided before card rails launch" };
}
// ---- Storage grace gate (5): committed media is never deleted ----
export function storageGate(state: "Active" | "Grace" | "ExportOnly", committed: boolean):
  { canSell: boolean; canPlay: boolean; canDelete: boolean; notice: string } {
  if (!committed) return { canSell: false, canPlay: false, canDelete: true, notice: "staging only: sweep rules apply" };
  if (state === "Active") return { canSell: true, canPlay: true, canDelete: false, notice: "prepaid" };
  if (state === "Grace") return { canSell: true, canPlay: true, canDelete: false,
    notice: "STORAGE_GRACE: renew now; sales/play continue during grace (D-STORAGE-EXPIRY)" };
  return { canSell: false, canPlay: true, canDelete: false,
    notice: "ExportOnly: no new sales, existing owners keep play/export, media still never deleted" };
}
