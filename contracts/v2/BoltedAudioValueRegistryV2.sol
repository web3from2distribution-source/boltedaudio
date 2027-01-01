// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BoltedAudioValueRegistryV2.sol for Remix (page froze on the
/// 800-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryBase.sol";

/// Registry part 2 of 2 (part 1: BavRegistryBase.sol — state, events,
/// errors, constructor, quotes, create/living-work admin). Deploy THIS
/// contract; BavRegistryBase is abstract and never deployed alone.
contract BoltedAudioValueRegistryV2 is BavRegistryBase {
    struct FeeSchedule { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
        uint256 sendArtistFee; uint256 sendTreasuryFee; }
    constructor(address usdc_, address treasury_, address storageLedger_,
        FeeSchedule memory fees_, uint256 minPinPrice_)
        BavRegistryBase(usdc_, treasury_, storageLedger_,
            BavFees(fees_.mintFee, fees_.sampleFee, fees_.pinFee,
                fees_.sendArtistFee, fees_.sendTreasuryFee), minPinPrice_) {}

    function claimV1Genesis(uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash, string calldata coverURI,
        uint256 durationMinutes, bool explicit, uint256 storageBytes)
        external notPaused nonReentrant returns (uint256 id) {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.claimPlain(S, storageLedger,
            id, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY, v1TrackId,
            price, contentHash, mediaType, mediaURI, sampleURI, sampleHash,
            coverURI, durationMinutes, explicit, storageBytes);
    }
    function claimV1GenesisAttested(uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash, string calldata coverURI,
        uint256 durationMinutes, bool explicit, uint256 storageBytes,
        uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.claimAttested(S, storageLedger,
            id, S.bindingAttestor, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            v1TrackId, price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes,
            expiry, sig);
    }
    /// Ruling 19C: creator rights transfer by propose + accept (the
    /// accepting address may be a multisig). No instant/silent handover;
    /// owners, tokens, WOTS lines, history are untouched.
    function proposeCreatorTransfer(uint256 trackId, address to) external {
        BavCoreLib.proposeCreatorTransfer(S, trackId, to);
    }
    function acceptCreatorTransfer(uint256 trackId) external {
        BavCoreLib.acceptCreatorTransfer(S, trackId);
    }
    function cancelCreatorTransfer(uint256 trackId) external {
        BavCoreLib.cancelCreatorTransfer(S, trackId);
    }
    function partCount(uint256 trackId) external view returns (uint256) {
        return S.parts[trackId].length;
    }
    function getPart(uint256 trackId, uint256 partIndex) external view
        returns (bytes32 contentHash, MediaType mediaType, string memory mediaURI,
            uint256 durationMinutes, uint256 version, bool explicit) {
        return BavCoreLib.getPart(S, trackId, partIndex);
    }
    /// Bounded sequence page (creator order); never unbounded.
    function partsPage(uint256 trackId, uint256 cursor, uint256 limit)
        external view returns (bytes32[] memory hashes, uint8[] memory mediaTypes,
            string[] memory mediaURIs, uint256[] memory durations,
            uint256 nextCursor) {
        return BavCoreLib.partsPage(S, MAX_PAGE, trackId, cursor, limit);
    }
    function workMinutes(uint256 trackId) external view returns (uint256) {
        return S.totalMinutes[trackId];
    }
    function workVersion(uint256 trackId) external view returns (uint256) {
        return S.workVersion[trackId];
    }
    function priceFloor(uint256 trackId) external view returns (uint256) {
        return BavCoreLib.priceFloor(S, trackId, MIN_WORK_PRICE);
    }
    /// Ruling 9A (Mr. Redd, 2026-12-25): cover is presentation only,
    /// never rights or unlock. Artist may fix cover art any time —
    /// including while S.paused/frozen/delisted (e.g. a rights-issue fix) —
    /// and ONLY coverURI changes: contentHash, media/sample URIs, price,
    /// binding, pins, tokens, anchors, canPlay/canEnter are untouched.
    /// Every change appends immutable CoverChanged history (old/new
    /// hash, time, creator), so buyers can prove the cover at purchase.
    /// Ruling 31A: coverURI must be uploaded-cover form only
    /// (https://<host>/cover/<64 lowercase hex>.<jpg|png|webp>), on
    /// createTrack (all variants) and here; arbitrary external/ipfs/
    /// data URIs revert in ValidationLib.requireCoverURI.
    function setCover(uint256 trackId, string calldata coverURI,
        uint256 storageBytes) external nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        BavTradeLib.setCover(S, storageLedger, trackId,
            coverURI, storageBytes);
    }
    function setCoverAttested(uint256 trackId, string calldata coverURI,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        external nonReentrant {
        BavTradeLib.setCoverAttested(S, storageLedger,
            trackId, coverURI, storageBytes, expiry, sig);
    }
    function delistTrack(uint256 trackId, bool delisted) external {
        BavCoreLib.delistTrack(S, RELIST_COOLDOWN, trackId, delisted);
    }
    // Catalog truth views (layout 21): chain is source, indexer must match.
    function getTrack(uint256 id) external view returns (address artist, uint256 price,
        bytes32 contentHash, MediaType mediaType, string memory mediaURI, string memory sampleURI,
        string memory coverURI, bytes32 bindingHash, bool attested, bool frozen, bool delisted, bool exists) {
        return BavCoreLib.getTrack(S, id);
    }
    function trackExists(uint256 id) external view returns (bool) { return S.tracks[id].exists; }
    function pinnedCount(address seller, uint256 trackId, uint256 price) public view returns (uint256) {
        return S.pinBucket[BavMoveLib.pinKey(seller, trackId, price)].length;
    }
    /// Bounded pin-bucket page; never returns an unbounded array.
    function pinnedPage(address seller, uint256 trackId, uint256 price,
        uint256 cursor, uint256 limit) external view
        returns (uint256[] memory ids, uint256 nextCursor) {
        return BavMoveLib.pinnedPage(S, seller, trackId, price, cursor, limit, MAX_PAGE);
    }

    // ---- mint: expected id everywhere + explicit WOTS errors (6,8) ----
    function bulkMint(uint256 trackId, uint256 qty, uint256 expectedFirstTokenId,
        uint256 maxTotal, bytes32[] calldata wotsPkHashes) external notPaused nonReentrant {
        if (qty < MIN_BULK || qty > MAX_BATCH) revert BadQty();
        _mint(trackId, qty, expectedFirstTokenId, maxTotal, wotsPkHashes, bytes32(0));
    }
    /// @notice ABI break vs rebuild: expectedTokenId is now required, so a
    /// front-running mint cannot steal the predicted per-token pattern.
    function mintCopy(uint256 trackId, uint256 expectedTokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        _requireLine(wotsPkHash);
        bytes32[] memory h = new bytes32[](1); h[0] = wotsPkHash;
        _mint(trackId, 1, expectedTokenId, maxTotal, h, bytes32(0));
    }
    function mintWithQuote(QuoteReceipt calldata q, bytes32 quoteHash, bytes32[] calldata wotsPkHashes)
        external notPaused nonReentrant {
        BavCoreLib.verifyMintQuote(S, address(this), FEE_VERSION, S.nextTokenId,
            MIN_BULK, MAX_BATCH, q, quoteHash);
        _mint(q.trackId, q.qty, q.expectedFirstTokenId, q.total, wotsPkHashes, quoteHash);
    }
    function _mint(uint256 trackId, uint256 qty, uint256 expectedFirst, uint256 maxTotal,
        bytes32[] memory hashes, bytes32 quoteHash) internal {
        S.nextTokenId = BavTradeLib.mint(S, usdc, treasury, S.nextTokenId,
            MIN_BULK, MAX_BATCH, trackId, qty, expectedFirst, maxTotal, hashes, quoteHash);
    }

    /// @notice Explicit result codes; artist/repeat are named, never silent.
    function hearSample(uint256 trackId) external notPaused nonReentrant returns (uint8 code) {
        return BavTradeLib.hearSample(S, usdc, trackId);
    }
    function sampleStatus(address who, uint256 trackId) external view returns (uint8) {
        return BavCoreLib.sampleStatus(S, who, trackId);
    }

    // ---- pin / buy (layout 24) ----
    function pinForSale(uint256 tokenId, uint256 price) external notPaused nonReentrant {
        BavTradeLib.pinForSale(S, usdc, treasury, MIN_PIN_PRICE, tokenId, price);
    }
    function unpinFromSale(uint256 tokenId) external { BavCoreLib.unpinFromSale(S, tokenId); }
    function buyPinned(uint256 tokenId, uint256 maxTotal) external notPaused nonReentrant {
        _buyPinned(tokenId, maxTotal, bytes32(0));
    }
    /// @notice Anchored buy: pattern is bound to this exact tokenId in the
    /// same tx, no prediction race (layout 8). Zero hash = explicit error.
    function buyPinnedAndAnchor(uint256 tokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        _requireLine(wotsPkHash);
        _buyPinned(tokenId, maxTotal, wotsPkHash);
    }
    function _buyPinned(uint256 tokenId, uint256 maxTotal, bytes32 anchor) internal {
        BavTradeLib.buyPinned(S, usdc, treasury, tokenId, maxTotal, anchor);
    }

    // ---- send/gift: exit transfers survive pause/freeze (layout 25) ----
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
