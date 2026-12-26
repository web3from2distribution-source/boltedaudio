// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;

/// @title BavRestLibs — quote-receipt binding + URI/media truth (layout 3, 19)
/// @notice EXTERNAL (public) libraries, deliberately: registry runtime was
/// 24,507B (69B EIP-170 margin). QuoteLib/ValidationLib/BavMoveLib/
/// BavCoreLib are deployed once and DELEGATECALL-linked into the
/// registry (state in one BavState struct, see below), regaining a
/// multi-KB margin. Deploy pack MUST deploy+link all four libraries
/// before the registry and record their addresses; unlinked registry
/// bytecode is undeployable. Size gate: `forge build --sizes` registry
/// margin must stay >500B (asserted in BavLoopholeFixes.t.sol).
/// @notice Correction libraries for the BAV rest package. Public HEAD stated
/// d095112f. NOT deployed, NOT live, no fixed/live claim. Standing per-token
/// WOTS unlock semantics are preserved by callers; nothing here rotates it.

enum MediaType { None, MP3, MP4, WAV }

/// @notice A quote is a receipt, not a hint: every field that changes who
/// gets paid is bound, plus chain, registry, fee version and expiry.
struct QuoteReceipt {
    address registry;
    uint256 chainId;
    address minter;
    uint256 trackId;
    uint256 qty;
    uint256 pricePerCopy;
    uint256 artistAmt;
    uint256 treasuryAmt;
    uint256 total;
    uint256 feeVersion;
    uint256 expectedFirstTokenId;
    uint256 expiry; // unix seconds; 0 is never valid at execution
}

library QuoteLib {
    error QuoteMismatch();
    error StaleQuote();

    function hashQuote(QuoteReceipt memory q) public pure returns (bytes32) {
        return keccak256(abi.encode(
            "BAV-QUOTE-v2", q.registry, q.chainId, q.minter, q.trackId, q.qty,
            q.pricePerCopy, q.artistAmt, q.treasuryAmt, q.total, q.feeVersion,
            q.expectedFirstTokenId, q.expiry));
    }

    /// @dev Recompute-and-compare: caller passes the freshly computed quote;
    /// any split substitution with the same total still reverts, because
    /// artistAmt/treasuryAmt/price/feeVersion are compared individually.
    function verify(QuoteReceipt calldata supplied, QuoteReceipt memory fresh, bytes32 suppliedHash)
        public view returns (bytes32)
    {
        if (supplied.expiry == 0 || block.timestamp > supplied.expiry) revert StaleQuote();
        if (supplied.registry != address(this) || supplied.chainId != block.chainid) revert QuoteMismatch();
        if (supplied.minter != fresh.minter || supplied.trackId != fresh.trackId
            || supplied.qty != fresh.qty || supplied.pricePerCopy != fresh.pricePerCopy
            || supplied.artistAmt != fresh.artistAmt || supplied.treasuryAmt != fresh.treasuryAmt
            || supplied.total != fresh.total || supplied.feeVersion != fresh.feeVersion
            || supplied.expectedFirstTokenId != fresh.expectedFirstTokenId) revert QuoteMismatch();
        bytes32 h = hashQuote(fresh);
        // expiry is part of the supplied receipt, so hash the supplied form
        QuoteReceipt memory s = supplied;
        if (hashQuote(s) != suppliedHash) revert QuoteMismatch();
        return h;
    }
}

library ValidationLib {
    error BadMediaType();
    error BadContentHash();
    error BadURI();
    error CoverRequired();

    uint256 internal constant MAX_URI_BYTES = 512;

    function endsWith(string calldata s, string memory suffix) internal pure returns (bool) {
        bytes calldata b = bytes(s);
        bytes memory suf = bytes(suffix);
        if (b.length < suf.length) return false;
        for (uint256 i = 0; i < suf.length; i++) {
            if (b[b.length - suf.length + i] != suf[i]) return false;
        }
        return true;
    }
    function startsWith(string calldata s, string memory prefix) internal pure returns (bool) {
        bytes calldata b = bytes(s);
        bytes memory pre = bytes(prefix);
        if (b.length < pre.length) return false;
        for (uint256 i = 0; i < pre.length; i++) if (b[i] != pre[i]) return false;
        return true;
    }
    function _lenOk(string calldata s) private pure returns (bool) {
        uint256 n = bytes(s).length;
        return n > 0 && n <= MAX_URI_BYTES;
    }
    /// @notice Ciphertext URI truth: encrypted container only, never a plain
    /// master. DECISION D-URI-SCHEMES: https:// and ipfs:// accepted here;
    /// adding a scheme is a new library version, not an app-side string.
    function requireCiphertextURI(string calldata uri) public pure {
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
        if (!endsWith(uri, ".boltenc")) revert BadURI();
    }
    /// @notice Ruling 31A: uploaded-cover form ONLY. The worker stores a
    /// cover content-addressed as cover/<sha256>.<ext> and serves it at
    /// <base>/cover/<sha256>.<ext>; that exact path form is the only
    /// coverURI createTrack/setCover accept:
    ///   https://<host>/cover/<64 lowercase hex>.<jpg|png|webp>
    /// and nothing after it (no query/fragment/extra segment/trailing
    /// slash). Arbitrary external https, ipfs://, data:, http:, .jpeg,
    /// uppercase hex/ext, and prefix paths (/x/cover/...) all revert.
    /// The host is NOT pinned: the contract cannot know the worker
    /// origin (it may move), so the enforceable truth is scheme + exact
    /// content-addressed path; the name binds the image bytes wherever
    /// the uploaded cover is served from.
    function requireCoverURI(string calldata uri) public pure {
        bytes calldata b = bytes(uri);
        if (b.length == 0) revert CoverRequired();
        if (!_lenOk(uri) || !startsWith(uri, "https://")) revert BadURI();
        uint256 extLen = 0;
        if (endsWith(uri, ".jpg") || endsWith(uri, ".png")) extLen = 3;
        else if (endsWith(uri, ".webp")) extLen = 4;
        else revert BadURI();
        // Suffix "/cover/" (7) + hex (64) + "." (1) + ext = 72 + extLen.
        uint256 n = b.length;
        if (n < 8 + 1 + 72 + extLen) revert BadURI(); // https:// + host + suffix
        uint256 p = n - (72 + extLen); // index of "/cover/"
        if (b[p] != "/" || b[p + 1] != "c" || b[p + 2] != "o" || b[p + 3] != "v"
            || b[p + 4] != "e" || b[p + 5] != "r" || b[p + 6] != "/"
            || b[p + 71] != ".") revert BadURI();
        for (uint256 i = p + 7; i < p + 71; i++) { // 64 lowercase hex
            bytes1 c = b[i];
            if (!((c >= "0" && c <= "9") || (c >= "a" && c <= "f"))) revert BadURI();
        }
        // Host b[8..p): one authority, no path/query/fragment/userinfo.
        // Labels plus optional :port (digits) only; ends alphanumeric.
        bool port = false;
        for (uint256 i = 8; i < p; i++) {
            bytes1 c = b[i];
            bool digit = c >= "0" && c <= "9";
            bool alnum = digit || (c >= "a" && c <= "z") || (c >= "A" && c <= "Z");
            if (port) { if (!digit) revert BadURI(); }
            else if (c == ":") port = true;
            else if (!alnum && c != "." && c != "-") revert BadURI();
            if ((i == 8 || i == p - 1) && !alnum) revert BadURI();
        }
    }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI) public pure {
        if (mt == MediaType.None) revert BadMediaType();
        if (contentHash == bytes32(0)) revert BadContentHash();
        requireCiphertextURI(mediaURI);
        requireCiphertextURI(sampleURI); // ruling 45: sample mandatory
        requireCoverURI(coverURI);
    }
    /// @notice Server-issued binding the key server must match before key
    /// release: artist + content + ciphertext + media type, one hash.
    function bindingHash(address artist, bytes32 contentHash, string calldata mediaURI, MediaType mt)
        public pure returns (bytes32)
    {
        return keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist, contentHash,
            keccak256(bytes(mediaURI)), uint8(mt)));
    }
}

/// @notice Rate/quota + attestation interfaces (layout 20). Off-chain
/// enforcement is primary (app/server TS); on-chain hooks are the backstop.
interface IRateQuota {
    /// @return allowed false => caller must revert/429 with retryAfterSeconds
    function checkAndConsume(address who, bytes32 action, uint256 cost)
        external returns (bool allowed, uint256 retryAfterSeconds);
    function quotaOf(address who, bytes32 action) external view returns (uint256 limit, uint256 windowSeconds);
}
interface IStorageAttestor {
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool);
    function lastAttestation(bytes32 contentHash)
        external view returns (address attestor, uint256 bytesStored, bytes32 manifestHash, uint256 asOf);
}
interface IChargebackEscrow {
    function hold(bytes32 orderId, address payer, address payee, uint256 amount, uint256 releaseAt) external;
    function release(bytes32 orderId) external;
    function clawback(bytes32 orderId, uint256 amount, bytes32 reasonHash) external;
}

/// Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
enum KeyState { None, Anchored, PendingKey, Revoked }
struct BavPin { address seller; uint256 price; bool active; }
struct BavTrack { address artist; uint256 price; bytes32 contentHash; MediaType mediaType;
    string mediaURI; string sampleURI; string coverURI;
    bytes32 bindingHash; bool attested; bool frozen; bool delisted; bool explicit; bool exists; }
struct BavSlotConsent { uint64 expiry; uint16 maxBps; uint32 qtyLeft; }
struct BavFees { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
    uint256 sendArtistFee; uint256 sendTreasuryFee; }
interface IBavUsdc {
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}

/// @notice All registry mappings in one storage struct: the size split.
/// Registry holds `BavState internal S` plus scalars/ABI entry points and
/// DELEGATECALLs the libraries below with S (one storage ref, no stub
/// blow-up). Deploy pack MUST deploy+link QuoteLib, ValidationLib,
/// BavMoveLib, BavCoreLib before the registry and record addresses;
/// unlinked registry bytecode is undeployable. Size gate: registry
/// runtime margin must stay >500B (`forge build --sizes`, asserted in
/// test-foundry/BavLoopholeFixes.t.sol).
struct BavState {
    BavFees fees;
    mapping(bytes32 => bool) attestationUsed;
    mapping(address => bool) profiles;
    mapping(uint256 => BavTrack) tracks;
    mapping(uint256 => address) ownerOf;
    mapping(uint256 => uint256) tokenTrack;
    mapping(uint256 => uint256) tokenMintPrice; // ruling 12A snapshot
    mapping(uint256 => bytes32) wots;
    mapping(bytes32 => uint256) anchorUsedBy; // one line, one token
    mapping(bytes32 => bool) tomb; // once-standing line never reusable
    mapping(uint256 => bytes32) proposed; // gift line awaiting recipient consent
    mapping(uint256 => KeyState) keyState;
    mapping(uint256 => BavPin) pins;
    mapping(address => mapping(uint256 => bool)) heard;
    mapping(address => uint256) balanceOf;
    mapping(address => uint256[]) ownerTokens;
    mapping(uint256 => uint256) ownerIndex;
    mapping(address => mapping(uint256 => uint256[])) anchored;
    mapping(uint256 => uint256) anchoredIndex;
    mapping(address => uint256[]) anchoredAny; // entry: any BAV NFT
    mapping(uint256 => uint256) anchoredAnyIndex;
    mapping(address => mapping(uint256 => uint256)) unanchored;
    mapping(bytes32 => uint256[]) pinBucket;
    mapping(uint256 => uint256) pinIndex;
    mapping(address => uint256) tracksCreatedDay;
    mapping(address => uint256) tracksCreatedCount;
    mapping(uint256 => uint256) delistedAt;
    mapping(address => uint256) slotIntentNonce;
    mapping(bytes32 => uint256) trackByContent; // ruling 21A uniqueness
    mapping(uint256 => bytes32) rightsHash; // ruling 21A rights attestation
    mapping(bytes32 => BavSlotConsent) slotConsent; // ruling 19A seller consent
}

/// Move/anchor/index/view bodies. Events/errors mirror registry
/// signatures exactly, so log topics and revert selectors match.
library BavMoveLib {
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
    function _indexAnchored(BavState storage S, address who, uint256 trackId, uint256 id) internal {
        S.anchoredIndex[id] = S.anchored[who][trackId].length;
        S.anchored[who][trackId].push(id);
        S.anchoredAnyIndex[id] = S.anchoredAny[who].length;
        S.anchoredAny[who].push(id);
    }
    function _unindexAnchored(BavState storage S, address who, uint256 trackId, uint256 id) internal {
        uint256[] storage b = S.anchored[who][trackId];
        uint256 i = S.anchoredIndex[id]; uint256 last = b[b.length - 1];
        b[i] = last; S.anchoredIndex[last] = i; b.pop();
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
        uint256 trackId = S.tokenTrack[tokenId];
        delete S.proposed[tokenId];
        if (old != bytes32(0)) {
            S.tomb[old] = true; // transferred line never reusable
            delete S.anchorUsedBy[old]; S.wots[tokenId] = bytes32(0);
            _unindexAnchored(S, from, trackId, tokenId);
        } else S.unanchored[from][trackId]--;
        S.unanchored[to][trackId]++;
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
            address who = S.ownerOf[tokenId]; uint256 trackId = S.tokenTrack[tokenId];
            S.unanchored[who][trackId]--;
            _indexAnchored(S, who, trackId, tokenId);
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
library BavCoreLib {
    event ProfileCreated(address indexed who);
    event TrackCreated(uint256 indexed trackId, address indexed artist, uint256 price,
        MediaType mediaType, bytes32 bindingHash, bool attested);
    event CoverChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldCoverHash, bytes32 newCoverHash, string newCoverURI);
    event Minted(address indexed minter, uint256 indexed trackId, uint256 firstTokenId, uint256 qty);
    event MintReceipt(address indexed minter, uint256 indexed trackId, uint256 qty,
        uint256 grossPaid, uint256 receivedBack, uint256 netCost, bytes32 quoteHash);
    /// Ruling 49A exact receipt: every leg is the amount ACTUALLY moved
    /// to that payee (self-legs are 0, artist-leg redirect to treasury
    /// counts as treasury, affiliate commission is its own leg);
    /// artist+seller+affiliate+treasury == total == payer balance delta.
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt,
        uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event SampleResult(address indexed who, uint256 indexed trackId, uint8 code, uint256 paid);
    event WotsRevoked(uint256 indexed tokenId, bytes32 oldPkHash);
    event SlotConsentSet(address indexed seller, uint256 indexed trackId, uint256 price, uint256 maxBps, uint256 qty, uint256 expiry);
    error PausedErr(); error Frozen(); error Delisted(); error BadQty(); error BadPrice();
    error NotTokenOwner(); error NotPinned(); error MaxTotal(); error Allowance();
    error Balance(); error NotRouter(); error ZeroAddr(); error AnchorMismatch();
    error FirstId(); error PinBelowFloor(); error NoWotsSignature();
    error DuplicateWotsLine(); error RateLimited(); error BadAttestation();
    error TrackMissing(); error SelfTransfer(); error BadBps(); error SelfDealing();
    error SameCover(); error BadIntent(); error BadWotsLine();
    error DuplicateContent(); error NoSellerConsent();

    function _track(BavState storage S, uint256 id) internal view returns (BavTrack storage t) {
        t = S.tracks[id]; if (!t.exists) revert TrackMissing();
    }
    function _tradable(BavTrack storage t) internal view {
        if (t.frozen) revert Frozen();
        if (t.delisted) revert Delisted();
    }
    function profile(BavState storage S, address who) public {
        if (!S.profiles[who]) { S.profiles[who] = true; emit ProfileCreated(who); }
    }
    function _preflight(IBavUsdc usdc, address payer, uint256 total) internal view {
        if (total == 0) return;
        if (usdc.allowance(payer, address(this)) < total) revert Allowance();
        if (usdc.balanceOf(payer) < total) revert Balance();
    }
    /// Ruling 49A: returns amount actually moved (0 for a self-leg).
    function _pay(IBavUsdc usdc, address payer, address to, uint256 amt)
        internal returns (uint256 moved) {
        if (amt == 0 || to == payer) return 0;
        require(usdc.transferFrom(payer, to, amt), "USDC");
        return amt;
    }
    /// Artist leg: payer==artist redirects to treasury (never waived).
    /// Returns (movedToArtist, movedToTreasury) for exact breakdown.
    function _payArtistLeg(IBavUsdc usdc, address treasury, address payer, address artist, uint256 amt)
        internal returns (uint256 toArtist, uint256 toTreasury) {
        if (payer == artist) toTreasury = _pay(usdc, payer, treasury, amt);
        else toArtist = _pay(usdc, payer, artist, amt);
    }
    function _breakdown(address payer, bytes32 action, uint256 a, uint256 s,
        uint256 aff, uint256 tr) internal {
        emit FeeBreakdown(payer, action, a, s, aff, tr, a + s + aff + tr);
    }

    function getTrack(BavState storage S, uint256 id)
        public view returns (address, uint256, bytes32, MediaType, string memory,
            string memory, string memory, bytes32, bool, bool, bool, bool) {
        BavTrack storage t = S.tracks[id];
        return (t.artist, t.price, t.contentHash, t.mediaType, t.mediaURI, t.sampleURI,
            t.coverURI, t.bindingHash, t.attested, t.frozen, t.delisted, t.exists);
    }
    function quoteMint(BavState storage S, address minter, uint256 trackId, uint256 qty,
        uint256 minBulk, uint256 maxBatch)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        BavTrack storage t = _track(S, trackId);
        if (minter == address(0)) revert ZeroAddr();
        if (qty != 1 && (qty < minBulk || qty > maxBatch)) revert BadQty();
        artistAmt = (minter == t.artist) ? 0 : t.price * qty;
        treasuryAmt = S.fees.mintFee * qty;
        total = artistAmt + treasuryAmt;
    }
    function quoteBuyPinned(BavState storage S, address buyer, uint256 tokenId)
        public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        if (buyer == address(0)) revert ZeroAddr();
        if (buyer == p.seller) revert SelfTransfer();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        artistAmt = p.seller == t.artist ? 0 : S.fees.sendArtistFee;
        sellerAmt = p.price; treasuryAmt = S.fees.sendTreasuryFee;
        total = artistAmt + sellerAmt + treasuryAmt;
    }
    function verifyAttestation(BavState storage S, address attestor,
        uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI, uint256 expiry, bytes calldata sig)
        public {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        bytes32 digest = keccak256(abi.encode(bh, price, keccak256(bytes(sampleURI)),
            keccak256(bytes(coverURI)), block.chainid, address(this), expiry));
        if (S.attestationUsed[digest]) revert BadAttestation();
        if (BavMoveLib.recoverEth(digest, sig) != attestor) revert BadAttestation();
        S.attestationUsed[digest] = true;
    }
    /// Ruling 21A rights attestation: attestor signs artist+content+rights
    /// hash+terms; one-time digest, expiry, chain+registry bound.
    function verifyRightsAttestation(BavState storage S, address attestor,
        uint256 price, bytes32 contentHash, bytes32 rightsHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        uint256 expiry, bytes calldata sig) public {
        if (attestor == address(0) || rightsHash == bytes32(0) || block.timestamp > expiry)
            revert BadAttestation();
        bytes32 digest = keccak256(abi.encode("BAV-RIGHTS-v2", msg.sender, contentHash,
            rightsHash, price, mediaType, keccak256(bytes(mediaURI)),
            keccak256(bytes(sampleURI)), keccak256(bytes(coverURI)),
            block.chainid, address(this), expiry));
        if (S.attestationUsed[digest]) revert BadAttestation();
        if (BavMoveLib.recoverEth(digest, sig) != attestor) revert BadAttestation();
        S.attestationUsed[digest] = true;
    }
    function createTrack(BavState storage S, uint256 nextTrackId, bool attestorSet,
        uint256 minWorkPrice, uint256 maxPerDay,
        uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        bool attested) public returns (uint256 id) {
        if (attestorSet && !attested) revert BadAttestation();
        if (price < minWorkPrice) revert BadPrice();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI, sampleURI, coverURI);
        if (S.trackByContent[contentHash] != 0) revert DuplicateContent(); // 21A
        uint256 day = block.timestamp / 1 days;
        if (S.tracksCreatedDay[msg.sender] != day) {
            S.tracksCreatedDay[msg.sender] = day; S.tracksCreatedCount[msg.sender] = 0;
        }
        if (++S.tracksCreatedCount[msg.sender] > maxPerDay) revert RateLimited();
        profile(S, msg.sender);
        id = nextTrackId;
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        S.tracks[id] = BavTrack(msg.sender, price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, bh, attested, false, false, false, true);
        S.trackByContent[contentHash] = id;
        emit TrackCreated(id, msg.sender, price, mediaType, bh, attested);
        emit CoverChanged(id, msg.sender, bytes32(0), keccak256(bytes(coverURI)), coverURI);
    }
    function setCover(BavState storage S, uint256 trackId, string calldata coverURI) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        ValidationLib.requireCoverURI(coverURI);
        bytes32 oldHash = keccak256(bytes(t.coverURI));
        if (keccak256(bytes(coverURI)) == oldHash) revert SameCover();
        t.coverURI = coverURI;
        emit CoverChanged(trackId, msg.sender, oldHash, keccak256(bytes(coverURI)), coverURI);
    }
    function mint(BavState storage S, IBavUsdc usdc, address treasury, uint256 nextTokenId,
        uint256 minBulk, uint256 maxBatch, uint256 trackId, uint256 qty,
        uint256 expectedFirst, uint256 maxTotal, bytes32[] memory hashes, bytes32 quoteHash)
        public returns (uint256) {
        BavTrack storage t = _track(S, trackId);
        _tradable(t);
        if (hashes.length != qty) revert AnchorMismatch();
        if (expectedFirst != nextTokenId) revert FirstId();
        (uint256 artistAmt, uint256 treasuryAmt, uint256 total) =
            quoteMint(S, msg.sender, trackId, qty, minBulk, maxBatch);
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, msg.sender, total);
        profile(S, msg.sender);
        uint256 first = nextTokenId;
        for (uint256 i = 0; i < qty; i++) {
            if (hashes[i] == bytes32(0)) revert NoWotsSignature();
            if (S.anchorUsedBy[hashes[i]] != 0 || S.tomb[hashes[i]]) revert DuplicateWotsLine();
            uint256 id = nextTokenId++;
            S.ownerOf[id] = msg.sender; S.tokenTrack[id] = trackId;
            S.tokenMintPrice[id] = t.price;
            S.wots[id] = hashes[i]; S.anchorUsedBy[hashes[i]] = id;
            S.keyState[id] = KeyState.Anchored; S.balanceOf[msg.sender]++;
            S.ownerIndex[id] = S.ownerTokens[msg.sender].length;
            S.ownerTokens[msg.sender].push(id);
            BavMoveLib._indexAnchored(S, msg.sender, trackId, id);
        }
        uint256 paidArtist = _pay(usdc, msg.sender, t.artist, artistAmt);
        uint256 paidTreasury = _pay(usdc, msg.sender, treasury, treasuryAmt);
        uint256 netCost = paidArtist + paidTreasury;
        emit Minted(msg.sender, trackId, first, qty);
        // 49A gross/back/net: gross = quoted total, receivedBack = self
        // legs that never left the payer, net = actual balance delta.
        emit MintReceipt(msg.sender, trackId, qty, total, total - netCost, netCost, quoteHash);
        _breakdown(msg.sender, "MINT", paidArtist, 0, 0, paidTreasury);
        return nextTokenId;
    }
    function hearSample(BavState storage S, IBavUsdc usdc, uint256 trackId) public returns (uint8) {
        BavTrack storage t = _track(S, trackId);
        _tradable(t);
        profile(S, msg.sender);
        if (msg.sender == t.artist) { emit SampleResult(msg.sender, trackId, 1, 0); return 1; }
        if (S.heard[msg.sender][trackId]) { emit SampleResult(msg.sender, trackId, 2, 0); return 2; }
        S.heard[msg.sender][trackId] = true;
        _preflight(usdc, msg.sender, S.fees.sampleFee);
        uint256 paid = _pay(usdc, msg.sender, t.artist, S.fees.sampleFee);
        emit SampleResult(msg.sender, trackId, 0, paid);
        _breakdown(msg.sender, "SAMPLE", paid, 0, 0, 0);
        return 0;
    }
    function pinForSale(BavState storage S, IBavUsdc usdc, address treasury,
        uint256 minPinPrice, uint256 tokenId, uint256 price) public {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
        if (price < minPinPrice) revert PinBelowFloor();
        _tradable(S.tracks[S.tokenTrack[tokenId]]);
        _preflight(usdc, msg.sender, S.fees.pinFee);
        BavMoveLib.removePin(S, tokenId);
        S.pins[tokenId] = BavPin(msg.sender, price, true);
        BavMoveLib.addPin(S, tokenId);
        uint256 paid = _pay(usdc, msg.sender, treasury, S.fees.pinFee);
        emit Pinned(tokenId, msg.sender, price);
        _breakdown(msg.sender, "PIN", 0, 0, 0, paid);
    }
    function buyPinned(BavState storage S, IBavUsdc usdc, address treasury,
        uint256 tokenId, uint256 maxTotal, bytes32 anchor) public {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        _tradable(t);
        (uint256 a, uint256 s, uint256 tr, uint256 total) =
            quoteBuyPinned(S, msg.sender, tokenId);
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, msg.sender, total);
        address seller = p.seller;
        BavMoveLib.removePin(S, tokenId);
        profile(S, msg.sender);
        BavMoveLib.move(S, tokenId, seller, msg.sender, false);
        if (anchor != bytes32(0)) BavMoveLib.anchor(S, tokenId, anchor);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        uint256 ps = _pay(usdc, msg.sender, seller, s);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "BUY_PINNED", pa, ps, 0, ptr);
    }
    function _sendQuote(BavState storage S, BavTrack storage t, bool paused)
        internal view returns (uint256 a, uint256 tr, uint256 total, bool exitWaived) {
        // Owner pause/freeze waives for all; artist delist waives only
        // non-artist holders (artist cannot manufacture own waiver).
        exitWaived = paused || t.frozen || (t.delisted && msg.sender != t.artist);
        if (!exitWaived) { a = S.fees.sendArtistFee; tr = S.fees.sendTreasuryFee; total = a + tr; }
    }
    function sendCopy(BavState storage S, IBavUsdc usdc, address treasury, bool paused,
        uint256 tokenId, address to, bytes32 anchor) public {
        if (to == msg.sender) revert SelfTransfer();
        if (S.ownerOf[tokenId] != msg.sender || to == address(0)) revert NotTokenOwner();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, t, paused);
        _preflight(usdc, msg.sender, total);
        if (anchor != bytes32(0)) BavMoveLib.requireProposable(S, tokenId, anchor);
        BavMoveLib.removePin(S, tokenId);
        profile(S, to);
        BavMoveLib.move(S, tokenId, msg.sender, to, exitWaived);
        if (anchor != bytes32(0)) BavMoveLib.propose(S, tokenId, to, anchor);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "SEND", pa, 0, 0, ptr);
    }
    function sendBatch(BavState storage S, IBavUsdc usdc, address treasury, bool paused,
        uint256 maxBatch, uint256[] calldata tokenIds, address to, bytes32[] memory anchors)
        public {
        if (tokenIds.length == 0 || tokenIds.length > maxBatch || to == address(0)) revert BadQty();
        if (to == msg.sender) revert SelfTransfer();
        BavMoveLib.requireUnique(tokenIds);
        uint256 trackId = S.tokenTrack[tokenIds[0]];
        BavTrack storage t = S.tracks[trackId];
        // Ruling 24B: batch send fee is FLAT — one send fee total for the
        // whole batch regardless of copy count (1 copy == 100 copies),
        // split artist/treasury exactly as a single sendCopy. NOT per
        // copy. (Mint/pin/sample/buyPinned/slot-settle fees are separate
        // actions and unchanged.) quoteTransfer returns this same total.
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, t, paused);
        _preflight(usdc, msg.sender, total);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            if (S.ownerOf[tokenIds[i]] != msg.sender) revert NotTokenOwner();
            if (S.tokenTrack[tokenIds[i]] != trackId) revert BadQty();
            if (anchors.length != 0) {
                BavMoveLib.requireProposable(S, tokenIds[i], anchors[i]);
                for (uint256 j = 0; j < i; j++)
                    if (anchors[j] == anchors[i]) revert DuplicateWotsLine();
            }
            BavMoveLib.removePin(S, tokenIds[i]);
            BavMoveLib.move(S, tokenIds[i], msg.sender, to, exitWaived);
            if (anchors.length != 0) BavMoveLib.propose(S, tokenIds[i], to, anchors[i]);
        }
        profile(S, to);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "SEND_BATCH", pa, 0, 0, ptr);
    }
    function anchorBatch(BavState storage S, uint256 maxBatch,
        uint256[] calldata tokenIds, bytes32[] calldata pkHashes) public {
        if (tokenIds.length == 0 || tokenIds.length > maxBatch
            || tokenIds.length != pkHashes.length) revert BadQty();
        BavMoveLib.requireUnique(tokenIds);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            if (S.ownerOf[tokenIds[i]] != msg.sender) revert NotTokenOwner();
            BavMoveLib.anchor(S, tokenIds[i], pkHashes[i]);
        }
    }
    function revokeAnchor(BavState storage S, uint256 tokenId) public {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
        bytes32 old = S.wots[tokenId];
        if (old == bytes32(0)) revert BadWotsLine();
        S.tomb[old] = true; // revoked line is dead forever
        delete S.anchorUsedBy[old]; S.wots[tokenId] = bytes32(0);
        BavMoveLib._unindexAnchored(S, msg.sender, S.tokenTrack[tokenId], tokenId);
        S.unanchored[msg.sender][S.tokenTrack[tokenId]]++;
        S.keyState[tokenId] = KeyState.Revoked;
        emit WotsRevoked(tokenId, old);
    }
    function slotIntentDigest(address registry, uint256 nonce, address buyer, address seller,
        uint256 trackId, uint256 qty, uint256 pricePerCopy, address affiliate,
        uint256 commissionBps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry)
        public view returns (bytes32) {
        // All fields fixed-width except the domain string: packed is unambiguous.
        return keccak256(abi.encodePacked("BAV-SLOT-INTENT-v2", registry, block.chainid,
            buyer, seller, trackId, qty, pricePerCopy, affiliate, commissionBps,
            maxTotal, keccak256(abi.encode(anchors)), nonce, expiry));
    }
    function settle(BavState storage S, IBavUsdc usdc, address treasury, address router,
        bool paused, uint256 minPinPrice, uint256 maxBatch,
        address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry, bytes calldata buyerSig)
        public returns (uint256 total) {
        if (msg.sender != router) revert NotRouter();
        if (expiry == 0 || block.timestamp > expiry) revert BadIntent();
        bytes32 digest = slotIntentDigest(address(this), S.slotIntentNonce[buyer], buyer, seller,
            trackId, qty, pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry);
        if (BavMoveLib.recoverEth(digest, buyerSig) != buyer) revert BadIntent();
        S.slotIntentNonce[buyer]++; // one intent, one settlement; replay dies
        if (paused) revert PausedErr();
        BavTrack storage t = _track(S, trackId);
        _tradable(t);
        if (pricePerCopy < minPinPrice) revert PinBelowFloor();
        if (qty == 0 || qty > maxBatch) revert BadQty();
        if (buyer == address(0) || seller == address(0)) revert ZeroAddr();
        if (buyer == seller) revert SelfTransfer();
        if (commissionBps > 5_000) revert BadBps();
        { // Ruling 19A seller consent: router settles only consented slots.
          BavSlotConsent storage c = S.slotConsent[
              keccak256(abi.encode(seller, trackId, pricePerCopy))];
          if (c.qtyLeft < qty || commissionBps > c.maxBps
              || (c.expiry != 0 && block.timestamp > c.expiry))
              revert NoSellerConsent();
          c.qtyLeft -= uint32(qty);
        }
        if (commissionBps > 0 && (affiliate == address(0) || affiliate == seller
            || affiliate == buyer || affiliate == t.artist)) revert SelfDealing();
        uint256 artistAmt = seller == t.artist ? 0 : S.fees.sendArtistFee * qty;
        uint256 treasuryAmt = S.fees.sendTreasuryFee * qty;
        uint256 gross = pricePerCopy * qty;
        uint256 commission = (gross * commissionBps) / 10_000;
        uint256 sellerAmt = gross - commission;
        total = artistAmt + gross + treasuryAmt;
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, buyer, total);
        bytes32 k = BavMoveLib.pinKey(seller, trackId, pricePerCopy);
        if (S.pinBucket[k].length < qty) revert NotPinned();
        profile(S, buyer);
        uint256[] memory ids = new uint256[](qty);
        for (uint256 i = 0; i < qty; i++) ids[i] = S.pinBucket[k][i];
        for (uint256 i = 0; i < qty; i++) {
            BavMoveLib.removePin(S, ids[i]);
            BavMoveLib.move(S, ids[i], seller, buyer, false);
            if (anchors.length != 0) BavMoveLib.anchor(S, ids[i], anchors[i]);
        }
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, buyer, t.artist, artistAmt);
        uint256 ps = _pay(usdc, buyer, seller, sellerAmt);
        uint256 paff = commission > 0 ? _pay(usdc, buyer, affiliate, commission) : 0;
        ptr += _pay(usdc, buyer, treasury, treasuryAmt);
        _breakdown(buyer, "SLOT_BUY", pa, ps, paff, ptr);
    }
}
