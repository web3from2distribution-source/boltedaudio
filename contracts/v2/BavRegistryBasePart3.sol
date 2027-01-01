// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryBasePart2.sol";

abstract contract BavRegistryBasePart3 is BavRegistryBasePart2 {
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
