// Reference sections: Node parity server (Issue 6). Worker is canonical;
// this implements the same contract. INTEGRATE into bav-key-server.mjs:
// replace v1-only upload/play paths; keep existing WOTS/chain alignment code.
// Storage: local parts dir OR R2 via S3 multipart — same validation either way.
import { createHmac, timingSafeEqual } from "node:crypto";
// INTEGRATE: import CANON/msg/capCheck/partLen from a JS build of shared/canonical.ts
const CANON = { SIG_WINDOW_SECONDS: 300, SIG_SKEW_SECONDS: 60, NONCE_RETENTION_SECONDS: 420,
  PLAY_SESSION_TTL_SECONDS: 600, UPLOAD_SESSION_TTL_SECONDS: 7200, COMMIT_LEASE_SECONDS: 120 };

export function checkSigWindow(issuedAt, exp, nowSec) {
  if (nowSec > exp + CANON.SIG_SKEW_SECONDS) return "SIG_EXPIRED";
  if (Math.abs(nowSec - issuedAt) > CANON.SIG_WINDOW_SECONDS + CANON.SIG_SKEW_SECONDS)
    return "SIG_EXPIRED";
  return null;
}
// Nonce store: persisted (file/SQLite), TTL = retention, record AFTER sig verifies.
export class NonceStore {
  constructor(persist) { this.map = new Map(); this.persist = persist; }
  use(nonce, nowSec) {
    for (const [k, v] of this.map) if (v < nowSec) this.map.delete(k);
    if (this.map.has(nonce)) return "NONCE_REPLAY";
    this.map.set(nonce, nowSec + CANON.NONCE_RETENTION_SECONDS);
    this.persist?.([...this.map]); return null;
  }
}
// Session HMAC: same claims/TTL/scope as Worker. Secret from env only, never logged.
export function mintSession(secret, scope, wallet, id, nowSec) {
  const ttl = scope === "upload" ? CANON.UPLOAD_SESSION_TTL_SECONDS : CANON.PLAY_SESSION_TTL_SECONDS;
  const claims = { scope, wallet: wallet.toLowerCase(), id, exp: nowSec + ttl,
    jti: globalThis.crypto.randomUUID() };
  const body = Buffer.from(JSON.stringify(claims)).toString("base64url");
  const sig = createHmac("sha256", secret).update(body).digest("base64url");
  return { token: `${body}.${sig}`, claims };
}
export function verifySession(secret, token, scope, nowSec) {
  const [body, sig] = String(token).split(".");
  if (!body || !sig) return { error: "SESSION_SCOPE" };
  const want = createHmac("sha256", secret).update(body).digest("base64url");
  if (sig.length !== want.length || !timingSafeEqual(Buffer.from(sig), Buffer.from(want)))
    return { error: "SESSION_SCOPE" };
  const claims = JSON.parse(Buffer.from(body, "base64url").toString());
  if (claims.exp < nowSec) return { error: "SESSION_EXPIRED" };
  if (claims.scope !== scope) return { error: "SESSION_SCOPE" };
  return { claims };
}
// Commit state machine: identical transitions/status to src/worker/worker.ts.
// INTEGRATE: db = SQLite with same unique (wallet,idempotency_key) + conditional
// UPDATE claim; parts validation via canonical partLen; manifest last; staging keys.
// Endpoints to expose identically: POST /uploadSession /uploadChunk /upload
// /uploadHeartbeat /uploadAbort, GET /uploadStatus /server-key, POST /play /sample.
