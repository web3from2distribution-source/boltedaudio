// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryOpsPart2.sol";

abstract contract BavRegistryFinalPart1 is BavRegistryOpsPart2 {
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
}
