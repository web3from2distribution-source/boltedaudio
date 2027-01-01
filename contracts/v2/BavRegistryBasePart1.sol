// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryStatePart2.sol";

abstract contract BavRegistryBasePart1 is BavRegistryStatePart2 {
    // ---- quotes + receipts (layout 1,2,3) ----
    function quoteMint(address minter, uint256 trackId, uint256 qty)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteMint(S, minter, trackId, qty, MIN_BULK, MAX_BATCH);
    }
    function quoteMintReceipt(address minter, uint256 trackId, uint256 qty, uint256 expiry)
        public view returns (QuoteReceipt memory q, bytes32 quoteHash) {
        return BavCoreLib.quoteMintReceipt(S, address(this), FEE_VERSION,
            S.nextTokenId, MIN_BULK, MAX_BATCH, minter, trackId, qty, expiry);
    }
    /// @notice Send quote, ruling 24B: this ONE total is the fee for a
    /// single sendCopy AND for a whole sendBatch/sendBatchAndAnchor of
    /// any copy count (flat, never multiplied by copies) — interfaces
    /// must not scale it by batch size. Exit-waived states quote 0,
    /// exactly what execution charges (pause/freeze waive for all;
    /// delist waives non-artist holders only, mirroring _sendQuote).
    function quoteTransfer(address sender, uint256 trackId)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteTransfer(S, S.paused, sender, trackId);
    }
    function quoteBuyPinned(address buyer, uint256 tokenId)
        public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteBuyPinned(S, buyer, tokenId);
    }

    function registerProfile() external { BavCoreLib.profile(S, msg.sender); }
    function _requireTokenOwner(uint256 tokenId) internal view {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
    }
    function _requireLine(bytes32 h) internal pure {
        if (h == bytes32(0)) revert NoWotsSignature();
    }
    // ---- track creation with truth validation (layout 19,20,22) ----
    /// Living work: durationMinutes is the genesis part length (>=45);
    /// price must clear $0.45 and a penny per minute (ruling 4C).
    function createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) external notPaused nonReentrant returns (uint256 id) {
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes);
    }
    /// @notice Attested path: server that stored the ciphertext signs the
    /// binding (EIP-191 over bindingHash+chain+registry+expiry). Required
    /// once S.bindingAttestor is set (D-BINDING); until then tracks are
    /// created unattested and MUST be labelled so in catalog/UI.
    function createTrackAttested(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createTrackAttested(S, storageLedger,
            id, S.bindingAttestor, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            price, contentHash, mediaType, mediaURI, sampleURI, sampleHash,
            coverURI, durationMinutes, explicit, storageBytes, expiry, sig);
    }
    function _createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) internal returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createPlain(S, storageLedger, id,
            S.bindingAttestor != address(0), MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            price, contentHash, mediaType, mediaURI, sampleURI, sampleHash,
            coverURI, durationMinutes, explicit, storageBytes);
    }
    /// Ruling 21A: rights-attested creation (attestor signs rights hash).
    function createTrackRightsAttested(uint256 price, bytes32 contentHash, bytes32 rightsHash,
        MediaType mediaType, string calldata mediaURI, string calldata sampleURI,
        bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes,
        bool explicit, uint256 storageBytes, uint256 expiry,
        bytes calldata sig) external notPaused nonReentrant returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createRights(S, storageLedger,
            id, S.bindingAttestor, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            rightsHash, price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes,
            expiry, sig);
    }
    /// Ruling 19A seller consent for router slot settlement. Seller sets
    /// own consent; campaigns router records it from createCampaign.
    function setSlotConsent(uint256 trackId, uint256 price, uint256 maxBps,
        uint256 qty, uint256 expiry) external {
        _recordSlotConsent(msg.sender, trackId, price, maxBps, qty, expiry);
    }
    function recordSlotConsent(address seller, uint256 trackId, uint256 price,
        uint256 maxBps, uint256 qty, uint256 expiry) external {
        if (msg.sender != S.commissionRouter) revert NotRouter();
        _recordSlotConsent(seller, trackId, price, maxBps, qty, expiry);
    }
    function _recordSlotConsent(address seller, uint256 trackId, uint256 price,
        uint256 maxBps, uint256 qty, uint256 expiry) internal {
        BavCoreLib.recordSlotConsent(S, MIN_PIN_PRICE, seller, trackId, price,
            maxBps, qty, expiry);
    }
}
