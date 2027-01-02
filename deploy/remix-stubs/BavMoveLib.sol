// SPDX-License-Identifier: LicenseRef-Proprietary
pragma solidity 0.8.24;
import "./BavTypes.sol";
// REMIX COMPILE STUB ONLY - signatures/events/errors identical to deployed BavMoveLib.
// NEVER deploy this stub. Link the already-deployed BavMoveLib address in Remix.
library BavMoveLib {
    error BadAttestation();
    event StoragePaid(uint256 indexed trackId, address indexed creator, bytes32 indexed action, uint256 storageBytes, uint256 amount, uint256 totalStorageBytes, uint256 totalStoragePaid);
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt, uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    error BadStorage();
    event Sent(uint256 indexed tokenId, address indexed from, address indexed to, bool exitWaived);
    event KeyPending(uint256 indexed tokenId, address indexed holder);
    event WotsAnchored(uint256 indexed tokenId, bytes32 pkHash);
    event AnchorProposed(uint256 indexed tokenId, address indexed to, bytes32 pkHash);
    error DuplicateWotsLine();
    error BadQty();
    error DuplicateToken();
    error NoWotsSignature();
    function consumeAttestation(BavState storage S, address attestor, bytes32 digest, bytes calldata sig) public { revert("stub"); }
    function isFrozen(BavState storage S, uint256 trackId) public view returns (bool) { revert("stub"); }
    function quoteStorage(uint256 storageBytes) public pure returns (uint256) { revert("stub"); }
    function payStorage(BavState storage S, address storageLedger, uint256 trackId, bytes32 action, uint256 storageBytes) public { revert("stub"); }
    function pinKey(address seller, uint256 trackId, uint256 price) public pure returns (bytes32) { revert("stub"); }
    function addPin(BavState storage S, uint256 tokenId) public { revert("stub"); }
    function removePin(BavState storage S, uint256 tokenId) public { revert("stub"); }
    function page(uint256 len, uint256 cursor, uint256 limit, uint256 maxPage) public pure returns (uint256 start, uint256 n) { revert("stub"); }
    function requireUnique(uint256[] calldata ids) public pure { revert("stub"); }
    function canPlayReason(BavState storage S, uint256 tokenId, address who) public view returns (uint8) { revert("stub"); }
    function entryStatus(BavState storage S, address who, uint256 entryTrackId, address creator) public view returns (uint8) { revert("stub"); }
    function pinnedPage(BavState storage S, address seller, uint256 trackId, uint256 price, uint256 cursor, uint256 limit, uint256 maxPage) public view returns (uint256[] memory ids, uint256 nextCursor) { revert("stub"); }
    function collectionPage(BavState storage S, address who, uint256 cursor, uint256 limit, uint256 maxPage) public view returns (uint256[] memory ids, uint256[] memory tracks, bytes32[] memory anchors, uint8[] memory reasons, uint256 nextCursor) { revert("stub"); }
    function requireProposable(BavState storage S, uint256 tokenId, bytes32 pkHash) public view { revert("stub"); }
    function propose(BavState storage S, uint256 tokenId, address to, bytes32 pkHash) public { revert("stub"); }
    function move(BavState storage S, uint256 tokenId, address from, address to, bool exitWaived) public { revert("stub"); }
    function anchor(BavState storage S, uint256 tokenId, bytes32 pkHash) public { revert("stub"); }
    function recoverEth(bytes32 digest, bytes calldata sig) public pure returns (address) { revert("stub"); }
}
