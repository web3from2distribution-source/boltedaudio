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
`ownerOf` + `canPlay` + ciphertext/key/URI binding; the player then
verifies the plaintext hash). Non-owners and ex-owners
get ciphertext and nothing else.

## Who encrypts, and when

**The artist encrypts, in the app, before upload.** The key server never
receives plaintext and rejects plaintext uploads outright.

1. The app fetches the server's wrapping key: `GET /server-key` →
   `{ algorithm: "RSA-OAEP-256", publicKeySpki (base64 DER), fingerprint }`.
   Artists should pin the fingerprint out-of-band — a fake server could
   otherwise collect wrapped keys it can unwrap.
2. The app generates a fresh per-track AES-256-GCM key, encrypts the
   master (and optionally a sample clip, own key) into a `.boltenc`
   container, computes `contentHash = SHA-256(plaintext master)`,
   self-tests by decrypting and re-hashing, then wraps the track key to
   the server public key (RSA-OAEP, SHA-256, label
   `BAV-KEY-WRAP-v1|<contentHash>|master`; sample: same master
   `contentHash`, role `|sample` — never the sampleHash).
3. The app `POST /upload`s **ciphertext only** under a fresh wallet
   signature (on-chain profile required):
   `{ trackId, contentHash, ciphertext, wrappedKey, keyHash,
   ciphertextHash, sample?: { sampleHash, ciphertext, wrappedKey,
   keyHash, ciphertextHash } }` where `keyHash = SHA-256(track key)` and
   `ciphertextHash = SHA-256(container)`. The server validates container
   shape and every hash it can check without plaintext, stores/pins the
   ciphertext, stores the wrapped key (never a raw key), and returns
   `{ contentHash, mediaURI, sampleURI }`.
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
real trust: whoever holds the server private key (`SERVER_KEY_PEM` /
`DATA/server-key.pem`) plus the public ciphertext could unwrap a track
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
| IV / nonce | 12 random bytes, fresh per encryption, stored in the header |
| Auth tag | 16 bytes, appended at the end of the container |
| AAD | The 20-byte container header |
| `contentHash` | `SHA-256(plaintext master)`, `bytes32` on-chain |
| `sampleHash` | `SHA-256(plaintext sample)`, server record only (not on-chain) |
| Key on the wire | Base64 of the raw 32 bytes, in the `/play` / `/sample` JSON `key` field (release only) |
| Key wrapping (upload) | RSA-OAEP-256 to the server public key (`GET /server-key`), label `BAV-KEY-WRAP-v1|<contentHash>|master` or `|sample`; `keyHash = SHA-256(track key)` recorded for release-time verification |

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
ciphertext; refuse to play. After decrypting, the player MUST verify
`SHA-256(plaintext) == contentHash` from the chain before playing — the
server cannot check this without plaintext (by design), so the player
check is what closes the loop against a swapped ciphertext host.

**Chunking (later, for large video):** whole-file decrypt-then-play is
acceptable for beta track sizes. When video masters outgrow memory, v2
will chunk the plaintext (e.g. 4 MiB chunks, each AES-256-GCM with
IV = base IV XOR chunk index, chunk index + final-flag in AAD) so the
player can stream via MediaSource. v1 containers stay readable; the
version byte is how the player tells them apart. Do not invent chunking
ad hoc in the app.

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
nothing on-chain binds a URI to `contentHash`. Binding is split between
server and player, because the server must not decrypt masters:

Server, before key release:

1. the on-chain `mediaURI` must be the URI the server issued for that
   `contentHash` (same IPFS CID in any gateway form, or same `/media/`
   path if the host moved),
2. the stored ciphertext must still hash to the recorded
   `ciphertextHash`, and
3. the wrapped key must unwrap to a key whose SHA-256 is the recorded
   `keyHash`.

Player, before playback:

4. `SHA-256(decrypted plaintext)` must equal the on-chain
   `contentHash` (samples: the recorded `sampleHash`, returned by
   `/sample`).

Any mismatch: no key (server) or no playback (player), one generic
failure. Together these close the URI-swap hole without the server ever
touching plaintext.

## Sample policy

Samples are client-encrypted exactly like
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
- **Server compromise / custody:** the server never receives plaintext,
  but its filesystem holds the server private key and every wrapped
  track key (mode 0600). Whoever holds that private key plus the public
  ciphertext can decrypt masters. Harden the host, back up `DATA` and
  the server key (losing either loses every key — ciphertext on IPFS
  becomes permanent noise), run behind HTTPS, and consider
  threshold/HSM custody later. There is no recovery path that does not
  also become an attack path.
- **WOTS line:** a static bearer credential, one factor of four. A stolen
  wallet key can re-anchor a fresh pattern and bypass the file; seed
  theft alone grants nothing (wallet signature + ownership still
  required). The honest claim is possession-of-file + ownership
  alignment, enforced at key release.
- **Plain masters:** if an artist registers a plain `mediaURI` outside
  this flow, it is public forever and no server check can unpublish it.
  The app should refuse plain-master registration for production
  releases.
