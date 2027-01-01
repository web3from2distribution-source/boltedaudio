// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryBasePart1.sol";

abstract contract BavRegistryBasePart2 is BavRegistryBasePart1 {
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
}
