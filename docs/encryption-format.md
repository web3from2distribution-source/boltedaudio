# Bolted Audio encryption format — `.boltenc` v1

One format, shared by the artist upload flow, the key server
(`bav-key-server.mjs`), and the app player. If any of the three disagrees
with this document, this document is the spec and the code is the bug.

## The rule

The master registered on-chain is **ciphertext, never plaintext**.
`tracks(trackId).mediaURI` is public and permanent, so it must point at a
`.boltenc` container that is useless without the per-track key. The key is
released only by the key server, only after the full alignment gate
(fresh wallet signature + WOTS line vs the NFT's anchored pattern +
`ownerOf` + `canPlay` + plaintext-hash binding). Non-owners and ex-owners
get ciphertext and nothing else.

## Who encrypts, and when

**The key server encrypts, on upload.** The artist sends the plaintext
master (and optionally a plaintext sample clip) to `POST /upload` over an
authenticated request (fresh wallet signature, on-chain profile required).
The server:

1. computes `contentHash = SHA-256(plaintext master)`,
2. generates a fresh per-track key (below) and encrypts,
3. stores the ciphertext (and pins it to IPFS if Pinata is configured),
4. returns `{ contentHash, mediaURI, sampleURI }` for the artist to
   register themselves via `createTrack(...)` (pre-registration upload,
   `trackId: 0`) or `updateTrackURIs(...)` (existing track; the server
   first checks `tracks(trackId).artist == wallet` and
   `SHA-256(plaintext) == tracks(trackId).contentHash`).

The server never sends a chain transaction and never stores plaintext.
Re-uploading the same master as the same artist returns the existing
record and **does not rotate the key** — copies already sold must stay
decryptable. A different artist uploading the same master is rejected.

Server-side encryption means the server sees plaintext once, at upload,
over TLS. That is the beta trade-off for a coherent format and a
trustworthy `contentHash`; client-side encryption with a hash claim the
server cannot verify would reopen the URI-swap hole (below). Run the key
server behind HTTPS only.

## Cryptography

| Item | Value |
|---|---|
| Algorithm | AES-256-GCM (AEAD) |
| Key | 32 random bytes, **per track** (samples: separate 32-byte key per track sample) |
| IV / nonce | 12 random bytes, fresh per encryption, stored in the header |
| Auth tag | 16 bytes, appended at the end of the container |
| AAD | The 20-byte container header |
| `contentHash` | `SHA-256(plaintext master)`, `bytes32` on-chain |
| `sampleHash` | `SHA-256(plaintext sample)`, server record only (not on-chain) |
| Key on the wire | Base64 of the raw 32 bytes, in the `/play` / `/sample` JSON `key` field |

Never reuse a key/IV pair: keys are per-track and IVs are random per
encryption, so a re-encrypted sample (new key) and the master never share
a pair.

## Container layout (`.boltenc`)

Whole-file for beta — one container per master, one per sample.

```
offset  size  field
0       4     magic "BOLT" (0x42 0x4F 0x4C 0x54)
4       1     version = 1
5       1     reserved = 0
6       2     header length, uint16 big-endian = 20
8       12    IV (random)
20      n     ciphertext (same length as plaintext)
20+n    16    GCM authentication tag
```

Total overhead: 36 bytes. Decryption: parse the header, AES-256-GCM
decrypt `ciphertext` with the released key, the header IV, the trailing
tag, and the 20 header bytes as AAD. Tag failure = wrong key or tampered
ciphertext; refuse to play. After decrypting, the player should verify
`SHA-256(plaintext) == contentHash` from the chain before playing — the
server already checks this before release (below), and the player check
closes the loop against a swapped ciphertext host.

**Chunking (later, for large video):** whole-file decrypt-then-play is
acceptable for beta track sizes. When video masters outgrow memory, v2
will chunk the plaintext (e.g. 4 MiB chunks, each AES-256-GCM with
IV = base IV XOR chunk index, chunk index + final-flag in AAD) so the
player can stream via MediaSource. v1 containers stay readable; the
version byte is how the player tells them apart. Do not invent chunking
ad hoc in the app.

## URIs

- Pinned: `mediaURI = ipfs://<CID>?filename=<contentHash>.boltenc`
  (sample: `...sample.boltenc`). The `?filename=` marker keeps the
  `.boltenc` suffix visible so the app can tell encrypted masters from
  plain ones; gateways ignore or honour it as a download name.
- Local hosting: `mediaURI = <PUBLIC_BASE_URL>/media/<contentHash>.boltenc`,
  served by the key server as public ciphertext.
- Either way the ciphertext is public by design. Secrecy lives in the
  key, not the URI.

## Plaintext-hash binding (URI-swap protection)

`updateTrackURIs` lets the artist change `mediaURI` after sales, and
nothing on-chain binds a URI to `contentHash`. The server binds them at
key release, before returning anything:

1. the on-chain `mediaURI` must be the URI the server issued for that
   `contentHash` (same IPFS CID in any gateway form, or same `/media/`
   path if the host moved), and
2. decrypting the stored ciphertext with the stored key must hash
   (SHA-256) to the on-chain `contentHash`. If the local ciphertext is
   gone (Pinata-only recovery), the hash recorded at upload is compared
   instead — still against the chain, never against a caller claim.

Any mismatch: no key, one generic `unlock alignment failed`. The same
binding applies to server-encrypted samples against the recorded
`sampleHash` and issued `sampleURI`.

## Sample policy

Samples uploaded through the key server are encrypted exactly like
masters (own key, own `.boltenc`), so reading `tracks(trackId).sampleURI`
directly yields ciphertext, not a free preview. `POST /sample` releases
the sample key only with a fresh wallet signature, an on-chain profile,
and entitlement: `hasHeardSample(trackId, wallet)` (the once-paid $0.01
record) or being the track's artist, cross-checked against
`getSamplePlayback().unlocked`. No event scanning, no
one-payment-one-listen: once entitled, always entitled.

An artist may instead register a plain, self-hosted `sampleURI` as
marketing. The server then returns it with `key: null, format: "plain"`.
That is the artist's explicit choice; the default upload path encrypts.

## Session-bound key release

`/play` and `/sample` return, alongside the key:

```json
{ "key": "<base64 32 bytes>", "url": "<https ciphertext URL>",
  "format": "boltenc-v1", "sessionToken": "<hmac token>",
  "expiresAt": "<ISO time>", "expiresInSeconds": 600 }
```

The session token is HMAC-SHA256 over `{scope, wallet, id, exp, jti}`
with the server's `SESSION_SECRET` (per-boot random if unset — sessions
then die on restart). `POST /session {sessionToken}` reports validity.
The app **must** hold the key in memory only — never localStorage,
IndexedDB, disk, or logs — and clear it on lock, logout, track change,
and expiry. Re-play after expiry re-runs the full alignment gate, so a
transfer or freeze between sessions revokes playback.

## Honest limits

- **Analog hole:** anyone who can hear it can re-record it. Watermarking
  per buyer is the later deterrent, not cryptography.
- **Legitimate owner extraction:** a determined owner with dev tools can
  pull the key/plaintext from their own browser. No web player prevents
  this. The lock's job is that non-owners, ex-owners, and link-sharers
  get nothing but ciphertext.
- **Server compromise:** the key server's filesystem holds per-track keys
  (mode 0600) and sees plaintext at upload. Harden it, back it up
  (losing `DATA` loses every key — ciphertext on IPFS becomes permanent
  noise), and consider key wrapping/HSM later. There is no recovery path
  that does not also become an attack path.
- **WOTS line:** a static bearer credential, one factor of four. A stolen
  wallet key can re-anchor a fresh pattern and bypass the file; seed
  theft alone grants nothing (wallet signature + ownership still
  required). The honest claim is possession-of-file + ownership
  alignment, enforced at key release.
- **Plain masters:** if an artist registers a plain `mediaURI` outside
  this flow, it is public forever and no server check can unpublish it.
  The app should refuse plain-master registration for production
  releases.
