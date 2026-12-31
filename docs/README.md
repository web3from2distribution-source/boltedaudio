# Docs index

- Rulings 6-74 (scan 13-74, low 65-74): [rebuild/RULINGS-6-74.md](rebuild/RULINGS-6-74.md)
- Proof log: [PROOF-LOG.md](PROOF-LOG.md)
- Rebuild: [rebuild/](rebuild/)
- Deploy directions: [../deploy/DEPLOY.md](../deploy/DEPLOY.md) - check its version banner against current HEAD before use; do not deploy from a stale banner.

## Conventions (low 65-74, from c81608d)

- 66 Proof-log entry: date, HEAD/commit, scope, exact command, pass/fail counts, sizes/margins if measured, and what was NOT run. No entry without evidence.
- 69 Test naming: name tests for the ruling/behavior they prove (e.g. ruling number + behavior), not only the function.
- 72 Library linking: deploy docs must state which libraries, if any, need linking and their addresses, or explicitly `none` - never leave it implicit.
- 73 Verbatim user messages: preserve owner rulings verbatim in the rulings file; paraphrase elsewhere must link back, not replace them.
- 74 Final Luna scan sign-off: pending Luna critical/high/medium completion. Sign-off requires Luna scan of final HEAD, recorded in PROOF-LOG with commit + counts. Not signed off by this docs change.

Correction: deploy directions link is [../deploy/V1-LEGACY-DEPLOYMENT-DIRECTIONS-DO-NOT-USE.md](../deploy/V1-LEGACY-DEPLOYMENT-DIRECTIONS-DO-NOT-USE.md) (not DEPLOY.md). For 72, ValidationLib is external-linked per V2 GATE; BavRestLibs internal - see deploy note, do not assume none.

