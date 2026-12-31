// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;

/// @title BavProfileIdentity — split from BavStorageAndIdentity.sol 2026-12-31
/// @notice Signed profile metadata, address-first; ruling 48C no badge,
/// wallet is identity, duplicate names allowed. Self-contained, no
/// imports. Logic unchanged from the combined file.

/// @notice Signed profile metadata (layout 22). Ruling 40C (Mr. Redd,
/// 2026-12-25): duplicate display names allowed; WALLET ADDRESS is the
/// identity, name is only a label. No first-claim name squatting.
/// Ruling 48C: NO verified badge; wallet profile is identity.
contract BavProfileIdentity {
    struct Profile { bytes32 nameHash; string avatarURI; bytes32 metadataHash;
        uint256 updatedAt; }
    address public owner;
    address public pendingOwner;
    uint256 public pendingOwnerEta; // fix 6
    mapping(address => Profile) public profiles;
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event ProfileSet(address indexed who, bytes32 indexed nameHash, bytes32 metadataHash);
    event NameReleased(address indexed who, bytes32 indexed nameHash);
    error NotOwner(); error BadSignature(); error StaleProfile(); error NoProfile();
    constructor() { owner = msg.sender; }
    function proposeOwner(address next) external {
        if (msg.sender != owner) revert NotOwner();
        if (next == address(0)) revert NotOwner();
        pendingOwner = next; pendingOwnerEta = block.timestamp + 7 days;
        emit OwnerProposed(next); }
    function cancelOwnerProposal() external {
        if (msg.sender != owner) revert NotOwner();
        pendingOwner = address(0); pendingOwnerEta = 0; }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || pendingOwner == address(0)
            || block.timestamp > pendingOwnerEta) revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); pendingOwnerEta = 0;
        emit OwnerAccepted(owner); }

    function profileDigest(address who, bytes32 nameHash, bytes32 metadataHash, uint256 expiry)
        public view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode("BAV-PROFILE-v2", who, nameHash, metadataHash,
                block.chainid, address(this), expiry))));
    }
    function setProfile(bytes32 nameHash, string calldata avatarURI, bytes32 metadataHash,
        uint256 expiry, bytes calldata sig) external {
        if (block.timestamp > expiry) revert StaleProfile();
        if (nameHash == bytes32(0) || bytes(avatarURI).length > 512) revert BadSignature();
        if (sig.length != 65) revert BadSignature();
        bytes32 r; bytes32 s; uint8 v;
        assembly { r := calldataload(sig.offset) s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64))) }
        if (v != 27 && v != 28) revert BadSignature();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0)
            revert BadSignature();
        if (ecrecover(profileDigest(msg.sender, nameHash, metadataHash, expiry), v, r, s) != msg.sender)
            revert BadSignature();
        profiles[msg.sender] = Profile(nameHash, avatarURI, metadataHash, block.timestamp);
        emit ProfileSet(msg.sender, nameHash, metadataHash);
    }
    function releaseName() external {
        bytes32 old = profiles[msg.sender].nameHash;
        profiles[msg.sender].nameHash = bytes32(0);
        emit NameReleased(msg.sender, old);
    }
}
