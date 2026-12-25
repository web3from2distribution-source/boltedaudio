# Issue 4 — Orphan R2 multiparts: lifecycle, abort, sweep, inventory

## Failure
Abandoned sessions (closed tab, expired resume, abort races, commit
hangs) leave incomplete R2 multipart uploads — primary and `.bak` —
billing storage forever and hiding real state. A careless sweep is
worse: aborting a live or committed upload destroys a sold master.

## Prevention first
- Staging keys: multiparts complete to `staging/<uploadId>/<role>.boltenc`
  (and `.bak`), never directly to the committed `<contentHash>.boltenc`
  key. On commit, server-side copy (S3 CopyObject, not Worker-streamed)
  to the final key, manifest last. DECISION: if current Worker completes
  directly to final key, staging is a change; it is what makes
  "completed but uncommitted" safely quarantinable. Alternative kept
  documented: final-key complete + manifest gate + stricter sweep.
- Session expiry (2 h) + heartbeat `lastSeenAt` on every session record;
  inventory record written at multipart creation: `{uploadId, wallet,
  role, contentHash, keys:[primary,bak], multipartIds, state,
  createdAt, expiresAt, lastSeenAt}` in D1 (queryable; KV list is not
  an inventory).

## Lifecycle (provider backstop)
R2 bucket lifecycle rule: abort incomplete multipart uploads after
7 days (canonical LIFECYCLE_ABORT_DAYS), applied to `staging/` prefix.
Verify in Cloudflare console that the rule exists and its scope —
console steps in DEPLOYMENT.md. Lifecycle is the backstop for records
the app lost; the app sweep is the primary, faster path. Lifecycle must
never be the only mechanism (7 days of orphans, no report).

## Sweep (Worker Cron Trigger, e.g. hourly; reference in src/worker/sweep.ts)
1. List incomplete multiparts (S3 ListMultipartUploads via signed
   request; R2 binding alone does not list multiparts — DECISION:
   S3-API credentials scoped to bucket vs inventory-only sweep).
2. Join with inventory by key+multipartId. Classify each:
   - COMMITTED or manifest exists for contentHash -> PROTECTED, never
     abort, report as anomaly if multipart still open.
   - COMMITTING within lease, or heartbeat < 60 s ago -> LIVE, skip.
   - Session EXPIRED/ABORTED, or no inventory record and multipart
     age > 48 h grace -> ORPHAN, abort primary + `.bak`.
   - No inventory record but age <= 48 h -> UNKNOWN, report only
     (could be a record-write failure on a live upload).
   - Completed staging object, no manifest, session terminal, age >
     grace -> quarantine list; delete only after report reviewed /
     second sweep confirms (two-phase: mark, then delete next run).
3. Dry-run mode default for first runs: report only. Report = counts
   and bytes by class, oldest orphan age, protected anomalies, actions
   taken. Store report (R2 `reports/sweep-<date>.json` or D1 row);
   surface in admin view. No silent deletes: every abort logged with
   uploadId/key/age/reason.
4. Abort is idempotent; already-gone multipart = success. Sweep itself
   is resumable/idempotent (re-run after crash re-classifies).

## Committed protection (non-negotiable)
Triple check before any abort/delete: session state not COMMITTED,
no manifest object for contentHash, key under `staging/` (final keys
are never sweep targets). Any check error -> skip and report, never
proceed on uncertainty. `.bak` gets identical treatment; a committed
primary with orphan `.bak` multipart is reported, and only the `.bak`
multipart is aborted after grace.

## Invariants tested in sim
Seeded inventory: live, committing, committed-with-open-multipart,
expired, aborted, unknown-young, unknown-old, completed-uncommitted.
Sweep aborts exactly the orphans, protects committed/live, reports all.
