# Security Policy

## Status

Bolted Audio is in **test beta**. The contracts, app, and key server in
this repository are built and tested (121/121 Hardhat tests, 33/33
key-server tests) and **deployment-ready pending final review**, but
**not yet deployed** to Polygon mainnet, and there has been **no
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
  should be a multisig or hardware wallet, with the treasury a separate
  wallet (see deploy/DEPLOYMENT-DIRECTIONS.md).
- Sending an NFT is the owner's decision alone; no permit is required for
  NFT sends.
- Chain state is public: `tracks()` exposes `mediaURI`/`sampleURI` to
  anyone, and token metadata never embeds the media URI (no
  `animation_url`). Masters must therefore be registered **encrypted
  only** (`.boltenc` v1, AES-256-GCM, per-track key —
  docs/encryption-format.md); a plain master URI is public and
  permanent, and no server check can unpublish it. **The artist
  encrypts in the app before upload**; the key server receives only
  ciphertext plus the track key wrapped to its public key, rejects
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
