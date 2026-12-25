export const CANON = {
  MAX_MASTER_PLAIN_BYTES: 2 * 1024 * 1024 * 1024, // 2 GiB plaintext cap (see docs/05: "2 GB" pinned to GiB)
  MAX_SAMPLE_PLAIN_BYTES: 100 * 1024 * 1024,      // 100 MiB
  PIECE_PLAIN_BYTES: 5 * 1024 * 1024,             // 5 MiB, .boltenc v2
  HEADER_BYTES: 64, TAG_BYTES: 16, SIZING: 1,
  SIG_WINDOW_SECONDS: 300,        // fresh wallet signature acceptance window
  SIG_SKEW_SECONDS: 60,
  NONCE_RETENTION_SECONDS: 300 + 60 + 60, // window+skew+margin; replay store TTL
  PLAY_SESSION_TTL_SECONDS: 600,  // matches public default 10 min
  UPLOAD_SESSION_TTL_SECONDS: 2 * 3600,
  COMMIT_LEASE_SECONDS: 120,     // stale COMMITTING claim may be taken over after this
  HEARTBEAT_SECONDS: 15,
  COMMIT_CLIENT_TIMEOUT_MS: 30_000,
  STATUS_POLL_BASE_MS: 2_000, STATUS_POLL_MAX_MS: 15_000,
  ORPHAN_GRACE_SECONDS: 48 * 3600,
  LIFECYCLE_ABORT_DAYS: 7,
} as const;

export function totalPieces(plainBytes: number): number {
  const P = CANON.PIECE_PLAIN_BYTES, first = P - CANON.HEADER_BYTES;
  if (plainBytes <= first) return 1;
  return 1 + Math.ceil((plainBytes - first) / P);
}
export function piecePlainLen(plainBytes: number, i: number): number {
  const P = CANON.PIECE_PLAIN_BYTES, first = P - CANON.HEADER_BYTES;
  if (i === 0) return Math.min(plainBytes, first);
  const off = first + (i - 1) * P;
  return Math.max(0, Math.min(P, plainBytes - off));
}
// Wire/storage length of part i. Non-trailing parts are all PIECE+TAG (R2 10048 rule).
export function partLen(plainBytes: number, i: number): number {
  return (i === 0 ? CANON.HEADER_BYTES : 0) + piecePlainLen(plainBytes, i) + CANON.TAG_BYTES;
}
export function containerBytes(plainBytes: number): number {
  return plainBytes + CANON.HEADER_BYTES + CANON.TAG_BYTES * totalPieces(plainBytes);
}
export function capCheck(role: "master" | "sample", plainBytes: number): string | null {
  if (!Number.isSafeInteger(plainBytes) || plainBytes <= 0) return "BAD_SIZE";
  const cap = role === "master" ? CANON.MAX_MASTER_PLAIN_BYTES : CANON.MAX_SAMPLE_PLAIN_BYTES;
  return plainBytes > cap ? "OVER_CAP" : null;
}
// Canonical signed messages. Byte-identical on Worker and Node (Issue 6).
export const msg = {
  uploadSession: (w: string, role: string, contentHash: string, plainBytes: number, nonce: string, exp: number) =>
    `BAV-UPLOAD-SESSION-v1\nwallet=${w.toLowerCase()}\nrole=${role}\ncontentHash=${contentHash.toLowerCase()}\nplainBytes=${plainBytes}\nnonce=${nonce}\nexp=${exp}`,
  play: (w: string, tokenId: string, nonce: string, exp: number) =>
    `BAV-PLAY-v1\nwallet=${w.toLowerCase()}\ntokenId=${tokenId}\nnonce=${nonce}\nexp=${exp}`,
  sample: (w: string, trackId: string, nonce: string, exp: number) =>
    `BAV-SAMPLE-v1\nwallet=${w.toLowerCase()}\ntrackId=${trackId}\nnonce=${nonce}\nexp=${exp}`,
};
// Deterministic idempotency keys: same intent -> same key, any tab, any retry.
export async function idemKey(parts: string[]): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(parts.join("|")));
  return [...new Uint8Array(buf)].map(b => b.toString(16).padStart(2, "0")).join("");
}
export const sessionIdem = (w: string, role: string, ch: string, n: number) =>
  idemKey(["bav-session", w.toLowerCase(), role, ch.toLowerCase(), String(n)]);
export const commitIdem = (w: string, role: string, ch: string, cipherHash: string, pieces: number) =>
  idemKey(["bav-commit", w.toLowerCase(), role, ch.toLowerCase(), cipherHash.toLowerCase(), String(pieces)]);
export const ERR = ["BAD_SIZE","OVER_CAP","BAD_SIG","SIG_EXPIRED","NONCE_REPLAY","NO_PROFILE",
  "SESSION_EXPIRED","SESSION_SCOPE","ALREADY_COMMITTED","COMMITTING","ABORTED","EXPIRED",
  "PART_SIZE","PART_MISSING","HEADER_MISMATCH","HASH_MISMATCH","NOT_OWNER","CANNOT_PLAY",
  "URI_BINDING","KEY_BINDING","DUPLICATE_TAB","PENDING_TX"] as const;
export type BavErr = typeof ERR[number];
