// Key-file alignment / recovery / explicit no-signature UX (layout 6,7,10).
// INTEGRATE: key-file parse/decrypt + chain reads are the app's existing
// code; this module is the state machine + blocking rules. No key material
// is logged, stored raw, or sent anywhere by this design.
export type LineState = "matched" | "missing" | "extra" | "pattern-mismatched" | "revoked";
export interface TokenAlignment { tokenId: string; trackId: string; state: LineState; reason: string; }
export interface CollectionKeyFileSummary {
  fileName: string | null; fileSizeBytes: number | null; encrypted: boolean;
  wallet: string | null; lineCount: number;
  lastLock: { tokenId: string; trackId: string; action: string; at: string } | null;
  lines: { tokenId: string; trackId: string; patternHash: string; state: LineState }[];
}
export interface AlignmentReport {
  wallet: string; fileWallet: string | null; locked: boolean;
  tokens: TokenAlignment[]; canBuy: boolean; canPlay: boolean; canTransfer: boolean;
  blockers: string[]; // exact, user-visible; never a silent disabled button
}
export function alignmentReport(input: {
  wallet: string; fileWallet: string | null; locked: boolean;
  owned: { tokenId: string; trackId: string; anchor: string }[];
  fileLines: { tokenId: string; patternHash: string }[];
}): AlignmentReport {
  const blockers: string[] = [];
  const wallet = input.wallet.toLowerCase();
  if (!input.fileWallet) blockers.push("KEYFILE_MISSING: load your .bolt key file");
  else if (input.fileWallet.toLowerCase() !== wallet)
    blockers.push("KEYFILE_WALLET_MISMATCH: file belongs to a different wallet — switch wallet or load the matching file");
  if (input.locked) blockers.push("KEYFILE_LOCKED: unlock the key file with its passphrase");
  const byToken = new Map(input.fileLines.map(l => [l.tokenId, l.patternHash.toLowerCase()]));
  const ownedIds = new Set(input.owned.map(t => t.tokenId));
  const tokens: TokenAlignment[] = input.owned.map(t => {
    const line = byToken.get(t.tokenId);
    if (t.anchor === "0x" + "0".repeat(64))
      return { tokenId: t.tokenId, trackId: t.trackId, state: "missing" as const,
        reason: "no on-chain anchor — re-anchor from key file (Sync)" };
    if (!line) return { tokenId: t.tokenId, trackId: t.trackId, state: "missing" as const,
      reason: "owned on-chain, no line in key file — Sync/reprint or recovery" };
    if (line !== t.anchor.toLowerCase())
      return { tokenId: t.tokenId, trackId: t.trackId, state: "pattern-mismatched" as const,
        reason: "key-file line does not match on-chain anchor — do not play; re-anchor or restore correct file" };
    return { tokenId: t.tokenId, trackId: t.trackId, state: "matched" as const, reason: "aligned" };
  });
  for (const l of input.fileLines) if (!ownedIds.has(l.tokenId))
    tokens.push({ tokenId: l.tokenId, trackId: "?", state: "extra",
      reason: "line in file, token not owned by this wallet (transferred away or wrong wallet)" });
  const hardBlock = blockers.length > 0;
  const anyMatched = tokens.some(t => t.state === "matched");
  return { wallet, fileWallet: input.fileWallet, locked: input.locked, tokens,
    canBuy: !hardBlock, canPlay: !hardBlock && anyMatched, canTransfer: !hardBlock, blockers };
}
/** Mint/buy/send gate: presenting no signature is a named error, up front. */
export function requireSignatureLine(line: string | null | undefined, action: string): string {
  if (!line) throw new Error(`NO_WOTS_SIGNATURE: ${action} needs a .bolt line from your key file — nothing was sent`);
  return line;
}
/** Recovery plan (layout 10). Wallet ownership is the root; the file is not. */
export const RECOVERY_STEPS = [
  "1. Connect the owning wallet (ownership proof; no key file needed).",
  "2. App lists owned tokens + current anchors from chain (catalog truth).",
  "3. Generate a NEW seed/pattern set locally; never reuse a lost/stolen seed.",
  "4. revokeAnchor/anchorBatch (<=100/tx) to the new pattern hashes.",
  "5. Verify canPlayReason==OK per token, then reprint/export encrypted file.",
  "6. Old file/lines now fail key release (anchor mismatch) — say so in UI.",
  "Unrecoverable: lost wallet keys. Lost passphrase alone is recoverable by steps 1-5.",
  "Stolen file + passphrase: treat as compromised, run recovery immediately; until re-anchored, holder of the file may pass the WOTS check (wallet check still applies at key release).",
] as const;

/** One file per wallet: Sync rewrites this same collection file, adds/removes
 * lines, and auto-anchors behind the scenes. Display always names the file,
 * its size, last NFT lock used, and every WOTS line in the collection. */
export function collectionSummary(input: {
  fileName: string | null; fileSizeBytes: number | null; encrypted: boolean;
  wallet: string | null;
  lastLock: CollectionKeyFileSummary["lastLock"];
  report: AlignmentReport;
  fileLines: { tokenId: string; trackId: string; patternHash: string }[];
}): CollectionKeyFileSummary {
  const state = new Map(input.report.tokens.map(t => [t.tokenId, t.state]));
  return { fileName: input.fileName, fileSizeBytes: input.fileSizeBytes,
    encrypted: input.encrypted, wallet: input.wallet,
    lineCount: input.fileLines.length, lastLock: input.lastLock,
    lines: [...input.fileLines].sort((a,b)=>Number(a.tokenId)-Number(b.tokenId))
      .map(l => ({ ...l, state: state.get(l.tokenId) ?? "extra" })) };
}
