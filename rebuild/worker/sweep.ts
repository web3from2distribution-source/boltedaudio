// Reference: orphan sweep classification (Issue 4). Pure function = sim-tested.
// INTEGRATE: Cron Trigger -> list multiparts (S3 API) + inventory (D1) -> classify
// -> abort ORPHANs (unless dryRun) -> write report. Never abort on uncertainty.
import { CANON } from "../shared/canonical";
export type SweepClass = "PROTECTED_COMMITTED" | "LIVE" | "ORPHAN" | "UNKNOWN_YOUNG" | "QUARANTINE";
export function classify(m: any, inv: any, nowSec: number): { cls: SweepClass; reason: string } {
  if (inv?.state === "COMMITTED" || inv?.manifestExists)
    return { cls: "PROTECTED_COMMITTED", reason: "committed/manifest: never abort" };
  if (!m.key.startsWith("staging/"))
    return { cls: "PROTECTED_COMMITTED", reason: "final key: never a sweep target" };
  if (inv?.state === "COMMITTING" && inv.commitLeaseUntil > nowSec)
    return { cls: "LIVE", reason: "commit lease active" };
  if (inv && nowSec - inv.lastSeenAt <= 60) return { cls: "LIVE", reason: "heartbeat fresh" };
  const age = nowSec - m.initiatedAt;
  if (inv && (inv.state === "EXPIRED" || inv.state === "ABORTED"))
    return { cls: "ORPHAN", reason: `session ${inv.state}` };
  if (!inv && age > CANON.ORPHAN_GRACE_SECONDS)
    return { cls: "ORPHAN", reason: "no inventory record, past grace" };
  if (!inv) return { cls: "UNKNOWN_YOUNG", reason: "no record, within grace: report only" };
  if (inv.state === "OPEN" || inv.state === "UPLOADING" || inv.state === "FAILED_RETRYABLE")
    return age > CANON.ORPHAN_GRACE_SECONDS && nowSec > inv.expiresAt
      ? { cls: "ORPHAN", reason: "expired session past grace" }
      : { cls: "LIVE", reason: "session not expired" };
  return { cls: "UNKNOWN_YOUNG", reason: "unclassified: report only" };
}
export function sweepReport(items: any[], nowSec: number, dryRun = true) {
  const rows = items.map(({ m, inv }) => ({ key: m.key, uploadId: inv?.uploadId ?? null,
    bytes: m.bytes, ...classify(m, inv, nowSec) }));
  const sum = (c: string) => rows.filter(r => r.cls === c)
    .reduce((a, r) => ({ count: a.count + 1, bytes: a.bytes + r.bytes }), { count: 0, bytes: 0 });
  return { dryRun, at: new Date(nowSec * 1000).toISOString(),
    orphan: sum("ORPHAN"), live: sum("LIVE"), protected: sum("PROTECTED_COMMITTED"),
    unknownYoung: sum("UNKNOWN_YOUNG"),
    actions: dryRun ? [] : rows.filter(r => r.cls === "ORPHAN")
      .map(r => ({ abort: r.key, uploadId: r.uploadId, reason: r.reason })), rows };
}
