# Security Policy

## Status

Bolted Audio is in **test beta**. The registry contract in this repository
is built and covered by a Hardhat test suite, but it is **not yet
deployed** to Polygon mainnet, and it has **not had an independent
security audit**.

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
  wallet with its free profile (`canPlay()`), and plain ERC-721 transfers
  of file NFTs are blocked so copies move only through the registry's
  own transfer functions. Fees come only from mints, transfers, and
  pin/unpin ($0.01); profiles and samples are free. Every fee-bearing
  action emits a `FeeBreakdown` event; quote views expose the split
  pre-signing.
- Sending an NFT is the owner's decision alone; no permit is required for
  NFT sends.
- Chain state is public. `getPlaybackData` / `getSamplePlayback` provide
  deterministic gating for a front end; production streaming should use
  encrypted media with a key-delivery server verifying entitlement before
  returning decryption keys or signed URLs.

## Reporting a vulnerability

Please report security issues privately before disclosing them publicly:

- Business: [LinkedIn](https://www.linkedin.com/in/arshad-redd-5b894041a/)
- Community: [X / Twitter](https://x.com/web3from2build)

Include the contract version/commit, a description of the issue, and steps
to reproduce. We will acknowledge reports through the same channel and
coordinate disclosure once a fix is ready.
