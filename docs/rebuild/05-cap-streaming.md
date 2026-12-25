# Issue 5 — 2 GB cap, Blob spool, streaming playback, large MP4

## Honest cap
"2 GB" is pinned: **2 GiB = 2,147,483,648 bytes of plaintext master**
(sample 100 MiB = 104,857,600). If the intended cap was decimal 2.0 GB,
change one canonical constant — but pick one and print it in the UI as
bytes + GiB. Enforced three times: client before session creation
(file.size), server at session creation (declared plainBytes), server
at commit (sum of part lengths == containerBytes(plainBytes), header
plainBytes/totalPieces match). Over cap = `OVER_CAP` before any piece
moves. Container overhead at cap: totalPieces = 410, overhead =
64 + 16*410 = 6,624 bytes; container = 2,147,490,272 bytes. R2 part
count 410 << 10,000 max; non-trailing part = 5,242,896 bytes > 5 MiB
R2 minimum and all equal (sizing 1) — no 10048 at any size, sim-checked
across boundaries.

## Memory / disk bounds (stated, not wished)
Upload: JS heap O(piece) — plaintext slice + ciphertext + hash state,
~3 x 5 MiB buffers regardless of file size (streaming hash/encrypt,
existing design kept). Playback today (Blob parts): JS heap O(piece)
while decrypting, but the assembled plaintext Blob is file-sized —
browsers may spool Blob backing to disk or hold in memory; that is
browser-decided, NOT guaranteed disk. Honest claim: "heap bounded,
total plaintext spool = file size, location browser-dependent; a 2 GiB
master needs ~2 GiB of spool and may fail on low-memory devices."
Never assemble a full plaintext ArrayBuffer; never a plain media URL
(existing rules kept). Key in memory only, cleared on lock/track
change/expiry (existing).

## Streaming playback plan (large files)
Blob path stays for <= 512 MiB (DECISION: threshold). Above it:
Service Worker range-decrypt player:
- `<video>/<audio>` src = same-origin SW URL; SW intercepts Range
  requests, maps byte range -> piece indices, fetches only those
  ciphertext pieces (Range on `/media/*`), decrypts per piece
  (GCM tag + AAD verify each), serves plaintext range, LRU cache
  8 pieces (~40 MiB heap bound).
- Seeking works because pieces are independently decryptable.
- Spec conflict to resolve (DECISION): current spec says verify
  `SHA-256(plaintext)==contentHash` BEFORE playing. Sequential Blob
  path can; seekable streaming cannot have hashed un-fetched pieces.
  Options: (a) per-piece GCM/AAD authentication is the pre-play gate
  for streaming, full hash verified incrementally as pieces are fetched
  and completed in background, playback stops on mismatch; (b) add a
  piece-hash manifest (hash of each plaintext piece, bound into the
  signed/committed record) verified per piece — stronger, needs format
  addition; (c) keep Blob-only and lower honest large-file claim.
  Recommended: (b) for new uploads, (a) as documented interim. Do not
  silently drop the hash check.
- MP4 specifics: require/advise faststart (moov at front) so range
  playback starts before full fetch; non-faststart large MP4 = long
  first-play wait, warn at upload (parse box order from first slices,
  cheap). Fragmented MP4 + MSE is a later option, not required by the
  SW design. Bitrate guidance in UI: 2 GiB at 10 Mbps ~= 28 min;
  at 25 Mbps ~= 11 min — cap is bytes, not minutes, say so.
- Revocation honesty: SW cache holds decrypted pieces; clear cache +
  key on lock/logout/track change/session expiry; a determined owner
  with dev tools can still extract (existing analog/owner limit,
  unchanged).

## Invariants tested in sim
Cap boundary accept/reject at cap-1/cap/cap+1 both roles; part lengths
equal non-trailing at sizes incl. 2 GiB arithmetic (no 2 GiB allocation);
piece count/overhead exact; range->piece mapping incl. seek; LRU bound;
heap model counters never exceed piece buffers x constant.
