// Reference sections: Worker commit/status/heartbeat/abort/session (Issues 1,2,4,6).
// INTEGRATE: env.DB = D1 (sessions/inventory/nonces), env.R2 bucket binding,
// existing sig/WOTS/chain alignment + wrap code unchanged. KV is NOT used as a lock.
import { CANON, capCheck, containerBytes, partLen } from "../shared/canonical";

// Session create: unique (wallet, idempotency_key) -> duplicate tab/retry adopts.
export async function createSession(env: any, req: any) {
  const bad = capCheck(req.role, req.plainBytes);
  if (bad) return json(400, { error: bad }); // OVER_CAP before any piece moves
  const row = await env.DB.prepare(
    `INSERT INTO bav_sessions(upload_id,wallet,role,content_hash,plain_bytes,total_pieces,
       idempotency_key,state,created_at,expires_at,last_seen_at)
     VALUES(?,?,?,?,?,?,?,'OPEN',?,?,?) ON CONFLICT(wallet,idempotency_key) DO NOTHING`)
    .bind(req.uploadId, req.wallet, req.role, req.contentHash, req.plainBytes,
      req.totalPieces, req.idempotencyKey, now(), now() + CANON.UPLOAD_SESSION_TTL_SECONDS, now()).run();
  const s = await getSession(env, req.wallet, req.idempotencyKey);
  if (s.state === "COMMITTED") return json(200, { alreadyDone: true, ...committedView(s) });
  return json(row.meta.changes ? 201 : 200, { uploadId: s.upload_id, state: s.state,
    adopted: !row.meta.changes }); // second tab: same uploadId, no new multipart
}
// Piece store: validate exact part length before R2 (equal-part rule, docs/05).
export async function putChunk(env: any, s: any, index: number, body: ArrayBuffer) {
  if (body.byteLength !== partLen(s.plain_bytes, index)) return json(400, { error: "PART_SIZE" });
  // INTEGRATE: env.R2 resumeMultipartUpload(stagingKey, id).uploadPart(index+1, body) x2 (.bak)
  await touch(env, s.upload_id);
  return json(200, { index, received: true }); // idempotent: same index+bytes re-PUT ok
}
export async function commit(env: any, s: any, idem: string) {
  if (s.state === "COMMITTED")
    return s.commit_key === idem ? json(200, { alreadyDone: true, ...committedView(s) })
                                 : json(409, { error: "ALREADY_COMMITTED" });
  if (s.state === "ABORTED" || s.state === "EXPIRED") return json(409, { error: s.state });
  if (s.state === "COMMITTING" && s.commit_lease_until > now())
    return s.commit_key === idem ? json(202, { state: "COMMITTING" })
                                 : json(409, { error: "COMMITTING" });
  // Atomic claim (also stale-lease takeover path): exactly one winner.
  const claim = await env.DB.prepare(
    `UPDATE bav_sessions SET state='COMMITTING',commit_key=?,commit_lease_until=?
     WHERE upload_id=? AND (state IN ('OPEN','UPLOADING','FAILED_RETRYABLE')
        OR (state='COMMITTING' AND commit_lease_until<=?))`)
    .bind(idem, now() + CANON.COMMIT_LEASE_SECONDS, s.upload_id, now()).run();
  if (!claim.meta.changes) return json(202, { state: "COMMITTING" });
  try {
    // Reality check first (hang-after-complete): manifest/object already there?
    if (!(await manifestExists(env, s))) {
      // INTEGRATE: complete primary+bak multiparts to staging keys; verify
      // object size == containerBytes(plain_bytes) + header fields; S3 CopyObject
      // staging -> <contentHash>.boltenc; store wrapped key; manifest LAST.
      await completeAndPublish(env, s);
    }
    await env.DB.prepare(`UPDATE bav_sessions SET state='COMMITTED' WHERE upload_id=?`)
      .bind(s.upload_id).run();
    return json(200, committedView(await getById(env, s.upload_id)));
  } catch (e) {
    await env.DB.prepare(`UPDATE bav_sessions SET state='FAILED_RETRYABLE' WHERE upload_id=?`)
      .bind(s.upload_id).run();
    return json(503, { error: "FAILED_RETRYABLE" }); // client polls / retries same key
  }
}
export async function status(env: any, s: any) {
  return json(200, { state: s.state, piecesReceived: s.pieces_received,
    totalPieces: s.total_pieces, missingBitmapB64: s.missing_bitmap_b64,
    lastSeenAt: s.last_seen_at, stalled: now() - s.last_seen_at > 60,
    committed: s.state === "COMMITTED" ? committedView(s) : null });
}
export const heartbeat = async (env: any, s: any) => { await touch(env, s.upload_id);
  return json(200, { state: s.state }); }; // never extends hard expiry
export async function abort(env: any, s: any) {
  if (s.state === "COMMITTED") return json(200, { alreadyDone: true }); // deletes nothing
  if (s.state === "COMMITTING" && s.commit_lease_until > now())
    return json(409, { error: "COMMITTING" });
  await env.DB.prepare(`UPDATE bav_sessions SET state='ABORTED' WHERE upload_id=?`)
    .bind(s.upload_id).run();
  // INTEGRATE: abort primary+.bak multiparts (idempotent), delete staging pieces.
  return json(200, { state: "ABORTED" });
}
const now = () => Math.floor(Date.now() / 1000);
const json = (status: number, body: any) => new Response(JSON.stringify(body),
  { status, headers: { "content-type": "application/json" } });
const touch = (env: any, id: string) => env.DB.prepare(
  `UPDATE bav_sessions SET last_seen_at=? WHERE upload_id=?`).bind(now(), id).run();
declare const getSession: any, getById: any, committedView: any, manifestExists: any, completeAndPublish: any;
export { containerBytes };
