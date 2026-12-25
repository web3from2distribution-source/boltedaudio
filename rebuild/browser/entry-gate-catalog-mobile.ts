// Entry gate authority matrix (11), catalog chain truth (21,23),
// mobile/MetaMask prompt sequencing (26). INTEGRATE: wallet provider +
// indexer transport are existing app code.
export type Actor = "creator" | "owner" | "gifted-owner" | "non-holder" | "masterkey" | "anonymous";
export type Action = "enter" | "sample" | "play-full" | "mint" | "pin" | "gift" | "download-key";
/** Default-deny matrix. D-ENTRY-MASTERKEY: masterkey = break-glass only,
 *  scoped, expiring, logged; it never silently equals ownership. Creator
 *  bypass covers own-track sample/mint pricing, NOT other artists' tracks. */
export function entryDecision(actor: Actor, action: Action, ownTrack: boolean):
  { allow: boolean; reason: string } {
  if (actor === "anonymous") return { allow: action === "enter", reason: "browse only; connect wallet for more" };
  if (actor === "masterkey")
    return { allow: action === "enter" || action === "sample",
      reason: "D-ENTRY-MASTERKEY: masterkey does not unlock full play/key by default" };
  if (action === "play-full" || action === "download-key")
    return (actor === "owner" || actor === "gifted-owner" || (actor === "creator" && ownTrack))
      ? { allow: true, reason: "owner + profile + matched anchor still checked on-chain/server" }
      : { allow: false, reason: "ENTRY_DENIED: full play needs an owned, anchored copy" };
  if (action === "sample")
    return { allow: true, reason: ownTrack && actor === "creator" ? "creator free sample (code 1)" : "once per wallet/track, then ALREADY_HEARD (code 2)" };
  if (action === "gift" || action === "pin")
    return (actor === "owner" || actor === "gifted-owner" || actor === "creator")
      ? { allow: true, reason: "owner decision alone; anchor clears on transfer" }
      : { allow: false, reason: "ENTRY_DENIED: only the token owner can pin/gift" };
  return { allow: true, reason: "profile is free; mint quote binds identity" };
}
// ---- Catalog: chain is truth, index is a cache with a freshness proof ----
export interface CatalogPin { registry: string; chainId: number; feeVersion: number; }
export function catalogFreshness(pin: CatalogPin, seen: CatalogPin & { block: number },
  chainHeadBlock: number, maxLagBlocks = 64): { ok: boolean; error?: string } {
  if (seen.registry.toLowerCase() !== pin.registry.toLowerCase() || seen.chainId !== pin.chainId)
    return { ok: false, error: "WRONG_REGISTRY: catalog is reading a different registry/chain — do not buy from it" };
  if (seen.feeVersion !== pin.feeVersion)
    return { ok: false, error: "CATALOG_STALE: fee version mismatch" };
  if (chainHeadBlock - seen.block > maxLagBlocks)
    return { ok: false, error: `CATALOG_STALE: indexer ${chainHeadBlock - seen.block} blocks behind` };
  return { ok: true };
}
/** Tracklist privacy (23): on-chain fields are public forever. The app must
 *  not promise a private tracklist unless titles/descriptions live in the
 *  encrypted/private layer below; cover/sample/ownership leak by design. */
export const TRACKLIST_LEAKAGE = [
  "Public on-chain: artist address, price, contentHash, media/sample/cover URIs, frozen/delisted, token owners, pins.",
  "Not in token metadata (keep it so): plaintext media URI, track key, WOTS line.",
  "Private-tracklist option D-TRACKLIST: title/description encrypted to buyers; catalog shows cover + artist + price only pre-purchase.",
  "UI must label: 'track existence, cover, sample and ownership are public on Polygon.'",
] as const;
// ---- Mobile wallet prompts (26): one prompt per intent, recoverable ----
export const MOBILE_PROMPT_PLAN = [
  "Connect -> chain switch to Polygon (137) -> (allowance only if insufficient) -> action tx. Never stack prompts.",
  "Show quote receipt (gross/received/net + gas separate) BEFORE the MetaMask prompt; expiry countdown on quote.",
  "Deep-link return: persist pending intent (intentKey+txHash) before prompting; on return, reconcile receipt, never re-prompt same intent.",
  "Wallet switch mid-flow: abort intent, re-run alignment + quote for the new wallet, say why.",
  "Background tab / storage eviction: resume store is wrapped-only; eviction = re-select file + hash verify, not data loss of committed media.",
  "Fallbacks: no Web Locks -> lease+fencing; no Service Worker -> Blob path with lower size claim stated.",
  "Test matrix: iOS Safari + MetaMask in-app, Android Chrome + MetaMask, desktop injected; each: connect/switch/mint/sample/play/gift/background-return.",
] as const;
export function promptSequence(needsAllowance: boolean, wrongChain: boolean): string[] {
  return ["connect", ...(wrongChain ? ["switch-chain-137"] : []),
    ...(needsAllowance ? ["approve-usdc-exact-total"] : []), "action-tx"];
}
