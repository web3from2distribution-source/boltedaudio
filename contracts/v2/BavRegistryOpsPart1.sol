// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryBasePart3.sol";

abstract contract BavRegistryOpsPart1 is BavRegistryBasePart3 {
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
}
