// Reference sections: leader lock + commit polling (Issues 1-2).
// INTEGRATE: wire fetch base/headers to existing app; keep existing encrypt/uploadChunk code.
import { CANON, commitIdem } from "../shared/canonical";

export async function acquireLeader(contentHash: string): Promise<null | (() => void)> {
  const name = "bav-upload:" + contentHash.toLowerCase();
  if ((navigator as any).locks) {
    return new Promise(resolve => {
      (navigator as any).locks.request(name, { ifAvailable: true }, async (lock: any) => {
        if (!lock) return resolve(null); // follower: read-only status UI
        let release!: () => void;
        const held = new Promise<void>(r => (release = r));
        resolve(() => release());
        await held; // hold until caller releases / tab dies (auto-release)
      });
    });
  }
  return acquireLeaseFallback(name); // localStorage lease + fencing (see docs/02)
}
function acquireLeaseFallback(name: string): null | (() => void) {
  const tabId = crypto.randomUUID(), key = "lease:" + name;
  const cur = JSON.parse(localStorage.getItem(key) || "null");
  if (cur && Date.now() - cur.heartbeatAt < 15_000 && cur.tabId !== tabId) return null;
  const fencing = (cur?.fencing ?? 0) + 1;
  const write = () => localStorage.setItem(key, JSON.stringify({ tabId, fencing, heartbeatAt: Date.now() }));
  write(); const iv = setInterval(write, 5_000);
  return () => { clearInterval(iv); const c = JSON.parse(localStorage.getItem(key) || "null");
    if (c?.tabId === tabId) localStorage.removeItem(key); };
}

const sleep = (ms: number) => new Promise(r => setTimeout(r, ms));
export async function commitWithRecovery(api: any, s: any, onState: (x: string) => void) {
  const key = await commitIdem(s.wallet, s.role, s.contentHash, s.ciphertextHash, s.totalPieces);
  let backoff = CANON.STATUS_POLL_BASE_MS;
  for (;;) { // bounded by session expiry, checked via status
    try {
      const ctl = new AbortController();
      const t = setTimeout(() => ctl.abort(), CANON.COMMIT_CLIENT_TIMEOUT_MS);
      const r = await api.post("/upload", { uploadId: s.uploadId },
        { headers: { "Idempotency-Key": key }, signal: ctl.signal });
      clearTimeout(t);
      if (r.status === 200) return r.body;            // committed or alreadyDone
      if (r.status === 202) onState("COMMITTING");    // poll below
      else if (r.body?.error === "ABORTED") throw new Error("ABORTED");
    } catch (e: any) {
      if (e?.message === "ABORTED") throw e;
      onState("COMMIT_UNKNOWN_POLLING"); // timeout != failure: never re-upload pieces
    }
    const st = await api.get(`/uploadStatus?uploadId=${s.uploadId}`);
    if (st.state === "COMMITTED") return { ...st.committed, alreadyDone: true };
    if (st.state === "EXPIRED") throw new Error("EXPIRED");
    if (st.state === "FAILED_RETRYABLE") { /* loop re-POSTs same key */ }
    await sleep(backoff + Math.random() * 500);
    backoff = Math.min(backoff * 2, CANON.STATUS_POLL_MAX_MS);
  }
}
export function startHeartbeat(api: any, uploadId: string) {
  const iv = setInterval(() => api.post("/uploadHeartbeat", { uploadId }).catch(() => {}),
    CANON.HEARTBEAT_SECONDS * 1000);
  return () => clearInterval(iv);
}
// Mint/createTrack guard (Issue 2): call before any send; adopt, never duplicate.
// INTEGRATE: pendingTx store = IndexedDB; chain = existing provider/ABI calls.
export async function reconcileBeforeSend(store: any, chain: any, server: any, intent: any) {
  const pending = await store.getPendingTx(intent.intentKey);
  if (pending?.txHash) {
    const rcpt = await chain.getReceipt(pending.txHash);
    if (rcpt?.status === 1) return { action: "adopt", receipt: rcpt };
    if (!rcpt) return { action: "wait", txHash: pending.txHash }; // do not resend
  }
  const bound = await server.committedRecord(intent.contentHash); // trackId binding
  if (bound?.trackId) return { action: "adopt", trackId: bound.trackId };
  const found = await chain.findTrackByArtistContentHash(intent.wallet, intent.contentHash);
  if (found) return { action: "adopt", trackId: found };
  return { action: "send" }; // caller records pending txHash immediately on send
}
