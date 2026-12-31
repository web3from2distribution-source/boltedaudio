# Generation-two shrink archive (NOT canonical, NOT deployed)

2026-12-29 shrink pass: deploy set 86,066 -> 83,452 bytes (-2,614),
forge 111/111, behavior/rulings preserved. Mr. Redd chose Option A
2026-12-30 on the premise the five libraries were deployed; that
premise was proven false the same day (addresses were wallets / an
unrelated token). Adoption decision is therefore reopened — redeploy
cost is identical either way. Canonical source stays pre-binary in
contracts/v2 for the clean restart until Mr. Redd re-rules.

This folder archives the shrink for a future generation: report,
full diff (apply to pre-binary contracts/v2 to reproduce), and the
shrunk sources as .sol.txt (renamed so no build compiles them).
Adopting it later means redeploying libraries as a set, relinking,
and a fresh bytecode pack. Never mix shrunk Registry/ledger with
the pre-binary libraries (untested combination).
