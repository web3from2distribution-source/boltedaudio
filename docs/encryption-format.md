# Bolted Audio encryption format — `.boltenc` v2 streaming container (v1 readable), key-wrap v2

One format, shared by the artist upload flow, the key server
(`bav-key-server.mjs`), and the app player. If any of the three disagrees
with this document, this document is the spec and the code is the bug.

## The rule

The master registered on-chain is **ciphertext, never plaintext**.
`tracks(trackId).mediaURI` is public and permanent, so it must point at a
`.boltenc` container that is useless without the per-track key. The key is
released only by the key server, only after the full alignment gate
(fresh wallet signature + WOTS line vs the NFT's anchored pattern +
`ownerOf` + `canPlay` + ciphertext/key/URI binding; the player then
verifies the plaintext hash). Non-owners and ex-owners
get ciphertext and nothing else.

## Who encrypts, and when

**The artist encrypts, in the app, before upload.** The key server never
receives plaintext and rejects plaintext uploads outright.

1. The app fetches the server's wrapping key: `GET /server-key` →
   `{ algorithm: "ML-KEM-768+X25519-HKDF-SHA256-AES-256-GCM",
   publicKey (base64, 1216 bytes), fingerprint }`. The app verifies the
   fingerprint against the key automatically and displays it; artists
   should also pin it out-of-band — a fake server could otherwise
   collect wrapped keys it can unwrap. This is automatic: no extra
   artist step.
2. The app hashes the master (and sample) in 5 MiB streaming slices —
   selecting a file reads metadata only, never the whole file — then
   generates a fresh per-track AES-256-GCM key and hybrid-wraps it to
   the server public key (wrap v2 below; label
   `BAV-KEY-WRAP-v2|<contentHash>|master`; sample: same master
   `contentHash`, role `|sample` — never the sampleHash).
3. **One wallet signature** opens the upload session
   (`POST /uploadSession`, on-chain profile required, master cap 2 GB,
   sample cap 100 MB). The app then encrypts and uploads piece by piece
   (`POST /uploadChunk`, binary, HMAC session token only — no per-piece
   signatures), self-testing each piece by decrypting it against its
   plaintext slice. The Worker stores pieces as R2 multipart objects
   (primary + `.bak` double-back; KV piece fallback without R2) and
   `POST /upload` under the session token commits: multipart complete,
   size + header checks, manifest written last, wrapped key stored
   (never a raw key), `{ contentHash, mediaURI, sampleURI }` returned.
   `keyHash = SHA-256(track key)`, `ciphertextHash = SHA-256(container)`
   computed incrementally in the app.
4. The artist registers those URIs themselves via `createTrack(...)`
   (pre-registration upload, `trackId: 0`) or `updateTrackURIs(...)`
   (existing track; the server first checks
   `tracks(trackId).artist == wallet` and the claimed `contentHash`
   equals the on-chain one).

The server never sends a chain transaction and never stores plaintext or
raw track keys. Re-uploading the same master as the same artist returns
the existing record and **does not rotate the key** — copies already sold
must stay decryptable. A different artist claiming the same
`contentHash` is rejected.

**What the server can and cannot do, honestly.** In normal operation the
server never sees plaintext and never decrypts a master: it unwraps a
track key only inside `/play` / `/sample`, after the full alignment gate,
to release it session-bound to the aligned owner. But key custody is
real trust: whoever holds the server secret keys (`SERVER_KEY_JSON`, `SERVER_KEY_PATH`, or
`DATA/server-key.json`) plus the public ciphertext could unwrap a track
key and decrypt that master. Artist-side encryption removes plaintext
exposure at upload and in transit; it does not remove server key
custody. Protect and back up the server key with `DATA` (losing either
loses every key), run behind HTTPS, and treat threshold/HSM custody as
the later hardening that would remove the single-holder risk.

**Hash attestation trade-off.** The server cannot verify
`contentHash == SHA-256(plaintext)` without the plaintext — that is the
point of artist-side encryption. The artist attests the hash by signed
upload; the player verifies `SHA-256(decrypted) == on-chain
contentHash` before playing. A wrong claim breaks only the artist's own
track (it will not play), and the URI binding below still stops
post-sale swaps.

## Cryptography

| Item | Value |
|---|---|
| Algorithm | AES-256-GCM (AEAD) |
| Key | 32 random bytes, **per track** (samples: separate 32-byte key per track sample) |
| IV / nonce | v2: 12-byte random base IV in header; piece nonce = base IV, last u32 XOR piece index. v1: 12-byte IV |
| Auth tag | 16 bytes per piece (v2) / at container end (v1) |
| AAD | v2: header ‖ u32BE(index) ‖ u32BE(totalPieces) ‖ finalFlag. v1: 20-byte header |
| `contentHash` | `SHA-256(plaintext master)`, `bytes32` on-chain |
| `sampleHash` | `SHA-256(plaintext sample)`, server record only (not on-chain) |
| Key on the wire | Base64 of the raw 32 bytes, in the `/play` / `/sample` JSON `key` field (release only) |
| Key wrapping (upload) | Post-quantum hybrid wrap v2 (below) to the server public key (`GET /server-key`); `keyHash = SHA-256(track key)` recorded for release-time verification |

Never reuse a key/IV pair: keys are per-track and IVs are random per
encryption, so a re-encrypted sample (new key) and the master never share
a pair.

## Key-wrap v2 — post-quantum hybrid (ML-KEM-768 + X25519)

Track-key custody is post-quantum, matching the WOTS unlock layer and
AES-256 content encryption. RSA is not used anywhere: an RSA wrap
recorded today could be opened later by a quantum adversary
(harvest-now-decrypt-later), which is unacceptable for music IP locked
for decades. Legacy RSA wraps are rejected outright (pre-deploy; no
compatibility to preserve).

- Server public key (1216 bytes): `ML-KEM-768 pk (1184) || X25519 pk (32)`,
  served base64 at `GET /server-key` with `fingerprint = SHA-256(publicKey)`.
- Wrapped track key (1181 bytes):
  `0x02 || ML-KEM ciphertext (1088) || ephemeral X25519 pk (32) ||
  IV (12) || AES-256-GCM(track key) (32 + 16 tag)`.
- KEK = `HKDF-SHA256(ikm = ML-KEM shared secret || X25519 shared secret,
  salt = SHA-256(server public key), info = label, 32 bytes)`, where
  `label = "BAV-KEY-WRAP-v2|<contentHash>|master"` (or `|sample`).
  AAD = `label || ML-KEM ciphertext || ephemeral X25519 pk`
  (transcript binding). The X25519 all-zero shared-secret check
  (RFC 7748) is enforced.
- Neither component alone is trusted: breaking X25519 with a quantum
  computer, or ML-KEM with a classical flaw, alone does not expose track
  keys. The combiner is implemented explicitly in app and server (not
  noble's hybrid helper, whose own documentation flags it as flawed).
- Implementation: `@noble/post-quantum` 0.8.0 (ML-KEM-768, FIPS 203) and
  `@noble/curves` 2.5.0 (X25519), pinned exactly in `package.json`; the
  app loads the same pinned versions from the jsDelivr CDN lazily at
  upload time only (fans never load them). See SECURITY.md for the
  supply-chain note.
- **Zero added user steps.** Wrapping happens automatically inside the
  existing upload flow; the artist sees the same screens and prompts as
  before, and fans never see wrapping at all.
- Server secret keys live in `SERVER_KEY_JSON` (env JSON:
  `{version:2, algorithm, mlkemSecretKey, x25519SecretKey}` base64),
  `SERVER_KEY_PATH`, or `DATA/server-key.json` (generated mode 0600 on
  first boot; a `SERVER_KEY_PATH` that does not exist yet is generated
  and written there). Rotating them orphans every wrapped key — back
  them up with `DATA`.

## Container layout (`.boltenc`)

### v2 (current, streaming)

```
offset  size  field
0       4     magic "BOLT" (0x42 0x4F 0x4C 0x54)
4       1     version = 2
5       1     sizing flag = 1 (0 = legacy equal-plaintext pieces)
6       2     header length, uint16 big-endian = 64
8       12    base IV (random)
20      4     piecePlainBytes, uint32 BE = 5242880 (5 MiB)
24      4     totalPieces, uint32 BE
28      8     plainBytes, uint64 BE
36      28    reserved zeros
64      ...   piece bodies: piece i = AES-256-GCM(plain slice i) + 16-byte tag
```

Piece 0 on the wire/in storage is `header ‖ cipher0`; later pieces are
cipher only. R2 multipart requires every non-trailing part to have the
same length (error 10048), so sizing 1 shortens piece 0's plaintext by
the 64-byte header (`piecePlainBytes − 64`); every non-trailing part is
then exactly `piecePlainBytes + 16` bytes, and
`totalPieces = 1` for `plainBytes ≤ piecePlainBytes − 64`, else
`1 + ceil((plainBytes − (piecePlainBytes − 64)) / piecePlainBytes)`.
Sizing 0 (legacy, equal plaintext pieces) remains readable but cannot
complete R2 multipart at 3+ pieces. Total overhead:
`64 + 16 × totalPieces` bytes. The player
streams the response, decrypts piece by piece into Blob parts, hashes
plaintext incrementally, and MUST verify
`SHA-256(plaintext) == contentHash` before playing. Any GCM tag failure
= wrong key or tampered/reordered ciphertext; refuse to play. Storage:
R2 multipart object `<contentHash>.boltenc` plus `<contentHash>.boltenc.bak`
double-back, manifest `<contentHash>.boltenc#manifest` written last;
`GET /media/*` streams the object, never assembling it in the Worker.
Legacy KV ciphertext stays readable via fallback. The Node reference
server (`bav-key-server.mjs`) speaks v1 only; the Worker is the v2 server.

### v1 (legacy, readable)

```
offset  size  field
0       4     magic "BOLT"
4       1     version = 1
5       1     reserved = 0
6       2     header length, uint16 BE = 20
8       12    IV (random)
20      n     ciphertext
20+n    16    GCM authentication tag
```

Whole-file decrypt; player refuses v1 over 256 MB (re-upload as v2).
The version byte is how the player tells them apart.

## URIs

- Pinned: `mediaURI = ipfs://<CID>?filename=<contentHash>.boltenc`
  (sample: `?filename=<contentHash>.sample.boltenc`). The `?filename=` marker keeps the
  `.boltenc` suffix visible so the app can tell encrypted masters from
  plain ones; gateways ignore or honour it as a download name.
- Local hosting: `mediaURI = <PUBLIC_BASE_URL>/media/<contentHash>.boltenc`,
  served by the key server as public ciphertext.
- Either way the ciphertext is public by design. Secrecy lives in the
  key, not the URI.

## Binding (URI-swap protection)

`updateTrackURIs` lets the artist change `mediaURI` after sales, and
nothing on-chain binds a URI to `contentHash`. Binding is server-side
(ruling 13: the server decrypts for streaming, the browser never
holds a key):

1. the on-chain `mediaURI` must be the URI the server issued for that
   `contentHash` (same IPFS CID in any gateway form, or same `/media/`
   path if the host moved),
2. the stored ciphertext manifest must match the recorded
   `ciphertextHash`,
3. the wrapped key must unwrap to a key whose SHA-256 is the recorded
   `keyHash`, and
4. before emitting the first streamed byte, the server decrypts and
   requires `SHA-256(plaintext)` == the bound hash (on-chain
   `contentHash`; samples: recorded `sampleHash`) — a verify pass,
   then an emit pass, skipped only when the commit manifest already
   recorded that exact verified hash. Per-piece GCM tags authenticate
   every segment either way.

Any mismatch: no stream, one generic failure.

## Sample policy

Samples are client-encrypted exactly like masters (own key, own
`.boltenc`), so reading `tracks(trackId).sampleURI` directly yields
ciphertext, not a free preview. `POST /sample` issues a bound stream
session only with a fresh wallet signature, an on-chain profile, and
entitlement: `hasHeardSample(trackId, wallet)` (the once-paid $0.01
record) or being the track's artist, cross-checked against
`getSamplePlayback().unlocked`. No event scanning, no
one-payment-one-listen: once entitled, always entitled.

An artist may instead register a plain, self-hosted `sampleURI` as
marketing. The server then returns it with `stream: false,
format: "plain"`. That is the artist's explicit choice; the default
upload path encrypts.

## Session-bound watermarked streaming (ruling 13 D+watermark)

`/play` and `/sample` return a stream session, never a key:

```json
{ "stream": true, "watermark": true, "format": "boltenc-v2",
  "sessionToken": "<hmac token>", "expiresAt": "<ISO time>",
  "expiresInSeconds": 600 }
```

The session token is HMAC-SHA256 over `{scope, wallet, id, exp, jti,
stream, sample, contentHash, trackId, mediaType, watermarkId}` with
the server's `SESSION_SECRET`. `watermarkId` is derived from the
session secret + binding + jti and is never returned to the client.
`POST /stream {sessionToken}` decrypts server-side piece by piece,
embeds the per-session watermark (MP4 free box / WAV LIST INFO + PCM
LSB / MP3 ID3v1-style trailer), and streams plaintext segments with
`Cache-Control: no-store`. The app assembles segments into a
temporary blob and refuses any response carrying a raw key. Re-play
after expiry re-runs the full alignment gate. Ease of use is
unchanged: press Play.

## Honest limits

- **Analog hole:** anyone who can hear it can re-record it. The
  per-session watermark (ruling 13) traces a leaked copy to the
  session that played it; it is a forensic deterrent, not
  cryptography, and re-encoding/metadata stripping defeats it.
- **Legitimate owner extraction:** since ruling 13 the raw track key
  never reaches a browser, so one owner cannot extract a universal
  key that unlocks every copy forever. A determined owner can still
  save the streamed plaintext of their own session — watermarked.
  Non-owners, ex-owners, and link-sharers get nothing but ciphertext.
- **Server compromise / custody:** the server never receives plaintext,
  but its filesystem holds the server private key and every wrapped
  track key (mode 0600). Whoever holds that private key plus the public
  ciphertext can decrypt masters. Harden the host, back up `DATA` and
  the server key (losing either loses every key — ciphertext on IPFS
  becomes permanent noise), run behind HTTPS, and consider
  threshold/HSM custody later. There is no recovery path that does not
  also become an attack path.
- **Post-quantum posture, honestly:** content (AES-256), unlock
  credential (WOTS), and key custody (ML-KEM-768 + X25519 hybrid wrap)
  are post-quantum. The remaining classical link is the wallet's ECDSA
  signature at upload/play/sample time — live authentication checked
  fresh and single-use, not stored secrecy, so there is nothing to
  harvest now and decrypt later; a future quantum adversary would need
  to forge in real time against a live challenge, and the WOTS line +
  ownership + canPlay alignments would still have to pass. Wallet
  authentication migrates when Polygon/EVM account abstraction does.
- **WOTS line:** a static bearer credential, one factor of four. A stolen
  wallet key can re-anchor a fresh pattern and bypass the file; seed
  theft alone grants nothing (wallet signature + ownership still
  required). The honest claim is possession-of-file + ownership
  alignment, enforced at stream issue.
- **Plain masters:** if an artist registers a plain `mediaURI` outside
  this flow, it is public forever and no server check can unpublish it.
  The app should refuse plain-master registration for production
  releases.
