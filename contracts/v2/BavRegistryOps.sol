// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry part: send/gift, entry, governance (Remix size split
/// 2027-01-01). Deploy BoltedAudioValueRegistryV2, never this alone.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryBase.sol";

abstract contract BavRegistryOps is BavRegistryBase {
    /// @notice D-PAUSED-EXIT: while S.paused or track frozen/delisted, S.owner
    /// exit send is allowed and send fees are waived (exitWaived=true).
    /// Normal sends keep the canonical fee split. Plain ERC-721 stays blocked.
    function sendCopy(uint256 tokenId, address to) external nonReentrant {
        _sendCopy(tokenId, to, bytes32(0));
    }
    /// @notice Gift + PROPOSED recipient line (invite flow): the sender
    /// cannot make a line standing for someone else. Token moves into
    /// PendingKey; recipient consents by anchoring that line (or their
    /// own) in their own tx, only then canPlay/canEnter open.
    function sendCopyAndAnchor(uint256 tokenId, address to, bytes32 recipientPkHash)
        external nonReentrant {
        _requireLine(recipientPkHash);
        _sendCopy(tokenId, to, recipientPkHash);
    }
    function _sendCopy(uint256 tokenId, address to, bytes32 anchor) internal {
        BavTradeLib.sendCopy(S, usdc, treasury, S.paused, tokenId, to, anchor);
    }
    /// @notice Ruling 24B: flat batch fee — one send fee total for the
    /// batch (quoteTransfer), however many copies (<=100 operational).
    function sendBatch(uint256[] calldata tokenIds, address to) external nonReentrant {
        _sendBatch(tokenIds, to, new bytes32[](0));
    }
    function sendBatchAndAnchor(uint256[] calldata tokenIds, address to,
        bytes32[] calldata recipientPkHashes) external nonReentrant {
        if (recipientPkHashes.length != tokenIds.length) revert AnchorMismatch();
        _sendBatch(tokenIds, to, recipientPkHashes);
    }
    function _sendBatch(uint256[] calldata tokenIds, address to, bytes32[] memory anchors) internal {
        BavTradeLib.sendBatch(S, usdc, treasury, S.paused,
            MAX_OPERATIONAL_BATCH, tokenIds, to, anchors);
    }
    function transferFrom(address, address, uint256) external pure { revert PlainTransferBlocked(); }

    // ---- anchor / re-anchor / revoke / recovery (layout 9,10) ----
    function anchorTokenWots(uint256 tokenId, bytes32 pkHash) external {
        _requireTokenOwner(tokenId);
        BavMoveLib.anchor(S, tokenId, pkHash);
    }
    /// Anchor proof-of-possession is LOCAL ONLY (Exodus re-review item 8):
    /// the app verifies the loaded line recovers to pkHash for the exact
    /// registry/wallet/token/track/chain unlock challenge before calling
    /// anchorTokenWots/anchorBatch. The standing WOTS signature itself is
    /// NEVER sent on-chain: public calldata would publish the unlock line
    /// and any second-digest use would weaken the one-time pattern. Plain
    /// anchoring is S.owner-only; a wrong pkHash can only self-lock that
    /// copy (re-anchor/revoke heals it) and cannot steal playback, which
    /// still needs the real line + fresh wallet signature at key release.
    function anchorBatch(uint256[] calldata tokenIds, bytes32[] calldata pkHashes) external {
        BavTradeLib.anchorBatch(S, MAX_OPERATIONAL_BATCH, tokenIds, pkHashes);
    }
    /// @notice Revocation ceremony step: S.owner clears a compromised/lost line.
    /// Recovery = revoke + anchorBatch with a freshly generated seed/pattern
    /// set + reprint (app design docs/KEYFILE_RECOVERY.md). Old line then
    /// fails canPlay/key-release because the anchor no longer matches.
    function revokeAnchor(uint256 tokenId) external {
        BavTradeLib.revokeAnchor(S, tokenId);
    }
    /// @notice Explicit play-gate reason. 0=OK 2=NO_PROFILE 3=NOT_OWNER
    /// 4=PENDING_KEY 7=NO_TOKEN 8=REVOKED. Paid-playback remedy (Exodus
    /// fix-first): pause/freeze/delist stop NEW commerce only; they never
    /// revoke an owned+anchored copy's playback, so no refund is owed for
    /// a right that was not taken. Codes 1/5/6 retired, never returned.
    /// No creator/masterkey bypass: owned + anchored always required.
    function canPlayReason(uint256 tokenId, address who) public view returns (uint8) {
        return BavMoveLib.canPlayReason(S, tokenId, who);
    }
    function canPlay(uint256 tokenId, address who) public view returns (bool) {
        return canPlayReason(tokenId, who) == 0;
    }

    // ---- entry gate / masterkeys (layout 11, contract side) ----
    /// @notice Set-once gate activation. S.entryTrackId records the invite
    /// work/creator for display+bypass, but ENTRY IS ANY BAV NFT: owning
    /// at least one anchored copy of ANY work enters (mass-invite, easily
    /// accessible). Dormant (0) until set; app/server label dormant ungated.
    /// Transfer zeroes anchor; recipient re-anchors. Creator sole bypass.
    function setEntryGate(uint256 trackId) external onlyOwner {
        BavCoreLib.setEntryGate(S, trackId);
    }
    function entryCreator() public view returns (address) {
        return S.entryTrackId == 0 ? address(0) : S.tracks[S.entryTrackId].artist;
    }
    /// @notice Representative anchored entry token held by `who`, else 0.
    /// O(1): reads the maintained anchored set, never scans holder tokens.
    function entryKeyToken(address who) public view returns (uint256) {
        return BavCoreLib.entryKeyToken(S, S.entryTrackId, who);
    }
    function hasEntryKey(address who) public view returns (bool) { return entryKeyToken(who) != 0; }
    /// @notice 0=HOLDER_OK 1=CREATOR_OK 2=DORMANT_UNGATED 3=NO_PROFILE
    /// 4=NON_HOLDER 5=HOLDER_NO_ANCHOR. Pause/freeze/delist never revoke
    /// a paid entry key (same remedy as canPlay); codes 6/7 retired. O(1).
    function entryStatus(address who) public view returns (uint8) {
        return BavMoveLib.entryStatus(S, who, S.entryTrackId, entryCreator());
    }
    function canEnter(address who) public view returns (bool) {
        uint8 st = entryStatus(who);
        return st == 0 || st == 1; // dormant (2) is NOT an entry pass
    }

    /// @notice Uniform key status for app collection list. Codes mirror
    /// canPlayReason; anchor returned for one-file line comparison.
    function keyStatus(uint256 tokenId, address who)
        external view returns (uint8 reason, uint256 trackId, bytes32 anchor) {
        return (canPlayReason(tokenId, who), S.tokenTrack[tokenId], S.wots[tokenId]);
    }
    /// @notice Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
    function keyStateOf(uint256 tokenId) external view returns (uint8) {
        return uint8(S.keyState[tokenId]);
    }
    /// @notice Bounded collection page: cursor = offset into holder's own
    /// token index, work O(limit) never O(total tokens). limit <= 100.
    function collectionPage(address who, uint256 cursor, uint256 limit)
        external view returns (uint256[] memory ids, uint256[] memory tracks,
            bytes32[] memory anchors, uint8[] memory reasons, uint256 nextCursor) {
        return BavMoveLib.collectionPage(S, who, cursor, limit, MAX_PAGE);
    }

    // ---- campaigns hook ----
    /// @notice Initial router set at deploy; rotation is timelocked and
    /// public (RouterProposed + eta), never instant. Owner should be a
    /// multisig; two-step transfer below prevents fat-finger loss. The
    /// router is NOT trusted with buyer funds: settlement additionally
    /// requires the buyer's own signed intent (below), so even a rogue
    /// router cannot force a purchase against a buyer's USDC allowance.
    function setCommissionRouter(address router) external onlyOwner {
        BavCoreLib.setCommissionRouter(S, ROUTER_DELAY, address(this), router);
    }
    function executeRouterRotation() external onlyOwner {
        BavCoreLib.executeRouterRotation(S, GOVERNANCE_WINDOW);
    }
    function cancelRouterRotation() external onlyOwner {
        S.pendingRouter = address(0); S.routerEta = 0;
    }
    /// Old router keeps settling during ROUTER_DELAY (named behaviour);
    /// proposal expires GOVERNANCE_WINDOW after eta if not executed.
    function proposeOwner(address next) external onlyOwner {
        BavCoreLib.proposeOwner(S, GOVERNANCE_WINDOW, next);
    }
    function acceptOwnership() external { BavCoreLib.acceptOwnership(S); }
    /// @notice Buyer intent digest: the exact bytes32 the buyer signs
    /// (EIP-191 signMessage over this digest). Binds registry, chain,
    /// buyer, seller, track, qty, price, affiliate, commission, maxTotal,
    /// the buyer anchor set, a one-time nonce and expiry — a router can
    /// settle ONLY this purchase, once, at or under maxTotal. Any term
    /// changed after signing (rate, price, anchors) invalidates it.
    function slotIntentDigest(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry) public view returns (bytes32) {
        return BavTradeLib.slotIntentDigest(address(this), S.slotIntentNonce[buyer], buyer, seller,
            trackId, qty, pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry);
    }
    // Deprecated pre-intent selectors are absent (no fallback): any
    // call to them reverts; buyer-signed intent is the only settle path.
    function settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        uint256 expiry, bytes calldata buyerSig)
        external nonReentrant returns (uint256 total) {
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, new bytes32[](0), expiry, buyerSig);
    }
    /// @notice Campaign settlement + buyer anchors atomically (same order
    /// as moved pinned copies). Buyer plays immediately; no anchor step.
    /// Anchors are inside the signed intent, so the router cannot swap in
    /// its own line for the buyer's copies.
    function settleSlotBuyAndAnchor(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] calldata buyerPkHashes, uint256 expiry, bytes calldata buyerSig)
        external nonReentrant returns (uint256 total) {
        if (buyerPkHashes.length != qty) revert AnchorMismatch();
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, buyerPkHashes, expiry, buyerSig);
    }
    function _settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry, bytes calldata buyerSig)
        internal returns (uint256 total) {
        return BavTradeLib.settle(S, usdc, treasury, S.commissionRouter,
            S.paused, MIN_PIN_PRICE, MAX_OPERATIONAL_BATCH, buyer, seller, trackId, qty,
            pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry, buyerSig);
    }

    function setPaused(bool p, bytes32 reasonHash) external onlyOwner {
        S.paused = p; emit Paused(p, reasonHash);
    }
    function freezeTrack(uint256 trackId, bool f, bytes32 reasonHash) external onlyOwner {
        BavCoreLib.freezeTrack(S, trackId, f, reasonHash);
    }
    function appealRemedy(uint256 trackId, bytes32 appealHash) external {
        BavCoreLib.appealRemedy(S, trackId, appealHash);
    }
    function cancelOwnerProposal() external onlyOwner {
        S.pendingOwner = address(0); S.pendingOwnerEta = 0;
    }
    /// Renounce is deliberately impossible: governance must transfer to a
    /// named successor (2-of-3 multisig ruled 2026-12-27), never vanish.
    function renounceOwnership() external pure { revert NotOwner(); }
}
