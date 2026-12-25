# BAV rebuild reference modules (2026-12-24)
Browser/Worker/shared/Node TypeScript from Exodus bav-1-6 + bav-rest.
These are INTEGRATE-marked reference/design modules, NOT wired into
app/index.html or cloudflare/worker.mjs and NOT live. Wired now:
commit timeout/heartbeat + mint preflight in app/index.html;
contracts/v2 + test-foundry (Foundry 11/11). Gaps/decisions:
docs/rebuild/DECISIONS.md, LAYOUT_1_28.md, E2E_MATRIX.md.
No deploy/migration/gas until Mr. Redd separate word.
