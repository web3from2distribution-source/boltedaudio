// SPDX-License-Identifier: LicenseRef-Proprietary
pragma solidity 0.8.24;
import "./BavTypes.sol";
// REMIX COMPILE STUB ONLY - signatures/events/errors identical to deployed ValidationLib.
// NEVER deploy this stub. Link the already-deployed ValidationLib address in Remix.
library ValidationLib {
    error BadMediaType();
    error BadContentHash();
    error BadURI();
    error CoverRequired();
    function requireCiphertextURI(string memory uri) public pure { revert("stub"); }
    function requireCoverURI(string memory uri) public pure { revert("stub"); }
    function requireTracklistURI(string calldata uri) public pure { revert("stub"); }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string memory mediaURI, string memory sampleURI, string memory coverURI) public pure { revert("stub"); }
    function bindingHash(address artist, bytes32 contentHash, string memory mediaURI, MediaType mt) public pure returns (bytes32) { revert("stub"); }
}
