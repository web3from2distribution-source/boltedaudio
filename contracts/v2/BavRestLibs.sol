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

    function endsWith(string memory s, string memory suffix) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes memory suf = bytes(suffix);
        if (b.length < suf.length) return false;
        for (uint256 i = 0; i < suf.length; i++) {
            if (b[b.length - suf.length + i] != suf[i]) return false;
        }
        return true;
    }
    function startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes memory pre = bytes(prefix);
        if (b.length < pre.length) return false;
        for (uint256 i = 0; i < pre.length; i++) if (b[i] != pre[i]) return false;
        return true;
    }
    function _lenOk(string memory s) private pure returns (bool) {
        uint256 n = bytes(s).length;
        return n > 0 && n <= MAX_URI_BYTES;
    }
    /// @notice Ciphertext URI truth: encrypted container only, never a plain
    /// master. DECISION D-URI-SCHEMES: https:// and ipfs:// accepted here;
    /// adding a scheme is a new library version, not an app-side string.
    function requireCiphertextURI(string memory uri) public pure {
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
    function requireCoverURI(string memory uri) public pure {
        bytes memory b = bytes(uri);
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
    /// Ruling 6B tracklist: https/ipfs URI only, bounded length.
    function requireTracklistURI(string calldata uri) public pure {
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
    }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string memory mediaURI,
        string memory sampleURI, string memory coverURI) public pure {
        if (mt == MediaType.None) revert BadMediaType();
        if (contentHash == bytes32(0)) revert BadContentHash();
        requireCiphertextURI(mediaURI);
        requireCiphertextURI(sampleURI); // ruling 45: sample mandatory
        requireCoverURI(coverURI);
    }
    /// @notice Server-issued binding the key server must match before key
    /// release: artist + content + ciphertext + media type, one hash.
    function bindingHash(address artist, bytes32 contentHash, string memory mediaURI, MediaType mt)
        public pure returns (bytes32)
    {
        return keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist, contentHash,
            keccak256(bytes(mediaURI)), uint8(mt)));
    }
}

interface IStorageAttestor {
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool);
    function lastAttestation(bytes32 contentHash)
        external view returns (address attestor, uint256 bytesStored, bytes32 manifestHash, uint256 asOf);
}
interface IRouterRegistry { function registry() external view returns (address); }
/// Residual 4: BavStorageLedger escrow entry point (registry-only).
interface IBavStorageLedger {
    function prepayFor(bytes32 escrowId, address payer, uint256 bytesStored,
        uint256 years_) external returns (uint256 amount);
}

/// Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
enum KeyState { None, Anchored, PendingKey, Revoked }
struct BavPin { address seller; uint256 price; bool active; }
struct BavTrack { address artist; uint256 price; bytes32 contentHash; MediaType mediaType;
    string mediaURI; string sampleURI; string coverURI; string tracklistURI; bytes32 sampleHash;
    bytes32 bindingHash; bool attested; bool frozen; bool delisted; bool explicit; bool exists; }
struct BavSlotConsent { uint64 expiry; uint16 maxBps; uint32 qtyLeft; }
/// Living work (rulings 1-4, Mr. Redd 2026-12-26): one ordered part of
/// a work. Parts append in creator order; a part may be replaced (old
/// hash stays in trackByContent + PartReplaced history, never silently
/// deleted); there is no delete. Existing owners hear the newest
/// sequence with no new mint/fee/key line.
struct BavPart { bytes32 contentHash; MediaType mediaType; string mediaURI;
    uint256 durationMinutes; uint256 version; bool explicit; }
struct BavCreate { uint256 price; bytes32 contentHash; MediaType mediaType;
    string mediaURI; string sampleURI; bytes32 sampleHash; string coverURI;
    uint256 durationMinutes; bool explicit; uint256 storageBytes; }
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
/// blow-up). BavRestLibs.sol is a FILE holding five libraries
/// (QuoteLib, ValidationLib, BavMoveLib, BavCoreLib, BavTradeLib) —
/// no contract named BavRestLibs exists. Deploy order: QuoteLib ->
/// ValidationLib -> BavMoveLib -> BavCoreLib -> BavTradeLib ->
/// BavStorageLedger -> registry (residual 4: registry ctor binds ledger);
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
    mapping(address => uint256[]) anchoredAny; // entry: any BAV NFT
    mapping(uint256 => uint256) anchoredAnyIndex;
    mapping(bytes32 => uint256[]) pinBucket;
    mapping(uint256 => uint256) pinIndex;
    mapping(address => uint256) tracksCreatedDay;
    mapping(address => uint256) tracksCreatedCount;
    mapping(uint256 => uint256) delistedAt;
    mapping(address => uint256) slotIntentNonce;
    mapping(bytes32 => uint256) trackByContent; // ruling 21A uniqueness
    mapping(uint256 => bytes32) rightsHash; // ruling 21A rights attestation
    mapping(bytes32 => BavSlotConsent) slotConsent; // ruling 19A seller consent
    mapping(uint256 => BavPart[]) parts; // living-work sequence, creator order
    mapping(uint256 => uint256) totalMinutes; // sum of current part durations
    mapping(uint256 => uint256) workVersion; // 1 at creation, +1 per living update
    mapping(uint256 => uint256) trackStorageBytes; // ruling 7A added bytes
    mapping(uint256 => uint256) trackStoragePaid; // ruling 7A USDC moved
    mapping(uint256 => uint256) v1Genesis; // ruling 16A V1 id -> V2 track
    mapping(uint256 => address) pendingCreator; // ruling 19C transfer
    // Governance scalars (size split: lib bodies operate on S).
    address owner; address pendingOwner; uint256 pendingOwnerEta;
    address commissionRouter; address pendingRouter; uint256 routerEta;
    address bindingAttestor; address pendingBindingAttestor;
    uint256 bindingAttestorEta; bool paused; uint256 entryTrackId;
    uint256 nextTokenId; uint256 nextTrackId;
    uint256 wiringDeadline; // audit fix 2: instant first-set window
    mapping(uint256 => uint256) frozenUntil; // audit fix 6: freeze cap
}

/// Move/anchor/index/view bodies. Events/errors mirror registry
/// signatures exactly, so log topics and revert selectors match.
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
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);
    /// Living-work history: genesis part index 0 at creation, then every
    /// addition. Replacement keeps old hash/duration in this log forever.
    event PartAdded(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 contentHash, MediaType mediaType,
        string mediaURI, uint256 durationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    /// Ruling 5B sample history: genesis (old=0) then every update.
    /// URI may stay the same content-addressed path; sampleHash binds
    /// the actual preview bytes, so history cannot bait-switch silently.
    event SampleChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldSampleHash, bytes32 newSampleHash, string newSampleURI,
        uint256 workVersion);
    /// Ruling 6B tracklist history, same shape as cover/sample.
    event TracklistChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldTracklistHash, bytes32 newTracklistHash,
        string newTracklistURI, uint256 workVersion);
    /// Ruling 7A: creator (never buyers/platform) pays added storage.
    event StoragePaid(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 storageBytes, uint256 amount,
        uint256 totalStorageBytes, uint256 totalStoragePaid);
    event PartReplaced(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 oldContentHash, bytes32 newContentHash,
        MediaType mediaType, string mediaURI, uint256 oldDurationMinutes,
        uint256 newDurationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    error PausedErr(); error Frozen(); error Delisted(); error BadQty(); error BadPrice();
    error NotTokenOwner(); error NotPinned(); error MaxTotal(); error Allowance();
    error Balance(); error NotRouter(); error ZeroAddr(); error AnchorMismatch();
    error FirstId(); error PinBelowFloor(); error NoWotsSignature();
    error DuplicateWotsLine(); error RateLimited(); error BadAttestation();
    error TrackMissing(); error SelfTransfer(); error BadBps(); error SelfDealing();
    error SameCover(); error BadIntent(); error BadWotsLine();
    error DuplicateContent(); error NoSellerConsent(); error BadDuration(); error BadPart();
    error Timelock(); error SameSample(); error SameTracklist(); error BadStorage(); error BadContentHash();

    function _track(BavState storage S, uint256 id) internal view returns (BavTrack storage t) {
        t = S.tracks[id]; if (!t.exists) revert TrackMissing();
    }
    function _tradable(BavState storage S, uint256 trackId) internal view {
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
        if (S.tracks[trackId].delisted) revert Delisted();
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
            t.coverURI, t.bindingHash, t.attested, BavMoveLib.isFrozen(S, id), t.delisted, t.exists);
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
        BavCreate memory c, uint256 expiry, bytes calldata sig) public {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        bytes32 digest = keccak256(abi.encode(bh, c.price, c.durationMinutes,
            keccak256(bytes(c.sampleURI)), c.sampleHash,
            keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 21A rights attestation: attestor signs artist+content+rights
    /// hash+terms; one-time digest, expiry, chain+registry bound.
    function verifyRightsAttestation(BavState storage S, address attestor,
        bytes32 rightsHash, BavCreate memory c,
        uint256 expiry, bytes calldata sig) internal {
        if (attestor == address(0) || rightsHash == bytes32(0) || block.timestamp > expiry)
            revert BadAttestation();
        bytes32 digest = keccak256(abi.encode("BAV-RIGHTS-v2", msg.sender,
            c.contentHash, rightsHash, c.price, c.durationMinutes, c.mediaType,
            keccak256(bytes(c.mediaURI)), keccak256(bytes(c.sampleURI)),
            c.sampleHash, keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 12A: every living part attested like genesis. Digest
    /// binds creator/track/part slot (type(uint256).max = append)/
    /// content/type/URI/duration/storageBytes/chain/registry/expiry.
    function verifyPartAttestation(BavState storage S, address attestor,
        uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) public {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        bytes32 digest = keccak256(abi.encode("BAV-PART-ATTEST-v1", bh,
            trackId, partIndex, durationMinutes, storageBytes, explicit,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 4C floor: $0.45 and one penny per current minute,
    /// whichever is higher. Creator may price above it, never below.
    function priceFloor(BavState storage S, uint256 trackId, uint256 minWorkPrice)
        public view returns (uint256) {
        uint256 byMinutes = S.totalMinutes[trackId] * 10_000;
        return byMinutes > minWorkPrice ? byMinutes : minWorkPrice;
    }
    function _requirePriceForMinutes(uint256 price, uint256 minutesTotal,
        uint256 minWorkPrice) internal pure {
        uint256 floor_ = minutesTotal * 10_000;
        if (floor_ < minWorkPrice) floor_ = minWorkPrice;
        if (price < floor_) revert BadPrice();
    }
    function createTrack(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet,
        uint256 minWorkPrice, uint256 maxPerDay, BavCreate memory c,
        bool attested) public returns (uint256 id) {
        if (attestorSet && !attested) revert BadAttestation();
        if (c.sampleHash == bytes32(0)) revert BadContentHash(); // fix 4
        if (c.durationMinutes < 45) revert BadDuration();
        _requirePriceForMinutes(c.price, c.durationMinutes, minWorkPrice);
        ValidationLib.requireTrackTruth(c.mediaType, c.contentHash, c.mediaURI,
            c.sampleURI, c.coverURI);
        if (S.trackByContent[c.contentHash] != 0) revert DuplicateContent();
        uint256 day = block.timestamp / 1 days;
        if (S.tracksCreatedDay[msg.sender] != day) {
            S.tracksCreatedDay[msg.sender] = day; S.tracksCreatedCount[msg.sender] = 0;
        }
        if (++S.tracksCreatedCount[msg.sender] > maxPerDay) revert RateLimited();
        profile(S, msg.sender);
        id = nextTrackId;
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        S.tracks[id] = BavTrack(msg.sender, c.price, c.contentHash, c.mediaType,
            c.mediaURI, c.sampleURI, c.coverURI, "", c.sampleHash, bh, attested,
            false, false, c.explicit, true);
        S.trackByContent[c.contentHash] = id;
        S.parts[id].push(BavPart(c.contentHash, c.mediaType, c.mediaURI,
            c.durationMinutes, 1, c.explicit));
        S.totalMinutes[id] = c.durationMinutes; S.workVersion[id] = 1;
        emit TrackCreated(id, msg.sender, c.price, c.mediaType, bh, attested);
        emit PartAdded(id, 0, msg.sender, c.contentHash, c.mediaType, c.mediaURI,
            c.durationMinutes, c.durationMinutes, 1, c.price);
        emit CoverChanged(id, msg.sender, bytes32(0),
            keccak256(bytes(c.coverURI)), c.coverURI);
        emit SampleChanged(id, msg.sender, bytes32(0), c.sampleHash, c.sampleURI, 1);
        if (c.explicit) { emit TrackExplicitSet(id, true);
            emit PartExplicitSet(id, 0, msg.sender); }
        BavMoveLib.payStorage(S, storageLedger, id, "GENESIS", c.storageBytes);
    }
    function _livingTrack(BavState storage S, uint256 trackId)
        internal view returns (BavTrack storage t) {
        t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner(); // creator only
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
    }
    function _applyLivingPrice(BavTrack storage t, uint256 trackId, uint256 newPrice) internal {
        if (newPrice != t.price) {
            emit TrackPriceChanged(trackId, t.price, newPrice);
            t.price = newPrice; // prospective only; existing owners pay nothing
        }
    }
    /// Residual 3/4: quote + escrow live once in BavMoveLib
    /// (MB-ceil/min-$0.01 parity with the ledger; escrowed, never
    /// instant-to-treasury, no free self-leg).
    /// Ruling 5B: creator updates the sample; public SampleChanged
    /// history (old/new hash + URI + version) makes bait-switch
    /// provable. Supersedes ruling 54 sample-lock. Existing owners
    /// and sample buyers keep access; hearSample state is untouched.
    function setSample(BavState storage S, address storageLedger,
        uint256 trackId, string calldata sampleURI, bytes32 sampleHash,
        uint256 storageBytes) public {
        BavTrack storage t = _livingTrack(S, trackId);
        ValidationLib.requireCiphertextURI(sampleURI);
        if (sampleHash == bytes32(0)) revert BadContentHash();
        if (sampleHash == t.sampleHash
            && keccak256(bytes(sampleURI)) == keccak256(bytes(t.sampleURI)))
            revert SameSample();
        bytes32 oldHash = t.sampleHash;
        uint256 version = ++S.workVersion[trackId];
        t.sampleURI = sampleURI; t.sampleHash = sampleHash;
        BavMoveLib.payStorage(S, storageLedger, trackId, "SAMPLE", storageBytes);
        emit SampleChanged(trackId, msg.sender, oldHash, sampleHash,
            sampleURI, version);
        emit WorkUpdated(trackId, msg.sender, "SAMPLE", version);
    }
    /// Ruling 6B: cover already updates with history (9A); tracklist
    /// gets the same treatment here.
    function setTracklist(BavState storage S, address storageLedger,
        uint256 trackId, string calldata tracklistURI,
        uint256 storageBytes) public {
        BavTrack storage t = _livingTrack(S, trackId);
        ValidationLib.requireTracklistURI(tracklistURI);
        bytes32 oldHash = keccak256(bytes(t.tracklistURI));
        bytes32 newHash = keccak256(bytes(tracklistURI));
        if (newHash == oldHash) revert SameTracklist();
        uint256 version = ++S.workVersion[trackId];
        t.tracklistURI = tracklistURI;
        BavMoveLib.payStorage(S, storageLedger, trackId, "TRACKLIST", storageBytes);
        emit TracklistChanged(trackId, msg.sender, oldHash, newHash,
            tracklistURI, version);
        emit WorkUpdated(trackId, msg.sender, "TRACKLIST", version);
    }
    /// Ruling 11A+C: explicit labels turn ON only, per part; any
    /// explicit part makes the whole work explicit. Label only (35B).
    event PartExplicitSet(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator);
    /// Ruling 17A notify: one event every living update; indexers/app
    /// notify owners when workVersion moves. 20B: no complete/final
    /// state exists — a living work can always grow.
    event WorkUpdated(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 workVersion);
    function setPartExplicit(BavState storage S, uint256 trackId,
        uint256 partIndex) public {
        BavTrack storage t = _livingTrack(S, trackId);
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        S.parts[trackId][partIndex].explicit = true;
        t.explicit = true;
        emit PartExplicitSet(trackId, partIndex, msg.sender);
        emit WorkUpdated(trackId, msg.sender, "EXPLICIT", S.workVersion[trackId]);
    }
    event CreatorTransferProposed(uint256 indexed trackId,
        address indexed from, address indexed to);
    event CreatorTransferred(uint256 indexed trackId,
        address indexed from, address indexed to);
    event V1GenesisClaimed(uint256 indexed v1TrackId, uint256 indexed trackId,
        address indexed creator);
    function proposeCreatorTransfer(BavState storage S, uint256 trackId, address to) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (to == address(0) || to == t.artist) revert ZeroAddr();
        S.pendingCreator[trackId] = to;
        emit CreatorTransferProposed(trackId, msg.sender, to);
    }
    function acceptCreatorTransfer(BavState storage S, uint256 trackId) public {
        BavTrack storage t = _track(S, trackId);
        if (S.pendingCreator[trackId] != msg.sender) revert NotTokenOwner();
        address from = t.artist;
        t.artist = msg.sender;
        delete S.pendingCreator[trackId];
        profile(S, msg.sender);
        emit CreatorTransferred(trackId, from, msg.sender);
        emit WorkUpdated(trackId, msg.sender, "CREATOR_TRANSFER",
            S.workVersion[trackId]);
    }
    function cancelCreatorTransfer(BavState storage S, uint256 trackId) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        delete S.pendingCreator[trackId];
    }
    function recordV1Genesis(BavState storage S, uint256 v1TrackId, uint256 id) internal {
        if (v1TrackId == 0 || S.v1Genesis[v1TrackId] != 0) revert DuplicateContent();
        S.v1Genesis[v1TrackId] = id;
        emit V1GenesisClaimed(v1TrackId, id, msg.sender);
    }
    // Size split: registry views/bodies live here (DELEGATECALL).
    function getPart(BavState storage S, uint256 trackId, uint256 partIndex)
        public view returns (bytes32, MediaType, string memory, uint256, uint256, bool) {
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        BavPart storage part = S.parts[trackId][partIndex];
        return (part.contentHash, part.mediaType, part.mediaURI,
            part.durationMinutes, part.version, part.explicit);
    }
    function partsPage(BavState storage S, uint256 maxPage, uint256 trackId,
        uint256 cursor, uint256 limit) public view
        returns (bytes32[] memory hashes, uint8[] memory mediaTypes,
            string[] memory mediaURIs, uint256[] memory durations,
            uint256 nextCursor) {
        (uint256 start, uint256 n) = BavMoveLib.page(
            S.parts[trackId].length, cursor, limit, maxPage);
        hashes = new bytes32[](n); mediaTypes = new uint8[](n);
        mediaURIs = new string[](n); durations = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            BavPart storage part = S.parts[trackId][start + i];
            hashes[i] = part.contentHash; mediaTypes[i] = uint8(part.mediaType);
            mediaURIs[i] = part.mediaURI; durations[i] = part.durationMinutes;
        }
        nextCursor = start + n;
    }
    function quoteTransfer(BavState storage S, bool paused, address sender,
        uint256 trackId) public view returns (uint256, uint256, uint256) {
        BavTrack storage t = _track(S, trackId);
        if (sender == address(0)) revert ZeroAddr();
        if (paused || BavMoveLib.isFrozen(S, trackId) || (t.delisted && sender != t.artist)) return (0, 0, 0);
        return (S.fees.sendArtistFee, S.fees.sendTreasuryFee,
            S.fees.sendArtistFee + S.fees.sendTreasuryFee);
    }
    event TrackDelisted(uint256 indexed trackId, bool delisted);
    function delistTrack(BavState storage S, uint256 relistCooldown,
        uint256 trackId, bool delisted) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (delisted && !t.delisted) S.delistedAt[trackId] = block.timestamp;
        if (!delisted && t.delisted
            && block.timestamp < S.delistedAt[trackId] + relistCooldown) revert Timelock();
        t.delisted = delisted;
        emit TrackDelisted(trackId, delisted);
    }
    event TrackExplicitSet(uint256 indexed trackId, bool explicit);
    error ExplicitLocked();
    function recordSlotConsent(BavState storage S, uint256 minPinPrice,
        address seller, uint256 trackId, uint256 price, uint256 maxBps,
        uint256 qty, uint256 expiry) public {
        _track(S, trackId);
        if (maxBps > 5_000 || qty > type(uint32).max || price < minPinPrice) revert BadBps();
        S.slotConsent[keccak256(abi.encode(seller, trackId, price))] =
            BavSlotConsent(uint64(expiry), uint16(maxBps), uint32(qty));
        emit SlotConsentSet(seller, trackId, price, maxBps, qty, expiry);
    }
    function revokeSlotConsent(BavState storage S, uint256 trackId, uint256 price) public {
        delete S.slotConsent[keccak256(abi.encode(msg.sender, trackId, price))];
        emit SlotConsentSet(msg.sender, trackId, price, 0, 0, 0);
    }
    function setExplicit(BavState storage S, uint256 trackId, bool explicit) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (t.explicit && !explicit) revert ExplicitLocked();
        t.explicit = explicit;
        emit TrackExplicitSet(trackId, explicit);
    }
    function setPrice(BavState storage S, uint256 minWorkPrice,
        uint256 trackId, uint256 price) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (price < priceFloor(S, trackId, minWorkPrice)) revert BadPrice();
        emit TrackPriceChanged(trackId, t.price, price);
        t.price = price;
    }
    function claimV1Genesis(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c,
        bool attested) public returns (uint256 id) {
        if (v1TrackId == 0 || S.v1Genesis[v1TrackId] != 0) revert DuplicateContent();
        id = createTrack(S, storageLedger, nextTrackId, attestorSet, minWorkPrice,
            maxPerDay, c, attested);
        recordV1Genesis(S, v1TrackId, id);
    }
    event Unpinned(uint256 indexed tokenId);
    event TrackFrozen(uint256 indexed trackId, bool frozen, bytes32 reasonHash);
    event RemedyAppeal(uint256 indexed trackId, address indexed who, bytes32 appealHash);
    function sampleStatus(BavState storage S, address who, uint256 trackId)
        public view returns (uint8) {
        if (who == S.tracks[trackId].artist) return 1;
        return S.heard[who][trackId] ? 2 : 0;
    }
    function unpinFromSale(BavState storage S, uint256 tokenId) public {
        if (S.pins[tokenId].seller != msg.sender) revert NotTokenOwner();
        BavMoveLib.removePin(S, tokenId); emit Unpinned(tokenId);
    }
    uint256 internal constant MAX_FREEZE = 30 days; // fix 6 cap
    function freezeTrack(BavState storage S, uint256 trackId, bool f,
        bytes32 reasonHash) public {
        _track(S, trackId).frozen = f;
        S.frozenUntil[trackId] = f ? block.timestamp + MAX_FREEZE : 0;
        emit TrackFrozen(trackId, f, reasonHash);
    }
    function appealRemedy(BavState storage S, uint256 trackId, bytes32 appealHash) public {
        _track(S, trackId);
        emit RemedyAppeal(trackId, msg.sender, appealHash);
    }
    function entryKeyToken(BavState storage S, uint256 entryTrackId, address who)
        public view returns (uint256) {
        if (entryTrackId == 0) return 0;
        uint256[] storage a = S.anchoredAny[who];
        return a.length == 0 ? 0 : a[0];
    }
    function createRightsAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, bytes32 rightsHash, BavCreate memory c,
        uint256 expiry, bytes calldata sig) public returns (uint256 id) {
        verifyRightsAttestation(S, attestor, rightsHash, c, expiry, sig);
        id = createTrack(S, storageLedger, nextTrackId, true, minWorkPrice,
            maxPerDay, c, true);
        S.rightsHash[id] = rightsHash;
    }
    function claimV1GenesisAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c,
        uint256 expiry, bytes calldata sig) public returns (uint256 id) {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        bytes32 digest = keccak256(abi.encode("BAV-V1-GENESIS-v1", v1TrackId, bh,
            c.price, c.durationMinutes, keccak256(bytes(c.sampleURI)), c.sampleHash,
            keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
        id = claimV1Genesis(S, storageLedger, nextTrackId, true, minWorkPrice,
            maxPerDay, v1TrackId, c, true);
    }
    function verifyMintQuote(BavState storage S, address registry,
        uint256 feeVersion, uint256 nextTokenId, uint256 minBulk,
        uint256 maxBatch, QuoteReceipt calldata q, bytes32 quoteHash) public view {
        if (q.minter != msg.sender) revert QuoteLib.QuoteMismatch();
        (uint256 a, uint256 tr, uint256 total) = quoteMint(S, msg.sender,
            q.trackId, q.qty, minBulk, maxBatch);
        QuoteReceipt memory fresh = QuoteReceipt(registry, block.chainid,
            msg.sender, q.trackId, q.qty, S.tracks[q.trackId].price, a, tr,
            total, feeVersion, nextTokenId, q.expiry);
        if (QuoteLib.verify(q, fresh, quoteHash) != quoteHash)
            revert QuoteLib.QuoteMismatch();
        if (q.qty != 1 && (q.qty < minBulk || q.qty > maxBatch)) revert BadQty();
    }
    function quoteMintReceipt(BavState storage S, address registry,
        uint256 feeVersion, uint256 nextTokenId, uint256 minBulk,
        uint256 maxBatch, address minter, uint256 trackId, uint256 qty,
        uint256 expiry) public view returns (QuoteReceipt memory q, bytes32) {
        (uint256 a, uint256 tr, uint256 total) = quoteMint(S, minter, trackId,
            qty, minBulk, maxBatch);
        q = QuoteReceipt(registry, block.chainid, minter, trackId, qty,
            S.tracks[trackId].price, a, tr, total, feeVersion, nextTokenId, expiry);
        return (q, QuoteLib.hashQuote(q));
    }
    function validateRouter(address router, address registry) internal view {
        if (router == address(0) || router.code.length == 0) revert ZeroAddr();
        try IRouterRegistry(router).registry() returns (address bound) {
            if (bound != registry) revert ZeroAddr();
        } catch { revert ZeroAddr(); }
    }
    event CommissionRouterSet(address indexed router);
    event RouterProposed(address indexed router, uint256 eta);
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event BindingAttestorProposed(address indexed attestor, uint256 eta);
    event EntryGateSet(uint256 indexed trackId, address indexed creator);
    error EntryGateSetAlready();
    function setCommissionRouter(BavState storage S, uint256 routerDelay,
        address registry, address router) public {
        validateRouter(router, registry);
        // Fix 2: instant first-set only inside the 7-day wiring window;
        // after it, even a first set is a public timelocked proposal.
        if (S.commissionRouter == address(0)
            && block.timestamp <= S.wiringDeadline) {
            S.commissionRouter = router; emit CommissionRouterSet(router); return;
        }
        S.pendingRouter = router; S.routerEta = block.timestamp + routerDelay;
        emit RouterProposed(router, S.routerEta);
    }
    function executeRouterRotation(BavState storage S, uint256 govWindow) public {
        if (S.pendingRouter == address(0) || block.timestamp < S.routerEta
            || block.timestamp > S.routerEta + govWindow) revert Timelock();
        S.commissionRouter = S.pendingRouter; S.pendingRouter = address(0);
        S.routerEta = 0; emit CommissionRouterSet(S.commissionRouter);
    }
    function proposeOwner(BavState storage S, uint256 govWindow, address next) public {
        if (next == address(0)) revert ZeroAddr();
        S.pendingOwner = next; S.pendingOwnerEta = block.timestamp + govWindow;
        emit OwnerProposed(next);
    }
    function acceptOwnership(BavState storage S) public {
        if (msg.sender != S.pendingOwner || block.timestamp > S.pendingOwnerEta)
            revert NotOwner();
        S.owner = msg.sender; S.pendingOwner = address(0); S.pendingOwnerEta = 0;
        emit OwnerAccepted(S.owner);
    }
    error NotOwner();
    function setBindingAttestor(BavState storage S, uint256 routerDelay, address a) public {
        if (a == address(0)) revert ZeroAddr();
        if (S.bindingAttestor == address(0)
            && block.timestamp <= S.wiringDeadline) { S.bindingAttestor = a; return; }
        S.pendingBindingAttestor = a;
        S.bindingAttestorEta = block.timestamp + routerDelay;
        emit BindingAttestorProposed(a, S.bindingAttestorEta);
    }
    function executeBindingAttestorRotation(BavState storage S, uint256 govWindow) public {
        // Proposal expires govWindow after eta (like router rotation):
        // a stale proposal must not be executable years later.
        if (S.pendingBindingAttestor == address(0) || S.bindingAttestorEta == 0
            || block.timestamp < S.bindingAttestorEta
            || block.timestamp > S.bindingAttestorEta + govWindow)
            revert Timelock();
        S.bindingAttestor = S.pendingBindingAttestor;
        S.pendingBindingAttestor = address(0); S.bindingAttestorEta = 0;
    }
    // Fix 6: every pending governance proposal is cancellable by owner.
    function cancelAttestorProposal(BavState storage S) public {
        S.pendingBindingAttestor = address(0); S.bindingAttestorEta = 0; }
    function setEntryGate(BavState storage S, uint256 trackId) public {
        if (S.entryTrackId != 0) revert EntryGateSetAlready();
        S.entryTrackId = trackId;
        emit EntryGateSet(trackId, _track(S, trackId).artist);
    }
}

/// EIP-170 (24,576B) to deploy. Same events/errors/helpers (selectors
/// and topics identical), DELEGATECALL with the same BavState.
library BavTradeLib {
    event ProfileCreated(address indexed who);
    event WorkUpdated(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 workVersion);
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
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);
    /// Living-work history: genesis part index 0 at creation, then every
    /// addition. Replacement keeps old hash/duration in this log forever.
    event PartAdded(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 contentHash, MediaType mediaType,
        string mediaURI, uint256 durationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    /// Ruling 5B sample history: genesis (old=0) then every update.
    /// URI may stay the same content-addressed path; sampleHash binds
    /// the actual preview bytes, so history cannot bait-switch silently.
    event SampleChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldSampleHash, bytes32 newSampleHash, string newSampleURI,
        uint256 workVersion);
    /// Ruling 6B tracklist history, same shape as cover/sample.
    event TracklistChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldTracklistHash, bytes32 newTracklistHash,
        string newTracklistURI, uint256 workVersion);
    /// Ruling 7A: creator (never buyers/platform) pays added storage.
    event StoragePaid(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 storageBytes, uint256 amount,
        uint256 totalStorageBytes, uint256 totalStoragePaid);
    event PartReplaced(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 oldContentHash, bytes32 newContentHash,
        MediaType mediaType, string mediaURI, uint256 oldDurationMinutes,
        uint256 newDurationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    error PausedErr(); error Frozen(); error Delisted(); error BadQty(); error BadPrice();
    error NotTokenOwner(); error NotPinned(); error MaxTotal(); error Allowance();
    error Balance(); error NotRouter(); error ZeroAddr(); error AnchorMismatch();
    error FirstId(); error PinBelowFloor(); error NoWotsSignature();
    error DuplicateWotsLine(); error RateLimited(); error BadAttestation();
    error TrackMissing(); error SelfTransfer(); error BadBps(); error SelfDealing();
    error SameCover(); error BadIntent(); error BadWotsLine();
    error DuplicateContent(); error NoSellerConsent(); error BadDuration(); error BadPart();
    error Timelock(); error SameSample(); error SameTracklist(); error BadStorage(); error BadContentHash();

    function _track(BavState storage S, uint256 id) internal view returns (BavTrack storage t) {
        t = S.tracks[id]; if (!t.exists) revert TrackMissing();
    }
    function _tradable(BavState storage S, uint256 trackId) internal view {
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
        if (S.tracks[trackId].delisted) revert Delisted();
    }
    function profile(BavState storage S, address who) internal {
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

    function quoteMint(BavState storage S, address minter, uint256 trackId, uint256 qty,
        uint256 minBulk, uint256 maxBatch)
        internal view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        BavTrack storage t = _track(S, trackId);
        if (minter == address(0)) revert ZeroAddr();
        if (qty != 1 && (qty < minBulk || qty > maxBatch)) revert BadQty();
        artistAmt = (minter == t.artist) ? 0 : t.price * qty;
        treasuryAmt = S.fees.mintFee * qty;
        total = artistAmt + treasuryAmt;
    }
    function quoteBuyPinned(BavState storage S, address buyer, uint256 tokenId)
        internal view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        if (buyer == address(0)) revert ZeroAddr();
        if (buyer == p.seller) revert SelfTransfer();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        artistAmt = p.seller == t.artist ? 0 : S.fees.sendArtistFee;
        sellerAmt = p.price; treasuryAmt = S.fees.sendTreasuryFee;
        total = artistAmt + sellerAmt + treasuryAmt;
    }
    function _requirePriceForMinutes(uint256 price, uint256 minutesTotal,
        uint256 minWorkPrice) internal pure {
        uint256 floor_ = minutesTotal * 10_000;
        if (floor_ < minWorkPrice) floor_ = minWorkPrice;
        if (price < floor_) revert BadPrice();
    }
    function _livingTrack(BavState storage S, uint256 trackId)
        internal view returns (BavTrack storage t) {
        t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner(); // creator only
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
    }
    function _applyLivingPrice(BavTrack storage t, uint256 trackId, uint256 newPrice) internal {
        if (newPrice != t.price) {
            emit TrackPriceChanged(trackId, t.price, newPrice);
            t.price = newPrice; // prospective only; existing owners pay nothing
        }
    }
    // quote/escrow: BavMoveLib.quoteStorage/payStorage (residuals 3/4).
    /// Ruling 12A extended to 5B/6B updates: sample/tracklist changes
    /// carry declared storageBytes (7A charge), so once an attestor is
    /// set they need the same verified-bytes attestation as parts —
    /// otherwise a creator declares 1 byte and pays ~nothing for a
    /// gigabyte sample. Digest binds creator/action/track/hash/URI/
    /// storageBytes/chain/registry/expiry; single-use.
    function verifyUpdateAttestation(BavState storage S, address attestor,
        bytes32 action, uint256 trackId, bytes32 contentHash,
        string calldata uri, uint256 storageBytes, uint256 expiry,
        bytes calldata sig) internal {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 digest = keccak256(abi.encode("BAV-UPDATE-ATTEST-v1", action,
            msg.sender, trackId, contentHash, keccak256(bytes(uri)),
            storageBytes, block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    function setSampleAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata sampleURI, bytes32 sampleHash,
        uint256 storageBytes, uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "SAMPLE", trackId,
            sampleHash, sampleURI, storageBytes, expiry, sig);
        BavCoreLib.setSample(S, storageLedger, trackId, sampleURI, sampleHash, storageBytes);
    }
    function setTracklistAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata tracklistURI, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "TRACKLIST", trackId,
            keccak256(bytes(tracklistURI)), tracklistURI, storageBytes, expiry, sig);
        BavCoreLib.setTracklist(S, storageLedger, trackId, tracklistURI, storageBytes);
    }
    /// Ruling 1A/3A/4C: append in creator order; existing owners gain
    /// the addition (same token/WOTS); newPrice prospective, floor-checked.
    // Scalar create wrappers: BavCreate is built inside Trade so the
    // registry dispatcher stays under EIP-170 (fix 3/4/5 parameters).
    function createPlain(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) public returns (uint256 id) {
        id = BavCoreLib.createTrack(S, storageLedger, nextTrackId,
            attestorSet, minWorkPrice, maxPerDay,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            false);
    }
    function createTrackAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        BavCreate memory c = BavCreate(price, contentHash, mediaType,
            mediaURI, sampleURI, sampleHash, coverURI, durationMinutes,
            explicit, storageBytes);
        BavCoreLib.verifyAttestation(S, attestor, c, expiry, sig);
        id = BavCoreLib.createTrack(S, storageLedger, nextTrackId, true,
            minWorkPrice, maxPerDay, c, true);
    }
    function createRights(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, bytes32 rightsHash, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        id = BavCoreLib.createRightsAttested(S, storageLedger, nextTrackId,
            attestor, minWorkPrice, maxPerDay, rightsHash,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            expiry, sig);
    }
    function claimPlain(BavState storage S, address storageLedger,
        uint256 nextTrackId, uint256 minWorkPrice, uint256 maxPerDay,
        uint256 v1TrackId, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) public returns (uint256 id) {
        id = BavCoreLib.claimV1Genesis(S, storageLedger, nextTrackId, false,
            minWorkPrice, maxPerDay, v1TrackId,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            false);
    }
    function claimAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        id = BavCoreLib.claimV1GenesisAttested(S, storageLedger, nextTrackId,
            attestor, minWorkPrice, maxPerDay, v1TrackId,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            expiry, sig);
    }
    function addPartAttested(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig)
        public returns (uint256) {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            type(uint256).max, contentHash, mediaType, mediaURI,
            durationMinutes, storageBytes, explicit, expiry, sig);
        return addPart(S, storageLedger, minWorkPrice, trackId, contentHash,
            mediaType, mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function replacePartAttested(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId, uint256 partIndex,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) public {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            partIndex, contentHash, mediaType, mediaURI, durationMinutes,
            storageBytes, explicit, expiry, sig);
        replacePart(S, storageLedger, minWorkPrice, trackId, partIndex,
            contentHash, mediaType, mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function addPart(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit)
        public returns (uint256 partIndex) {
        BavTrack storage t = _livingTrack(S, trackId);
        if (durationMinutes == 0) revert BadDuration();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI,
            t.sampleURI, t.coverURI);
        if (S.trackByContent[contentHash] != 0) revert DuplicateContent();
        uint256 total = S.totalMinutes[trackId] + durationMinutes;
        _requirePriceForMinutes(newPrice, total, minWorkPrice);
        partIndex = S.parts[trackId].length;
        uint256 version = ++S.workVersion[trackId];
        S.parts[trackId].push(BavPart(contentHash, mediaType, mediaURI,
            durationMinutes, version, explicit));
        if (explicit) t.explicit = true; // fix 3: labeled at birth, on-only
        S.trackByContent[contentHash] = trackId;
        S.totalMinutes[trackId] = total;
        _applyLivingPrice(t, trackId, newPrice);
        BavMoveLib.payStorage(S, storageLedger, trackId, "ADD_PART", storageBytes);
        emit PartAdded(trackId, partIndex, msg.sender, contentHash, mediaType,
            mediaURI, durationMinutes, total, version, t.price);
        emit WorkUpdated(trackId, msg.sender, "ADD_PART", version);
    }
    /// Ruling 2B: creator replaces a part; owners hear the newest.
    /// No silent deletion: old hash stays claimed in trackByContent
    /// (cannot be re-registered anywhere) and in PartReplaced history;
    /// there is no delete/remove function. Total must stay >=45 min.
    function replacePart(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId,
        uint256 partIndex, bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice,
        uint256 storageBytes, bool explicit) public {
        BavTrack storage t = _livingTrack(S, trackId);
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        if (durationMinutes == 0) revert BadDuration();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI,
            t.sampleURI, t.coverURI);
        if (S.trackByContent[contentHash] != 0) revert DuplicateContent();
        BavPart storage part = S.parts[trackId][partIndex];
        uint256 total = S.totalMinutes[trackId] - part.durationMinutes + durationMinutes;
        if (total < 45) revert BadDuration();
        _requirePriceForMinutes(newPrice, total, minWorkPrice);
        bytes32 oldHash = part.contentHash;
        uint256 oldDuration = part.durationMinutes;
        uint256 version = ++S.workVersion[trackId];
        part.contentHash = contentHash; part.mediaType = mediaType;
        part.mediaURI = mediaURI; part.durationMinutes = durationMinutes;
        part.version = version;
        part.explicit = explicit; // new part labeled at birth (fix 3)
        if (explicit) t.explicit = true; // work label on-only, never off
        S.trackByContent[contentHash] = trackId; // oldHash mapping retained
        S.totalMinutes[trackId] = total;
        if (partIndex == 0) { // keep legacy getTrack/playback fields current
            t.contentHash = contentHash; t.mediaType = mediaType; t.mediaURI = mediaURI;
            t.bindingHash = ValidationLib.bindingHash(t.artist, contentHash, mediaURI, mediaType);
        }
        _applyLivingPrice(t, trackId, newPrice);
        BavMoveLib.payStorage(S, storageLedger, trackId, "REPLACE_PART", storageBytes);
        emit PartReplaced(trackId, partIndex, msg.sender, oldHash, contentHash,
            mediaType, mediaURI, oldDuration, durationMinutes, total, version, t.price);
        emit WorkUpdated(trackId, msg.sender, "REPLACE_PART", version);
    }
    function setCover(BavState storage S, address storageLedger,
        uint256 trackId, string calldata coverURI, uint256 storageBytes) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        ValidationLib.requireCoverURI(coverURI);
        bytes32 oldHash = keccak256(bytes(t.coverURI));
        if (keccak256(bytes(coverURI)) == oldHash) revert SameCover();
        t.coverURI = coverURI;
        BavMoveLib.payStorage(S, storageLedger, trackId, "COVER", storageBytes); // fix 5
        emit CoverChanged(trackId, msg.sender, oldHash, keccak256(bytes(coverURI)), coverURI);
    }
    function setCoverAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata coverURI, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "COVER", trackId,
            keccak256(bytes(coverURI)), coverURI, storageBytes, expiry, sig);
        setCover(S, storageLedger, trackId, coverURI, storageBytes);
    }
    function mint(BavState storage S, IBavUsdc usdc, address treasury, uint256 nextTokenId,
        uint256 minBulk, uint256 maxBatch, uint256 trackId, uint256 qty,
        uint256 expectedFirst, uint256 maxTotal, bytes32[] memory hashes, bytes32 quoteHash)
        public returns (uint256) {
        BavTrack storage t = _track(S, trackId);
        _tradable(S, trackId);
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
            BavMoveLib._indexAnchored(S, msg.sender, id);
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
        _tradable(S, trackId);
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
        _tradable(S, S.tokenTrack[tokenId]);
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
        _tradable(S, S.tokenTrack[tokenId]);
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
    function _sendQuote(BavState storage S, uint256 trackId, bool paused)
        internal view returns (uint256 a, uint256 tr, uint256 total, bool exitWaived) {
        // Owner pause/freeze waives for all; artist delist waives only
        // non-artist holders (artist cannot manufacture own waiver).
        BavTrack storage t = S.tracks[trackId];
        exitWaived = paused || BavMoveLib.isFrozen(S, trackId) || (t.delisted && msg.sender != t.artist);
        if (!exitWaived) { a = S.fees.sendArtistFee; tr = S.fees.sendTreasuryFee; total = a + tr; }
    }
    function sendCopy(BavState storage S, IBavUsdc usdc, address treasury, bool paused,
        uint256 tokenId, address to, bytes32 anchor) public {
        if (to == msg.sender) revert SelfTransfer();
        if (S.ownerOf[tokenId] != msg.sender || to == address(0)) revert NotTokenOwner();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, S.tokenTrack[tokenId], paused);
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
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, trackId, paused);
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
        BavMoveLib._unindexAnchored(S, msg.sender, tokenId);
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
        _tradable(S, trackId);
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
