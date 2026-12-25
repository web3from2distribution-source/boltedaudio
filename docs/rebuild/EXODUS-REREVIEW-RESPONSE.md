# Exodus fix re-review response — 2026-12-24

Local only. No push/deploy/gas in this change. Browser push of the prior
19 files runs separately; this commit stacks on `ba17e50` for the next push.

## Item 8 (highest risk): anchor proof of possession — construction changed

The on-chain WOTS proof (`anchorTokenWotsWithProof` + `BavWotsVerifier`)
is **removed**. WOTS-reuse analysis: a standing unlock line signs exactly
one digest — `BAV-UNLOCK-v1(registry, wallet, tokenId, trackId, chainId)`
— and re-signing that same digest is byte-identical, so the line itself
does not weaken in normal use. But sending that signature on-chain would
publish the standing unlock credential in public calldata forever, and
any future second-digest use (registry migration, challenge change)
would leak chain intermediates that raise forgery probability. That
risk buys nothing: anchoring is owner-only, and a wrong pkHash can only
self-lock the owner's own copy (re-anchor/revoke heals it); playback
still needs the real line plus a fresh wallet signature at key release.

Replacement: proof of possession is **local only**. The app verifies the
loaded line recovers to the pkHash for the exact
registry/wallet/token/track/chain challenge before calling
`anchorTokenWots`/`anchorBatch`, and refuses arbitrary patterns. The
signature never leaves the device/key-server path. Also fixed: app ABI
said `anchorTokenWotsBatch`; contract function is `anchorBatch`.

## Item 1: paid playback — all layers agree, policy labelled

Contract `canPlay`/entry, app UI, and Worker key release now state the
same rule: pause/freeze/delist stop **new** commerce only; owned+anchored
copies keep playing — "locked to your buyers" is the label in app and
How To. Takedown/fraud/stolen-content therefore has no playback-revocation
remedy by design; that is the promise, owned explicitly here pending
Mr. Redd's legal wording. Emergency lever is separate and named:
`KEY_RELEASE_INCIDENT_PAUSED=1` on the Worker stops all key release for
a security incident without revoking ownership; clearing it restores
release. It is not tied to track freeze.

## Item 2: storage vesting economics stated

Payer withdraws unearned any time; owner/attestor claims earned;
double-withdraw/double-claim revert (balance-delta tests at 0/partial/
full vesting, top-up, repeat). Top-up first settles earned to now, then
re-spreads unearned+new linearly over the extended paid term — total is
conserved and withdrawable, never locked or burned. Withdraw-all moves
committed media to Grace, then ExportOnly after grace; committed media
is never deleted in any state. USDC transfer failure (blacklist/pause)
reverts the whole call, so accounting never moves without money moving.
Reentrancy guard on prepay/withdraw/claim/refund.

## Item 3: governance parameters

Router delay 2 days; old router keeps settling during the window
(named). Router and owner proposals expire 7 days after proposal/eta;
both have cancel paths; wrong-acceptor reverts; renounce reverts —
governance transfers to a named successor (multisig recommended),
never vanishes. Pending owner/verifier acceptance works from a
contract/multisig address (`msg.sender`).

## Item 4: sync consent scope pinned

Standing consent per wallet, expires 30 days, background anchoring
capped at 100 NFTs per signature and still requires approving that gas
signature. Pending-sync marker persists in localStorage across
reload/tab and syncs across tabs via storage events; marker text says
the file on disk is stale until explicit Sync reprints/downloads.
No consent = no transaction, no mutation (app tests).

## Item 5: indexes

Owner-token and pin-bucket indexes; collection and new `pinnedPage`
are bounded pages (limit ≤100, 101 reverts). Index exactness tested
across mint/pin/re-pin/unpin/campaign-settle/gift at 100-copy scale.
10k-pin gas table remains a staging measurement, not claimed here.

## Item 6: fee edges

Artist fee leg never waived on commerce paths (routes to treasury when
payer is artist). Deliberate exception, labelled in app/How To and
tested exact-zero: exit send while paused/frozen/delisted waives send
fees so owners are never trapped without USDC. Buyer==affiliate,
seller==affiliate, artist==affiliate, buyer==seller revert. Sybil
affiliate (buyer's second wallet) cannot be closed on-chain and is
stated plainly: commission is capped by campaign bps and price floor;
identity-level abuse is a campaign-terms matter, not a contract claim.

## Item 7: badge triggers extended

Verified badge drops on rename, metadata change, avatar change, and
name release; re-registration by another wallet starts unverified.
Verifier rotation is two-step (propose + accept); first set is direct.

## Item 9: resume server trust

Session claims are server-signed and bound to wallet + contentHash +
role + plainBytes + totalPieces + sampleHash + sessionId + both
multipart uploadIds + expiry; stored state must match claims exactly
and recorded part etags must match before complete. Worker tests:
stale session after replacement, wrong wallet, piece-count mismatch
(fresh session, orphan abort), bad token, duplicate-complete
idempotency. Client-supplied uploadId/totalPieces/idempotency values
are never trusted — totalPieces is recomputed from plainBytes.

## Proof reproducibility (blockers 1–2, 6)

`npm run proof` = Foundry (fuzz seed 42) + app + Worker + key-server +
E2E staging suites, all from repo scripts. Registry runtime/initcode
sizes and deploy gas are reported in the fix report from
`forge build --sizes`. Push remains the browser lane's job; until the
stack is public, counts are local-reported, not independently proven —
that label stands. Canonical registry/supersession and staging/audit
remain Mr. Redd/deploy-lane decisions, not claimed closed here.
