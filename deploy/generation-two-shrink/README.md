# Generation-two shrink archive (NOT canonical, NOT deployed)

2026-12-29 shrink pass: deploy set 86,066 -> 83,452 bytes (-2,614),
forge 111/111, behavior/rulings preserved. Mr. Redd chose Option A
2026-12-30: keep the five already-deployed libraries and deploy
Registry from ../linked-bytecode-pack/. Canonical source therefore
stays pre-binary in contracts/v2, matching on-chain libraries.

This folder archives the shrink for a future generation: report,
full diff (apply to pre-binary contracts/v2 to reproduce), and the
shrunk sources as .sol.txt (renamed so no build compiles them).
Adopting it later means redeploying libraries as a set, relinking,
and a fresh bytecode pack. Never mix shrunk Registry/ledger with
the old deployed libraries (untested combination).
