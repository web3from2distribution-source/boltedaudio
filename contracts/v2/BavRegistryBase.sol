// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry part: quotes, create/living-work admin (Remix size split
/// 2027-01-01). State/constructor in BavRegistryState.sol.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryState.sol";

abstract contract BavRegistryBase is BavRegistryState {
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
    function revokeSlotConsent(uint256 trackId, uint256 price) external {
        BavCoreLib.revokeSlotConsent(S, trackId, price);
    }
    /// Ruling 34B (Mr. Redd, 2026-12-25): NO admin takedown. A track
    /// stays up; no S.owner lever removes commerce/play (sabotage surface
    /// rejected). Uploader bears rights liability (21A attestation).
    /// Ruling 35B: explicit is a LABEL ONLY — artist-set, no age gate,
    /// no commerce/play restriction.
    event TrackExplicitSet(uint256 indexed trackId, bool explicit);
    function setExplicit(uint256 trackId, bool explicit) external {
        BavCoreLib.setExplicit(S, trackId, explicit);
    }
    /// Ruling 11C: per-part explicit label (on only, work follows).
    function setPartExplicit(uint256 trackId, uint256 partIndex) external {
        BavCoreLib.setPartExplicit(S, trackId, partIndex);
    }
    function partExplicitOf(uint256 trackId, uint256 partIndex)
        external view returns (bool) {
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        return S.parts[trackId][partIndex].explicit;
    }
    /// Ruling 42A: multisig S.owner + timelocks. Initial attestor wiring
    /// instant at deploy; rotation proposed publicly, executed after
    /// ROUTER_DELAY. Treasury/USDC/fees are immutable; pause/freeze are
    /// emergency-only and never revoke owned playback (10A/34B).
    event BindingAttestorProposed(address indexed attestor, uint256 eta);
    function setBindingAttestor(address a) external onlyOwner {
        BavCoreLib.setBindingAttestor(S, ROUTER_DELAY, a);
    }
    function executeBindingAttestorRotation() external onlyOwner {
        BavCoreLib.executeBindingAttestorRotation(S, GOVERNANCE_WINDOW);
    }
    function cancelBindingAttestorProposal() external onlyOwner {
        BavCoreLib.cancelAttestorProposal(S);
    }
    /// Ruling 12A (Mr. Redd, 2026-12-25): creator-set, prospective only.
    /// New mints use new price; existing copies keep tokenMintPrice and
    /// any pin price. Outstanding quotes die via receipt price binding.
    function setPrice(uint256 trackId, uint256 price) external {
        BavCoreLib.setPrice(S, MIN_WORK_PRICE, trackId, price);
    }
    /// Living-work rulings 1-4 (Mr. Redd, 2026-12-26): creator appends
    /// parts in creator order (existing owners gain them free, same
    /// token/WOTS line) or replaces a part (newest plays, old hash in
    /// permanent history, no delete). newPrice is prospective only and
    /// must clear the penny-per-minute floor for the new total.
    /// Ruling 12A: once S.bindingAttestor is set, every part needs its
    /// attestation (plain paths revert); until then unattested parts
    /// mirror unattested genesis and must be labelled so.
    function addPart(uint256 trackId, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, uint256 durationMinutes, uint256 newPrice,
        uint256 storageBytes, bool explicit) external notPaused nonReentrant
        returns (uint256 partIndex) {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        return BavTradeLib.addPart(S, storageLedger,
            MIN_WORK_PRICE, trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit);
    }
    function addPartAttested(uint256 trackId, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes,
        bool explicit, uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant returns (uint256 partIndex) {
        return BavTradeLib.addPartAttested(S, storageLedger,
            MIN_WORK_PRICE, trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit, expiry, sig);
    }
    function replacePart(uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes, bool explicit)
        external notPaused nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        BavTradeLib.replacePart(S, storageLedger,
            MIN_WORK_PRICE, trackId, partIndex, contentHash, mediaType,
            mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function replacePartAttested(uint256 trackId, uint256 partIndex,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) external notPaused nonReentrant {
        BavTradeLib.replacePartAttested(S, storageLedger,
            MIN_WORK_PRICE, trackId, partIndex, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit, expiry, sig);
    }
    /// Ruling 5B (Mr. Redd, 2026-12-26): sample updates with public
    /// history; supersedes ruling 54 sample-lock. Creator pays added
    /// storage (7A). Owners/sample buyers keep access.
    function setSample(uint256 trackId, string calldata sampleURI,
        bytes32 sampleHash, uint256 storageBytes)
        external notPaused nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        BavCoreLib.setSample(S, storageLedger, trackId,
            sampleURI, sampleHash, storageBytes);
    }
    /// Ruling 12A: attested sample update (verified hash/bytes).
    function setSampleAttested(uint256 trackId, string calldata sampleURI,
        bytes32 sampleHash, uint256 storageBytes, uint256 expiry,
        bytes calldata sig) external notPaused nonReentrant {
        BavTradeLib.setSampleAttested(S, storageLedger,
            trackId, sampleURI, sampleHash, storageBytes, expiry, sig);
    }
    /// Ruling 6B: tracklist updates with public history (cover: 9A).
    function setTracklist(uint256 trackId, string calldata tracklistURI,
        uint256 storageBytes) external notPaused nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        BavCoreLib.setTracklist(S, storageLedger,
            trackId, tracklistURI, storageBytes);
    }
    /// Ruling 12A: attested tracklist update (verified URI/bytes).
    function setTracklistAttested(uint256 trackId, string calldata tracklistURI,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant {
        BavTradeLib.setTracklistAttested(S, storageLedger,
            trackId, tracklistURI, storageBytes, expiry, sig);
    }
    function tracklistOf(uint256 trackId) external view returns (string memory) {
        return S.tracks[trackId].tracklistURI;
    }
    function sampleHashOf(uint256 trackId) external view returns (bytes32) {
        return S.tracks[trackId].sampleHash;
    }
    function storageBytesOf(uint256 trackId) external view returns (uint256) {
        return S.trackStorageBytes[trackId];
    }
    function storagePaidOf(uint256 trackId) external view returns (uint256) {
        return S.trackStoragePaid[trackId];
    }
    /// Ruling 7A quote (residual 3 parity): one year, MB-ceil x 450
    /// micro-USDC ($0.45/GB-year), $0.01 minimum — identical to
    /// BavStorageLedger.quotePrepay(bytes, 1); escrowed there.
    function quoteStorage(uint256 storageBytes) external pure returns (uint256) {
        return BavMoveLib.quoteStorage(storageBytes);
    }
    /// Ruling 16A: a V1 work migrates as the genesis part (part 0) of
    /// a living V2 work; each V1 id claims exactly once. Attested path
    /// required once S.bindingAttestor is set (12A).
}
