# Security Policy

## Status

Bolted Audio is in **test beta**. The contracts, app, and key server in
this repository are built and tested (123/123 Hardhat tests, 37/37
key-server tests) and **not deploy-ready and NOT_DEPLOYED** (no V2 library or contract on Polygon mainnet; V1 contracts exist on Polygon but are legacy), and there has been **no
independent security audit**. Slither: 0 High; 3 Medium `unused-return`
(benign, in the campaigns contract), 13 Low, 7 Info.

- Public release is planned for **January 15, 2027**. Minting is not live
  publicly yet.
- Until an independent audit is complete and a deployment is announced
  through the official channels below, treat this code as experimental:
  test amounts only, never real funds.
- `contracts/MockUSDC.sol` is a test-only mock. It must never be deployed
  anywhere real.

## Design notes for reviewers

- The registry is non-custodial: it holds no wallet, no keys, and no USDC.
  Every payment is pulled straight from the payer to the artist and/or the
  platform treasury.
- The closed circuit is enforced on-chain: there is no player NFT;
  playback requires the file NFT minted by this registry, owned by a
  wallet with its free profile (`canPlay()` — also false when the file
  or its whole track is frozen, or the registry is paused), and plain
  ERC-721 transfers of file NFTs are blocked so copies move only
  through the registry's own transfer functions. Fees come only from
  mints ($0.01/copy), transfers ($0.02, or $0.01 when the sender is the
  artist), pinning ($0.01; **unpinning is free**), and the once-only
  sample ($0.01 to the artist, once per wallet per track). Profiles and
  track creation are free. Every fee-bearing action emits a
  `FeeBreakdown` event; quote views expose the split pre-signing.
- Buyer price protection: every pinned/campaign/slot purchase carries a
  buyer-set `maxTotal` guard and reverts if settlement would exceed it
  (no "0 = no guard" mode), so a seller cannot unpin/re-pin higher
  between quote and execution. Batch mints are anchored-only with an
  `expectedFirstTokenId` check, so a front-running mint reverts instead
  of mis-anchoring WOTS patterns.
- The commission router is wired set-once and irreversibly, but the
  wiring is guarded: `commissionRouter` is a public getter,
  `CommissionRouterSet` is emitted, and `setCommissionRouter` reverts
  unless the address is a deployed contract whose `registry()` points
  back at this registry. Commission is capped at half the listed price
  inside the registry, is only paid through an affiliate's pinned
  profile slot (direct slot checkout pays none), and affiliates can set
  a `minBps` floor below which purchases through them revert.
- Takedown and recovery: `freezeTrack` blocks minting, pinning, pinned
  sales, samples, and playback for a whole track (holders can still
  transfer or unpin to exit). `renounceOwnership` reverts — ownership
  can be transferred (two-step) but never renounced into a permanently
  paused/frozen platform. The owner key can pause and freeze, so it
  is ruled a 2-of-3 multisig (2026-12-27; signers recorded, Safe supplied 2026-12-29 (unverified) in
  deploy/owner-config.json), with the treasury a separate
  wallet (see deploy/V1-LEGACY-DEPLOYMENT-DIRECTIONS-DO-NOT-USE.md).
- Sending an NFT is the owner's decision alone; no permit is required for
  NFT sends.
- Chain state is public: `tracks()` exposes `mediaURI`/`sampleURI` to
  anyone, and token metadata never embeds the media URI (no
  `animation_url`). Masters must therefore be registered **encrypted
  only** (`.boltenc` v1, AES-256-GCM, per-track key —
  docs/encryption-format.md); a plain master URI is public and
  permanent, and no server check can unpublish it. **The artist
  encrypts in the app before upload**; the key server receives only
  ciphertext plus the track key post-quantum hybrid-wrapped (ML-KEM-768 + X25519) to its public key, rejects
  plaintext uploads, and releases a key only on full alignment (fresh
  wallet signature + WOTS line vs the token's anchored pattern +
  `ownerOf` + `canPlay` + ciphertext/key/URI binding, with the player
  verifying the plaintext hash after decryption; samples additionally
  require on-chain `hasHeardSample` entitlement).
  Key release is session-bound; keys are held in memory only.
- Known limits, stated plainly: the server never receives plaintext,
  but key custody is real trust — its filesystem holds the server
  private key and every wrapped track key, so whoever holds that
  private key plus the public ciphertext could decrypt masters. Back
  up `DATA` and the server key (losing either loses every key), run
  behind HTTPS only, and harden the host. A legitimate owner with dev tools can
  extract their own key/plaintext, and anyone who can hear a track can
  re-record it (analog hole); the lock's job is that non-owners and
  ex-owners get only ciphertext. A stolen wallet key can re-anchor a
  fresh WOTS pattern, so the .bolt key file is a second factor only
  while wallet and file stay separate; seed theft alone grants nothing
  (wallet signature + ownership are still required). If a USDC-payee
  address (artist or treasury) were blacklisted by the USDC issuer,
  transfers paying it would revert; there is no on-chain fallback —
  accepted and documented for the beta.

## Reporting a vulnerability

Please report security issues privately before disclosing them publicly:

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [X / Twitter](https://x.com/web3from2build)

Include the contract version/commit, a description of the issue, and steps
to reproduce. We will acknowledge reports through the same channel and
coordinate disclosure once a fix is ready.

## Cryptography and supply chain

- Post-quantum posture: content encryption is AES-256-GCM (per-track
  key, artist-side), the unlock credential is WOTS (hash-based), and
  track-key custody uses a post-quantum hybrid wrap — ML-KEM-768
  (FIPS 203) + X25519 combined via HKDF-SHA256 into an AES-256-GCM wrap
  (docs/encryption-format.md, wrap v2). No RSA is used anywhere, so a
  recorded wrap cannot be opened later by a quantum adversary. The
  remaining classical link is the wallet's ECDSA signature: live,
  fresh, single-use authentication, not stored secrecy.
- Libraries: `@noble/post-quantum` 0.8.0 and `@noble/curves` 2.5.0
  (with `@noble/hashes` 2.5.0), pinned to exact versions in
  `package.json` / `package-lock.json` for the key server. The app
  loads NO remote scripts (ruling 17A): ethers 6.13.4 and the noble
  closure are vendored under `app/vendor/` at pinned versions with
  sha256 hashes in `app/vendor/MANIFEST.json`, SRI on ethers, and a
  CSP with `script-src 'self'` (plus 'unsafe-inline' solely for the
  single-file inline app). The app refuses
  to upload if the server key algorithm is wrong, the fingerprint does
  not match the served key, or — when the operator sets
  `EXPECTED_SERVER_KEY_FINGERPRINT` in the app at deploy time — the
  fingerprint does not match the pinned value. Unpinned, the
  fingerprint is displayed at upload for out-of-band pinning
  (trust-on-first-use).
  Noble is a widely audited, dependency-light library family; pinning
  exact versions means no silent upstream change reaches artists or
  the server. Reviewers should verify `app/vendor/MANIFEST.json` hashes against
  the vendored files (test/app-vendor-sri.test.mjs does this).

## Review process (standing rule)

**After every adjustment — even a single one — the whole package is
reviewed start to finish before the change is considered done:** both
contracts, the key server, the app, the docs, and the deploy kit are
read end to end; every test suite is run; every interface is
cross-referenced (contract ABI vs app/server calls, fee constants vs
docs, WOTS challenge format, encryption/wrap formats, environment
variables, deployment directions); Slither and bytecode sizes are
re-checked. Any inconsistency found, however small, is fixed and
reported in the same pass. No change ships on a partial check.
