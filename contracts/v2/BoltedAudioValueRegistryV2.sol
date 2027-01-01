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
import "./BavRegistryOps.sol";

/// Registry part 2 of 2 (part 1: BavRegistryBase.sol — state, events,
/// errors, constructor, quotes, create/living-work admin). Deploy THIS
/// contract; BavRegistryBase is abstract and never deployed alone.
contract BoltedAudioValueRegistryV2 is BavRegistryOps {
    struct FeeSchedule { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
        uint256 sendArtistFee; uint256 sendTreasuryFee; }
    constructor(address usdc_, address treasury_, address storageLedger_,
        FeeSchedule memory fees_, uint256 minPinPrice_)
        BavRegistryState(usdc_, treasury_, storageLedger_,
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
}
