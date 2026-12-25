# Exodus residuals — fixed locally (on 429aa47, not pushed/deployed)

1. **Entry views O(1).** `entryKeyToken`/`entryStatus` no longer scan the
   holder's tokens. Per-holder-per-track anchored set + unanchored count,
   maintained on mint/move/anchor/revoke for every track, so copies minted
   before `setEntryGate` are already indexed. `entryKeyToken` returns a
   representative anchored entry token (not necessarily first minted).
   Index cost pushed RegistryV2 over EIP-170; recovered by extracting
   shared `_requireUnique`/`_requireTradable`/`_requireTokenOwner` helpers
   and removing a duplicated delisted check. Runtime 24,324 B, margin 252 B.
2. **Worker duplicate-tab race.** Part etags are recorded one key per part
   (`upload-part/<hash>.<role>/<sessionId>/<part>.json`), never by
   read-modify-write of a shared parts array, so concurrent tabs cannot
   erase each other's records across isolates. In-isolate per-session
   serialization is a second layer. Legacy `bound.parts` merged read-only
   on resume/complete; per-part records win and are cleaned up on
   complete/replacement/already-stored. A failed part-record write now
   fails the chunk (retry the piece) instead of being swallowed.
3. **Anchor fail-closed.** `ensureAnchored` refuses any pair that does not
   match a loaded key-file line for the connected wallet exactly
   (token/track/pkHash/signature/challenge), with the challenge bound to
   registry/wallet/token/track/chain and the WOTS signature recovering to
   pkHash. Bare pkHash pairs and duplicates are refused. Standing
   signature still never goes on-chain.
4. **Proof logs.** `npm run proof:logs` runs Foundry seeds 1/7/42/137/2026
   + Worker suite and writes full logs to `docs/rebuild/proof-logs/`
   (base commit, forge/node versions recorded). `test:foundry` now puts
   `~/.foundry/bin` on PATH.

Proof at fix: Foundry 56/56 at each seed; Worker 87; app 58+15+17+21+28;
key-server 37/37; E2E 22. Open: push, Exodus line-by-line re-review,
staging/audit, deploy word. No push/deploy/gas in this change.
