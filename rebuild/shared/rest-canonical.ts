// BAV rest shared canonical values (layout 1-28 rest). INTEGRATE markers
// wire these into the real app/Worker/Node; nothing here is live.
// Public HEAD stated d095112f. Standing WOTS semantics unchanged.
export const REST = {
  FEE_VERSION: 2,
  CANON_FEE_USDC6: 10_000,          // $0.01, hard-pinned on-chain (D-FEE-PIN)
  MIN_PIN_USDC6: 10_000,            // D-PIN-FLOOR default
  QUOTE_TTL_SECONDS: 600,           // D-QUOTE-TTL
  MEDIA_TYPES: ["MP3", "MP4", "WAV"] as const,
  SAMPLE_CODE: { PAID_FIRST: 0, ARTIST_FREE: 1, ALREADY_HEARD: 2 } as const,
  PLAY_REASON: ["OK","PAUSED","NO_PROFILE","NOT_OWNER","NO_ANCHOR","FROZEN","DELISTED","NO_TOKEN"] as const,
  // D-RATE-* defaults (server-enforced, on-chain backstop for track create)
  RATE: {
    createTrackPerWalletDay: 20, uploadSessionPerWalletHour: 10,
    samplePerWalletHour: 60, playKeyPerWalletHour: 120,
    uploadBytesPerWalletDay: 4 * 1024 ** 3, catalogPerIpMinute: 300,
  },
  CHARGEBACK_HOLD_DAYS: 0,          // D-CHARGEBACK: 0 = USDC-only, no hold
  STORAGE_GRACE_DAYS: 90,           // D-STORAGE-GRACE
} as const;
export type BavRestErr =
  | "NO_WOTS_SIGNATURE" | "BAD_WOTS_LINE" | "DUPLICATE_WOTS_LINE"
  | "QUOTE_STALE" | "QUOTE_MISMATCH" | "EXPECTED_ID_MISMATCH"
  | "KEYFILE_MISSING" | "KEYFILE_LOCKED" | "KEYFILE_WALLET_MISMATCH"
  | "KEYFILE_EXTRA_LINES" | "KEYFILE_STALE" | "ENTRY_DENIED"
  | "CATALOG_STALE" | "WRONG_REGISTRY" | "RATE_LIMITED" | "QUOTA_EXCEEDED"
  | "MANIFEST_CORRUPT" | "PIECE_CORRUPT" | "CHARGEBACK_HELD" | "STORAGE_GRACE";
export const usd = (usdc6: number) => `$${(usdc6 / 1e6).toFixed(2)}`;
/** Gross/net receipt line (layout 1): gas is a separate POL line, never blended. */
export function mintReceiptLine(minterIsArtist: boolean, qty: number, priceUsdc6: number) {
  const artistAmt = minterIsArtist ? 0 : priceUsdc6 * qty;
  const treasuryAmt = REST.CANON_FEE_USDC6 * qty;
  const grossPaid = artistAmt + treasuryAmt, receivedBack = 0;
  return { artistAmt, treasuryAmt, grossPaid, receivedBack, netCost: grossPaid - receivedBack,
    label: `Paid ${usd(grossPaid)} · received back ${usd(receivedBack)} · net ${usd(grossPaid)} + POL gas (separate)` };
}
export function isCiphertextURI(uri: string): boolean {
  return uri.length > 0 && uri.length <= 512 && uri.endsWith(".boltenc")
    && (uri.startsWith("https://") || uri.startsWith("ipfs://"));
}
export function trackTruthError(t: { mediaType: string; contentHash: string;
  mediaURI: string; sampleURI: string; coverURI: string }): string | null {
  if (!(REST.MEDIA_TYPES as readonly string[]).includes(t.mediaType)) return "BAD_MEDIA_TYPE";
  if (!/^0x[0-9a-fA-F]{64}$/.test(t.contentHash) || /^0x0+$/.test(t.contentHash)) return "BAD_CONTENT_HASH";
  if (!isCiphertextURI(t.mediaURI)) return "BAD_MEDIA_URI";
  if (t.sampleURI && !isCiphertextURI(t.sampleURI)) return "BAD_SAMPLE_URI";
  if (!t.coverURI) return "COVER_REQUIRED";
  if (t.coverURI.endsWith(".boltenc")) return "BAD_COVER_URI";
  return null;
}
