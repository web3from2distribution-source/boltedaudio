# BAV rebuild reference modules (2026-12-24) — DEAD PARALLEL, DO NOT DEPLOY

> Ruling 67: these modules are reference/design only, are NOT wired
> into the live app/Worker, and contain known-unsafe patterns if used
> verbatim (unauthenticated session/chunk/commit, predictable
> idempotency, per-isolate buckets). Never deploy or copy them into
> production without a fresh audit. The live line is app/index.html +
> cloudflare/worker.mjs + contracts/v2.
Browser/Worker/shared/Node TypeScript from Exodus bav-1-6 + bav-rest.
These are INTEGRATE-marked reference/design modules, NOT wired into
app/index.html or cloudflare/worker.mjs and NOT live. Wired now:
commit timeout/heartbeat + mint preflight in app/index.html;
contracts/v2 + test-foundry (run `npm run proof` for current counts). Gaps/decisions:
docs/rebuild/DECISIONS.md, LAYOUT_1_28.md, E2E_MATRIX.md.
No deploy/migration/gas until Mr. Redd separate word.
