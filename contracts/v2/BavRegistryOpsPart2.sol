// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryOpsPart1.sol";

abstract contract BavRegistryOpsPart2 is BavRegistryOpsPart1 {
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
