// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";

library BavMoveLib {
    error BadAttestation();
    /// Single-use attestation consume (shrink): used? signer? mark.
    function consumeAttestation(BavState storage S, address attestor,
        bytes32 digest, bytes calldata sig) public {
        if (S.attestationUsed[digest]) revert BadAttestation();
        if (recoverEth(digest, sig) != attestor) revert BadAttestation();
        S.attestationUsed[digest] = true;
    }
    /// Audit fix 6: freeze is capped (30d max, set in freezeTrack);
    /// effective frozen = flag set AND cap not yet passed. Owned
    /// playback/entry are never revoked either way (13A+B).
    function isFrozen(BavState storage S, uint256 trackId) public view returns (bool) {
        return S.tracks[trackId].frozen && block.timestamp < S.frozenUntil[trackId];
    }
    event StoragePaid(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 storageBytes, uint256 amount,
        uint256 totalStorageBytes, uint256 totalStoragePaid);
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt,
        uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    error BadStorage();
    /// Residual 3 quote parity: IDENTICAL to BavStorageLedger._quote
    /// for one year — MB-ceil (1 MB = 1,000,000 bytes) x 450 micro-USDC
    /// ($0.45/GB-year), $0.01/year minimum. 1 MB = 10,000, 1 GB = 450,000.
    function quoteStorage(uint256 storageBytes) public pure returns (uint256) {
        if (storageBytes == 0 || storageBytes > 1e12) revert BadStorage();
        // Ceil to whole MB first, then price: intentional rounding
        // (quote parity with ledger), not precision loss.
        // slither-disable-next-line divide-before-multiply
        uint256 amt = ((storageBytes + 999_999) / 1_000_000) * 450;
        return amt < 10_000 ? 10_000 : amt;
    }
    /// Residual 4: creator storage charge ESCROWS in BavStorageLedger
    /// as a committed entry (paidUntil + 90d grace + never-delete,
    /// linear vesting to earnedPayee). No instant treasury payment and
    /// no creator==treasury free leg. Ledger pulls USDC from creator
    /// (app approves the ledger). escrowId is unique per charge:
    /// cumulative charged bytes strictly increase per track.
    function payStorage(BavState storage S, address storageLedger,
        uint256 trackId, bytes32 action, uint256 storageBytes) public {
        uint256 amt = quoteStorage(storageBytes);
        bytes32 escrowId = keccak256(abi.encode("BAV-STORAGE-ESCROW-v1",
            address(this), trackId, action, S.trackStorageBytes[trackId],
            storageBytes));
        uint256 moved = IBavStorageLedger(storageLedger).prepayFor(
            escrowId, msg.sender, storageBytes, 1);
        if (moved != amt) revert BadStorage();
        S.trackStorageBytes[trackId] += storageBytes;
        S.trackStoragePaid[trackId] += moved;
        emit StoragePaid(trackId, msg.sender, action, storageBytes, moved,
            S.trackStorageBytes[trackId], S.trackStoragePaid[trackId]);
        // Treasury leg = escrowed for earnedPayee, vests over the year.
        emit FeeBreakdown(msg.sender, "STORAGE", 0, 0, 0, moved, moved);
    }
    event Sent(uint256 indexed tokenId, address indexed from, address indexed to, bool exitWaived);
    event KeyPending(uint256 indexed tokenId, address indexed holder);
    event WotsAnchored(uint256 indexed tokenId, bytes32 pkHash);
    event AnchorProposed(uint256 indexed tokenId, address indexed to, bytes32 pkHash);
    error DuplicateWotsLine(); error BadQty(); error DuplicateToken(); error NoWotsSignature();

    function _addOwner(BavState storage S, address who, uint256 id) internal {
        S.ownerIndex[id] = S.ownerTokens[who].length; S.ownerTokens[who].push(id);
    }
    function _removeOwner(BavState storage S, address who, uint256 id) internal {
        uint256[] storage b = S.ownerTokens[who]; uint256 i = S.ownerIndex[id];
        uint256 last = b[b.length - 1]; b[i] = last; S.ownerIndex[last] = i; b.pop();
    }
    function _indexAnchored(BavState storage S, address who, uint256 id) internal {
        S.anchoredAnyIndex[id] = S.anchoredAny[who].length;
        S.anchoredAny[who].push(id);
    }
    function _unindexAnchored(BavState storage S, address who, uint256 id) internal {
        uint256[] storage a = S.anchoredAny[who];
        uint256 j = S.anchoredAnyIndex[id]; uint256 lastAny = a[a.length - 1];
        a[j] = lastAny; S.anchoredAnyIndex[lastAny] = j; a.pop();
    }
    function pinKey(address seller, uint256 trackId, uint256 price) public pure returns (bytes32) {
        return keccak256(abi.encode(seller, trackId, price));
    }
    function addPin(BavState storage S, uint256 tokenId) public {
        BavPin storage p = S.pins[tokenId];
        bytes32 k = pinKey(p.seller, S.tokenTrack[tokenId], p.price);
        S.pinIndex[tokenId] = S.pinBucket[k].length; S.pinBucket[k].push(tokenId);
    }
    function removePin(BavState storage S, uint256 tokenId) public {
        BavPin storage p = S.pins[tokenId]; if (!p.active) return;
        bytes32 k = pinKey(p.seller, S.tokenTrack[tokenId], p.price);
        uint256[] storage b = S.pinBucket[k]; uint256 i = S.pinIndex[tokenId];
        uint256 last = b[b.length - 1]; b[i] = last; S.pinIndex[last] = i; b.pop();
        delete S.pins[tokenId]; delete S.pinIndex[tokenId];
    }
    function page(uint256 len, uint256 cursor, uint256 limit, uint256 maxPage)
        public pure returns (uint256 start, uint256 n) {
        if (limit == 0 || limit > maxPage) revert BadQty();
        start = cursor > len ? len : cursor;
        n = len - start; if (n > limit) n = limit;
    }
    function requireUnique(uint256[] calldata ids) public pure {
        for (uint256 i = 0; i < ids.length; i++)
            for (uint256 j = i + 1; j < ids.length; j++)
                if (ids[i] == ids[j]) revert DuplicateToken();
    }
    function canPlayReason(BavState storage S, uint256 tokenId, address who)
        public view returns (uint8) {
        if (S.ownerOf[tokenId] == address(0)) return 7;
        if (!S.profiles[who]) return 2;
        if (S.ownerOf[tokenId] != who) return 3;
        if (S.keyState[tokenId] == KeyState.Revoked) return 8;
        if (S.wots[tokenId] == bytes32(0)) return 4;
        return 0;
    }
    function entryStatus(BavState storage S, address who, uint256 entryTrackId, address creator)
        public view returns (uint8) {
        if (entryTrackId == 0) return 2;
        if (who == creator) return 1; // sole bypass
        if (!S.profiles[who]) return 3;
        if (S.anchoredAny[who].length != 0) return 0; // any BAV NFT
        return S.balanceOf[who] != 0 ? 5 : 4;
    }
    function pinnedPage(BavState storage S, address seller, uint256 trackId, uint256 price,
        uint256 cursor, uint256 limit, uint256 maxPage)
        public view returns (uint256[] memory ids, uint256 nextCursor) {
        uint256[] storage b = S.pinBucket[pinKey(seller, trackId, price)];
        (uint256 start, uint256 n) = page(b.length, cursor, limit, maxPage);
        ids = new uint256[](n);
        for (uint256 i = 0; i < n; i++) ids[i] = b[start + i];
        nextCursor = start + n;
    }
    function collectionPage(BavState storage S, address who, uint256 cursor, uint256 limit,
        uint256 maxPage) public view returns (uint256[] memory ids, uint256[] memory tracks,
            bytes32[] memory anchors, uint8[] memory reasons, uint256 nextCursor) {
        uint256[] storage mine = S.ownerTokens[who];
        (uint256 start, uint256 n) = page(mine.length, cursor, limit, maxPage);
        ids = new uint256[](n); tracks = new uint256[](n);
        anchors = new bytes32[](n); reasons = new uint8[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 id = mine[start + i];
            ids[i] = id; tracks[i] = S.tokenTrack[id]; anchors[i] = S.wots[id];
            reasons[i] = canPlayReason(S, id, who);
        }
        nextCursor = start + n;
    }
    function requireProposable(BavState storage S, uint256 tokenId, bytes32 pkHash) public view {
        if (pkHash == bytes32(0)) revert NoWotsSignature();
        if (S.tomb[pkHash] || S.anchorUsedBy[pkHash] != 0 || S.wots[tokenId] == pkHash)
            revert DuplicateWotsLine();
    }
    function propose(BavState storage S, uint256 tokenId, address to, bytes32 pkHash) public {
        S.proposed[tokenId] = pkHash; // PendingKey stands until recipient anchors
        emit AnchorProposed(tokenId, to, pkHash);
    }
    function move(BavState storage S, uint256 tokenId, address from, address to, bool exitWaived)
        public {
        bytes32 old = S.wots[tokenId];
        delete S.proposed[tokenId];
        if (old != bytes32(0)) {
            S.tomb[old] = true; // transferred line never reusable
            delete S.anchorUsedBy[old]; S.wots[tokenId] = bytes32(0);
            _unindexAnchored(S, from, tokenId);
        }
        S.keyState[tokenId] = KeyState.PendingKey; // never playable until anchored
        S.ownerOf[tokenId] = to; S.balanceOf[from]--; S.balanceOf[to]++;
        _removeOwner(S, from, tokenId); _addOwner(S, to, tokenId);
        emit Sent(tokenId, from, to, exitWaived);
        emit KeyPending(tokenId, to);
    }
    function anchor(BavState storage S, uint256 tokenId, bytes32 pkHash) public {
        if (pkHash == bytes32(0)) revert NoWotsSignature();
        if (S.tomb[pkHash]) revert DuplicateWotsLine();
        uint256 usedBy = S.anchorUsedBy[pkHash];
        if (usedBy != 0 && usedBy != tokenId) revert DuplicateWotsLine();
        bytes32 old = S.wots[tokenId];
        if (old != bytes32(0) && old != pkHash) {
            S.tomb[old] = true; delete S.anchorUsedBy[old];
        }
        delete S.proposed[tokenId]; // owner anchoring = consent
        if (old == bytes32(0)) {
            _indexAnchored(S, S.ownerOf[tokenId], tokenId);
        }
        S.wots[tokenId] = pkHash; S.anchorUsedBy[pkHash] = tokenId;
        S.keyState[tokenId] = KeyState.Anchored;
        emit WotsAnchored(tokenId, pkHash);
    }
    /// EIP-191 recover over a bytes32 digest; address(0) on any bad sig
    /// (length, v, high-s malleable twin). Caller compares to expected.
    function recoverEth(bytes32 digest, bytes calldata sig) public pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r; bytes32 s; uint8 v;
        assembly { r := calldataload(sig.offset) s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64))) }
        if (v != 27 && v != 28) return address(0);
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0)
            return address(0);
        return ecrecover(keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32", digest)), v, r, s);
    }
}

/// Core commerce bodies split out of the registry for EIP-170 margin.
/// msg.sender/address(this) are the registry's under DELEGATECALL.
/// Events/errors mirror registry signatures exactly.
