// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRestLibs.sol";

/// @title BoltedAudioValueRegistryV2 — BAV rest corrections (layout 1-28 rest)
/// @notice Builds on rebuild-package/bav (295-line registry). Public HEAD
/// stated d095112f. NOT deployed / NOT live / no fixed claim. V2 is
/// canonical ONLY after deploy+verify; no canonical claim before
/// deploy+verify; old generations are historical. ABI-breaking where noted.
/// Uniform NFT key: EVERY work copy is a key under ONE uniform rule —
/// ownership + its standing WOTS anchor unlock it; no special player/
/// entry pattern. "Uniform" is the rule, NOT one shared hash: each token
/// carries its own derived line (one line, one token), so a leaked line
/// endangers one copy, never the whole collection (Exodus uniform review
/// reconsidered 2026-12-24; same-hash wallet pattern rejected on that
/// ground — see docs/rebuild/UNIFORM-KEY-RECONSIDERED.md). Anchor moves
/// atomically behind the scenes on mint/buy and on anchored gift/batch/
/// campaign settlement. Plain gift clears seller anchor and sets explicit
/// PendingKey state; recipient app Sync auto-anchors from their one
/// collection key file. Creator entry bypass is entry-only (Mr. Redd set
/// sole bypass); it never bypasses canPlay/download for a copy. Stork apart.
/// Decisions named D-* in docs/DECISIONS.md; defaults below are the package
/// defaults, not owner-approved policy.

interface IERC20 {
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function transfer(address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}

contract BoltedAudioValueRegistryV2 {
    /// Mint ceiling only. The app deliberately exposes at most 100 copies
    /// until a later revenue/operations unlock. A 10,000-copy single call
    /// is expected to exceed ordinary Polygon block/RPC gas limits (local
    /// measurement: ~159k gas/copy at 100), so this ceiling is future
    /// headroom, not a promise that one 10,000-copy transaction can land.
    uint256 public constant MAX_BATCH = 10_000;
    /// Operational loops stay bounded independently of the mint ceiling:
    /// send/anchor/campaign settlement and collection paging remain <=100.
    uint256 public constant MAX_OPERATIONAL_BATCH = 100;
    uint256 public constant MAX_PAGE = 100;
    uint256 public constant MIN_BULK = 10;
    uint256 public constant FEE_VERSION = 2;
    address public constant CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
    // D-FEE-PIN (layout 1): canonical schedule hard-pinned at construction.
    // $0.01 = 10_000 USDC base units (6dp). A different schedule is a new
    // FEE_VERSION + deployment pack entry, never a silent constructor arg.
    uint256 public constant CANON_FEE = 10_000; // pin/mint/sample/send leg: $0.01. EIP-170 shrink 2026-12-25: runtime was 24,631 B (55 over 24,576); fee/min-pin reads use constants, hasEntryKey reuses entryStatus, exists/page/artist checks deduplicated, USDC string -> custom error. ESTIMATE only until recompile measures size.
    uint256 public constant MIN_WORK_MINUTES = 45;
    uint256 public constant MIN_WORK_PRICE = 450_000; // $0.45 = 45 min x $0.01/min
    uint256 public constant MIN_PIN_PRICE = 450_000; // same floor across the board
    uint256 public constant MAX_TRACKS_PER_DAY = 20; // D-RATE-TRACKS backstop

    struct FeeSchedule { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
        uint256 sendArtistFee; uint256 sendTreasuryFee; }
    struct Track { address artist; uint256 price; bytes32 contentHash; MediaType mediaType;
        string mediaURI; string sampleURI; string coverURI;
        bytes32 bindingHash; bool attested; bool frozen; bool delisted; bool exists; }
    struct Pin { address seller; uint256 price; bool active; }

    IERC20 public immutable usdc;
    address public immutable treasury;
    uint256 public immutable minPinPrice; // locked MIN_PIN_PRICE ($0.45)
    FeeSchedule public fees; // schedule record/ABI only; runtime uses CANON_FEE (constructor pins every field to it, no setter) to save SLOAD bytecode
    address public owner;
    address public pendingOwner; // two-step transfer; use a multisig owner
    address public commissionRouter; // initial set, then timelocked rotation
    address public pendingRouter;
    uint256 public routerEta;
    uint256 public constant ROUTER_DELAY = 2 days;
    address public bindingAttestor;  // D-BINDING; 0 = unattested allowed, labelled
    uint256 public pendingOwnerEta;
    uint256 public constant GOVERNANCE_WINDOW = 7 days;
    bool public paused;
    uint256 public entryTrackId; // 0 = gate dormant (app must label ungated)
    mapping(bytes32 => bool) public attestationUsed;
    uint256 public nextTokenId = 1;
    uint256 public nextTrackId = 1;

    mapping(address => bool) public profiles;
    mapping(uint256 => bool) public isGatewayTrack;
    mapping(address => uint256) public anchoredGatewayCount;
    mapping(uint256 => Track) internal _tracks;
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => uint256) public tokenTrack;
    mapping(uint256 => bytes32) public tokenWotsPkHash;
    mapping(bytes32 => uint256) public anchorUsedBy; // one line, one token
    /// Explicit key state (Exodus: zero anchor was ambiguous).
    /// 0=None(no token) 1=Anchored 2=PendingKey(awaiting recipient Sync)
    /// 3=Revoked(owner cleared a compromised/lost line; re-anchor to heal)
    enum KeyState { None, Anchored, PendingKey, Revoked }
    mapping(uint256 => KeyState) public tokenKeyState;
    mapping(uint256 => Pin) public pins;
    mapping(address => mapping(uint256 => bool)) public hasHeardSample;
    mapping(address => uint256) public balanceOf;
    // Indexes: no view/settle scans O(total tokens) or O(holder tokens).
    // Collection uses bounded pages; pinned/settle use pin bucket; entry
    // views are O(1) via per-holder-per-track anchored set + unanchored
    // count, maintained on mint/move/anchor/revoke for EVERY track (so
    // copies minted before setEntryGate are already indexed).
    mapping(address => uint256[]) internal _ownerTokens;
    mapping(uint256 => uint256) internal _ownerIndex;
    mapping(address => mapping(uint256 => uint256[])) internal _anchoredByHolderTrack;
    mapping(uint256 => uint256) internal _anchoredIndex;
    mapping(address => mapping(uint256 => uint256)) internal _unanchoredByHolderTrack;
    mapping(bytes32 => uint256[]) internal _pinBucket;
    mapping(uint256 => uint256) internal _pinIndex;
    mapping(address => uint256) public tracksCreatedDay; // day => count packed below
    mapping(address => uint256) public tracksCreatedCount;
    bool private _lock;

    event ProfileCreated(address indexed who);
    event GatewayTrackRegistered(uint256 indexed trackId, address indexed artist);
    event TrackCreated(uint256 indexed trackId, address indexed artist, uint256 price,
        MediaType mediaType, bytes32 bindingHash, bool attested);
    event TrackDelisted(uint256 indexed trackId, bool delisted);
    event Minted(address indexed minter, uint256 indexed trackId, uint256 firstTokenId, uint256 qty);
    /// @notice Gross/net receipt (layout 1,3): paid, received back, net cost.
    /// Creator single mint: paid 10_000, receivedBack 0, netCost 10_000.
    /// Gas (POL) is never blended into these USDC fields; UI shows it apart.
    event MintReceipt(address indexed minter, uint256 indexed trackId, uint256 qty,
        uint256 grossPaid, uint256 receivedBack, uint256 netCost, bytes32 quoteHash);
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt,
        uint256 sellerAmt, uint256 treasuryAmt, uint256 total);
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event Unpinned(uint256 indexed tokenId);
    /// @notice Explicit sample result, never a silent no-op (layout 6).
    /// code: 0=PAID_FIRST, 1=ARTIST_FREE, 2=ALREADY_HEARD_FREE_REPLAY_DENIED
    event SampleResult(address indexed who, uint256 indexed trackId, uint8 code, uint256 paid);
    event Sent(uint256 indexed tokenId, address indexed from, address indexed to, bool exitWaived);
    event WotsAnchored(uint256 indexed tokenId, bytes32 pkHash);
    event WotsRevoked(uint256 indexed tokenId, bytes32 oldPkHash);
    event KeyPending(uint256 indexed tokenId, address indexed holder);
    event CommissionRouterSet(address indexed router);
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event RouterProposed(address indexed router, uint256 eta);
    event Paused(bool paused, bytes32 reasonHash);
    event TrackFrozen(uint256 indexed trackId, bool frozen, bytes32 reasonHash);
    event RemedyAppeal(uint256 indexed trackId, address indexed who, bytes32 appealHash);
    event EntryGateSet(uint256 indexed trackId, address indexed creator);

    error NotOwner(); error PausedErr(); error Frozen(); error Delisted(); error BadQty();
    error BadPrice(); error NotTokenOwner(); error NotPinned(); error MaxTotal();
    error Allowance(); error Balance(); error Usdc(); error Reentrant();
    error NotRouter(); error ZeroAddr(); error AnchorMismatch(); error FirstId();
    error PlainTransferBlocked(); error FeeScheduleMismatch(); error PinBelowFloor();
    error NoWotsSignature(); error BadWotsLine(); error DuplicateWotsLine();
    error RateLimited(); error BadAttestation(); error TrackMissing();
    error SelfTransfer(); error DuplicateToken(); error BadBps(); error EntryGateSetAlready();
    error Timelock(); error SelfDealing(); error AccountRequired();

    modifier onlyOwner() { if (msg.sender != owner) revert NotOwner(); _; }
    modifier notPaused() { if (paused) revert PausedErr(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }

    constructor(address usdc_, address treasury_, FeeSchedule memory fees_, uint256 minPinPrice_) {
        if (usdc_ == address(0)) revert ZeroAddr(); // treasury_ ignored: pinned to CREATOR
        if (fees_.mintFee != CANON_FEE || fees_.sampleFee != CANON_FEE || fees_.pinFee != CANON_FEE
            || fees_.sendArtistFee != CANON_FEE || fees_.sendTreasuryFee != CANON_FEE)
            revert FeeScheduleMismatch();
        if (minPinPrice_ != MIN_PIN_PRICE) revert PinBelowFloor();
        usdc = IERC20(usdc_); treasury = CREATOR; fees = fees_;
        minPinPrice = minPinPrice_; owner = CREATOR;
    }

    // ---- quotes + receipts (layout 1,2,3) ----
    function quoteMint(address minter, uint256 trackId, uint256 qty)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        Track storage t = _tracks[trackId];
        if (!t.exists) revert TrackMissing();
        if (minter == address(0)) revert ZeroAddr();
        if (qty != 1 && (qty < MIN_BULK || qty > MAX_BATCH)) revert BadQty();
        artistAmt = (minter == t.artist) ? 0 : t.price * qty; // nobody pays themselves
        treasuryAmt = CANON_FEE * qty;
        total = artistAmt + treasuryAmt;
    }
    function quoteMintReceipt(address minter, uint256 trackId, uint256 qty, uint256 expiry)
        public view returns (QuoteReceipt memory q, bytes32 quoteHash) {
        Track storage t = _tracks[trackId];
        (uint256 a, uint256 tr, uint256 total) = quoteMint(minter, trackId, qty);
        q = QuoteReceipt(address(this), block.chainid, minter, trackId, qty, t.price,
            a, tr, total, FEE_VERSION, nextTokenId, expiry);
        quoteHash = QuoteLib.hashQuote(q);
    }
    function quoteTransfer(address sender, uint256 trackId)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        if (!_tracks[trackId].exists) revert TrackMissing();
        if (sender == address(0)) revert ZeroAddr();
        artistAmt = CANON_FEE; // no self-dealing waiver; artist-sender leg routes to treasury
        treasuryAmt = CANON_FEE; total = artistAmt + treasuryAmt;
    }
    function quoteBuyPinned(address buyer, uint256 tokenId)
        public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        Pin storage p = pins[tokenId]; if (!p.active) revert NotPinned();
        if (buyer == address(0)) revert ZeroAddr();
        if (buyer == p.seller) revert SelfTransfer();
        Track storage t = _tracks[tokenTrack[tokenId]];
        artistAmt = CANON_FEE; // buyer=artist leg routes to treasury, not waived
        sellerAmt = p.price; treasuryAmt = CANON_FEE;
        total = artistAmt + sellerAmt + treasuryAmt;
    }

    function _preflight(address payer, uint256 total) internal view {
        if (total == 0) return;
        if (usdc.allowance(payer, address(this)) < total) revert Allowance();
        if (usdc.balanceOf(payer) < total) revert Balance();
    }
    function _pay(address payer, address to, uint256 amt) internal {
        if (amt == 0 || to == payer) return;
        require(usdc.transferFrom(payer, to, amt), "USDC");
    }
    function _profile(address who) internal {
        if (!profiles[who]) { profiles[who] = true; emit ProfileCreated(who); }
    }
    function createAccount() external { _profile(msg.sender); }
    function registerProfile() external { _profile(msg.sender); }
    function _exists(uint256 id) internal view { if (!_tracks[id].exists) revert NotFound(); } function _page(uint256 limit) internal pure { if (limit==0||limit>MAX_PAGE) revert BadQty(); } function _artistTrack(uint256 id) internal view returns (Track storage t) { t=_tracks[id]; if (!t.exists) revert NotFound(); if (t.artist!=msg.sender) revert NotArtist(); } function _requireAccount(address who) internal view { if (who != CREATOR && !profiles[who]) revert AccountRequired(); }
    function _pinKey(address seller, uint256 trackId, uint256 price) internal pure returns (bytes32) {
        return keccak256(abi.encode(seller, trackId, price));
    }
    function _addPin(uint256 tokenId) internal {
        Pin storage p = pins[tokenId];
        bytes32 k = _pinKey(p.seller, tokenTrack[tokenId], p.price);
        _pinIndex[tokenId] = _pinBucket[k].length; _pinBucket[k].push(tokenId);
    }
    function _removePin(uint256 tokenId) internal {
        Pin storage p = pins[tokenId]; if (!p.active) return;
        bytes32 k = _pinKey(p.seller, tokenTrack[tokenId], p.price);
        uint256[] storage b = _pinBucket[k]; uint256 i = _pinIndex[tokenId];
        uint256 last = b[b.length - 1]; b[i] = last; _pinIndex[last] = i; b.pop();
        delete pins[tokenId]; delete _pinIndex[tokenId];
    }
    function _addOwnerToken(address who, uint256 tokenId) internal {
        _ownerIndex[tokenId] = _ownerTokens[who].length; _ownerTokens[who].push(tokenId);
    }
    function _removeOwnerToken(address who, uint256 tokenId) internal {
        uint256[] storage b = _ownerTokens[who]; uint256 i = _ownerIndex[tokenId];
        uint256 last = b[b.length - 1]; b[i] = last; _ownerIndex[last] = i; b.pop();
    }
    function _indexAnchored(address who, uint256 trackId, uint256 tokenId) internal {
        _anchoredIndex[tokenId] = _anchoredByHolderTrack[who][trackId].length;
        _anchoredByHolderTrack[who][trackId].push(tokenId);
        if (isGatewayTrack[trackId]) anchoredGatewayCount[who]++;
    }
    function _unindexAnchored(address who, uint256 trackId, uint256 tokenId) internal {
        uint256[] storage b = _anchoredByHolderTrack[who][trackId];
        uint256 i = _anchoredIndex[tokenId]; uint256 last = b[b.length - 1];
        b[i] = last; _anchoredIndex[last] = i; b.pop(); // stale index overwritten on re-index
        if (isGatewayTrack[trackId]) anchoredGatewayCount[who]--;
    }
    function _requireTokenOwner(uint256 tokenId) internal view {
        if (ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
    }
    function _requireTradable(Track storage t) internal view {
        if (t.frozen) revert Frozen();
        if (t.delisted) revert Delisted();
    }
    function _requireUnique(uint256[] calldata ids) internal pure {
        for (uint256 i = 0; i < ids.length; i++)
            for (uint256 j = i + 1; j < ids.length; j++)
                if (ids[i] == ids[j]) revert DuplicateToken();
    }
    /// @dev Artist fee leg: to artist normally; if payer IS artist, to
    /// treasury instead of waived/self-paid (self-dealing fix).
    function _payArtistLeg(address payer, address artist, uint256 amt) internal {
        _pay(payer, payer == artist ? treasury : artist, amt);
    }

    // ---- track creation with truth validation (layout 19,20,22) ----
    function createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI)
        external notPaused returns (uint256 id) {
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI, coverURI, false);
    }
    /// @notice Attested path: server that stored the ciphertext signs the
    /// binding (EIP-191 over bindingHash+chain+registry+expiry). Required
    /// once bindingAttestor is set (D-BINDING); until then tracks are
    /// created unattested and MUST be labelled so in catalog/UI.
    function createTrackAttested(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        uint256 expiry, bytes calldata sig) external notPaused returns (uint256 id) {
        if (bindingAttestor == address(0)) revert BadAttestation();
        if (block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        // Every field that changes the listing is bound; one attestation, one track.
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode(bh, price, keccak256(bytes(sampleURI)),
                keccak256(bytes(coverURI)), block.chainid, address(this), expiry))));
        if (attestationUsed[digest]) revert BadAttestation();
        if (sig.length != 65) revert BadAttestation();
        bytes32 r; bytes32 s; uint8 v;
        assembly { r := calldataload(sig.offset) s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64))) }
        if (v != 27 && v != 28) revert BadAttestation();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0)
            revert BadAttestation(); // low-s only, no malleable twin
        if (ecrecover(digest, v, r, s) != bindingAttestor) revert BadAttestation();
        attestationUsed[digest] = true;
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI, coverURI, true);
    }
    function _createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI, bool attested)
        internal returns (uint256 id) {
        if (bindingAttestor != address(0) && !attested) revert BadAttestation();
        if (price < MIN_WORK_PRICE) revert BadPrice();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI, sampleURI, coverURI);
        uint256 day = block.timestamp / 1 days;
        if (tracksCreatedDay[msg.sender] != day) { tracksCreatedDay[msg.sender] = day; tracksCreatedCount[msg.sender] = 0; }
        if (++tracksCreatedCount[msg.sender] > MAX_TRACKS_PER_DAY) revert RateLimited();
        _requireAccount(msg.sender);
        _profile(msg.sender);
        id = nextTrackId++;
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        _tracks[id] = Track(msg.sender, price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, bh, attested, false, false, true);
        isGatewayTrack[id] = true; emit GatewayTrackRegistered(id, msg.sender);
        emit TrackCreated(id, msg.sender, price, mediaType, bh, attested);
    }
    function setBindingAttestor(address a) external onlyOwner { bindingAttestor = a; }
    function setPrice(uint256 trackId, uint256 price) external {
        if (!_tracks[trackId].exists) revert TrackMissing();
        if (_tracks[trackId].artist != msg.sender) revert NotTokenOwner();
        if (price < MIN_WORK_PRICE) revert BadPrice();
        _tracks[trackId].price = price; // outstanding quotes die via receipt price binding
    }
    function delistTrack(uint256 trackId, bool delisted) external {
        if (!_tracks[trackId].exists) revert TrackMissing();
        if (_tracks[trackId].artist != msg.sender) revert NotTokenOwner();
        _tracks[trackId].delisted = delisted; emit TrackDelisted(trackId, delisted);
    }
    // Catalog truth views (layout 21): chain is source, indexer must match.
    function trackCount() external view returns (uint256) { return nextTrackId - 1; }
    function getTrack(uint256 id) external view returns (address artist, uint256 price,
        bytes32 contentHash, MediaType mediaType, string memory mediaURI, string memory sampleURI,
        string memory coverURI, bytes32 bindingHash, bool attested, bool frozen, bool delisted, bool exists) {
        Track storage t = _tracks[id];
        return (t.artist, t.price, t.contentHash, t.mediaType, t.mediaURI, t.sampleURI,
            t.coverURI, t.bindingHash, t.attested, t.frozen, t.delisted, t.exists);
    }
    function trackArtist(uint256 id) external view returns (address) { return _tracks[id].artist; }
    function trackExists(uint256 id) external view returns (bool) { return _tracks[id].exists; }
    function pinnedCount(address seller, uint256 trackId, uint256 price) public view returns (uint256) {
        return _pinBucket[_pinKey(seller, trackId, price)].length;
    }
    /// Bounded pin-bucket page; never returns an unbounded array.
    function pinnedPage(address seller, uint256 trackId, uint256 price,
        uint256 cursor, uint256 limit) external view
        returns (uint256[] memory ids, uint256 nextCursor) {
        _page(limit);
        uint256[] storage b = _pinBucket[_pinKey(seller, trackId, price)];
        uint256 start = cursor > b.length ? b.length : cursor;
        uint256 n = b.length - start; if (n > limit) n = limit;
        ids = new uint256[](n);
        for (uint256 i = 0; i < n; i++) ids[i] = b[start + i];
        nextCursor = start + n;
    }
    function ownerTokenCount(address who) external view returns (uint256) {
        return _ownerTokens[who].length;
    }

    // ---- mint: expected id everywhere + explicit WOTS errors (6,8) ----
    function bulkMint(uint256 trackId, uint256 qty, uint256 expectedFirstTokenId,
        uint256 maxTotal, bytes32[] calldata wotsPkHashes) external notPaused nonReentrant {
        if (qty < MIN_BULK || qty > MAX_BATCH) revert BadQty();
        _mint(trackId, qty, expectedFirstTokenId, maxTotal, wotsPkHashes, bytes32(0));
    }
    /// @notice ABI break vs rebuild: expectedTokenId is now required, so a
    /// front-running mint cannot steal the predicted per-token pattern.
    function mintCopy(uint256 trackId, uint256 expectedTokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        if (wotsPkHash == bytes32(0)) revert NoWotsSignature();
        bytes32[] memory h = new bytes32[](1); h[0] = wotsPkHash;
        _mint(trackId, 1, expectedTokenId, maxTotal, h, bytes32(0));
    }
    function mintWithQuote(QuoteReceipt calldata q, bytes32 quoteHash, bytes32[] calldata wotsPkHashes)
        external notPaused nonReentrant {
        if (q.minter != msg.sender) revert QuoteLib.QuoteMismatch();
        (QuoteReceipt memory fresh, ) = quoteMintReceipt(msg.sender, q.trackId, q.qty, q.expiry);
        QuoteLib.verify(q, fresh, quoteHash);
        if (q.qty != 1 && (q.qty < MIN_BULK || q.qty > MAX_BATCH)) revert BadQty();
        _mint(q.trackId, q.qty, q.expectedFirstTokenId, q.total, wotsPkHashes, quoteHash);
    }
    function _mint(uint256 trackId, uint256 qty, uint256 expectedFirst, uint256 maxTotal,
        bytes32[] memory hashes, bytes32 quoteHash) internal {
        Track storage t = _tracks[trackId];
        if (!t.exists) revert TrackMissing();
        _requireTradable(t);
        if (hashes.length != qty) revert AnchorMismatch();
        if (expectedFirst != nextTokenId) revert FirstId();
        _requireAccount(msg.sender);
        (uint256 artistAmt, uint256 treasuryAmt, uint256 total) = quoteMint(msg.sender, trackId, qty);
        if (total > maxTotal) revert MaxTotal();
        _preflight(msg.sender, total);
        _profile(msg.sender);
        uint256 first = nextTokenId;
        for (uint256 i = 0; i < qty; i++) {
            if (hashes[i] == bytes32(0)) revert NoWotsSignature();
            if (anchorUsedBy[hashes[i]] != 0) revert DuplicateWotsLine();
            uint256 id = nextTokenId++;
            ownerOf[id] = msg.sender; tokenTrack[id] = trackId;
            tokenWotsPkHash[id] = hashes[i]; anchorUsedBy[hashes[i]] = id;
            tokenKeyState[id] = KeyState.Anchored; balanceOf[msg.sender]++;
            _addOwnerToken(msg.sender, id); _indexAnchored(msg.sender, trackId, id);
        }
        _pay(msg.sender, t.artist, artistAmt);
        _pay(msg.sender, treasury, treasuryAmt);
        // Receipt truth (Exodus creator edge): grossPaid is what actually
        // left the minter. Self-pay legs are skipped by _pay, so when
        // treasury == minter (e.g. creator is treasury) that leg never
        // moved and must not be reported as paid. receivedBack stays 0:
        // quote identity means nobody pays themselves price in the first
        // place (creator gross = $0.01/copy treasury leg only).
        uint256 grossPaid = (t.artist == msg.sender ? 0 : artistAmt)
            + (treasury == msg.sender ? 0 : treasuryAmt);
        emit Minted(msg.sender, trackId, first, qty);
        emit MintReceipt(msg.sender, trackId, qty, grossPaid, 0, grossPaid, quoteHash);
        emit FeeBreakdown(msg.sender, "MINT", artistAmt, 0, treasuryAmt, total);
    }

    /// @notice Explicit result codes; artist/repeat are named, never silent.
    function hearSample(uint256 trackId) external notPaused nonReentrant returns (uint8 code) {
        _requireAccount(msg.sender);
        Track storage t = _tracks[trackId];
        if (!t.exists) revert TrackMissing();
        _requireTradable(t);
        _profile(msg.sender);
        if (msg.sender == t.artist) { emit SampleResult(msg.sender, trackId, 1, 0); return 1; }
        if (hasHeardSample[msg.sender][trackId]) { emit SampleResult(msg.sender, trackId, 2, 0); return 2; }
        hasHeardSample[msg.sender][trackId] = true;
        _preflight(msg.sender, CANON_FEE);
        _pay(msg.sender, t.artist, CANON_FEE);
        emit SampleResult(msg.sender, trackId, 0, CANON_FEE);
        emit FeeBreakdown(msg.sender, "SAMPLE", CANON_FEE, 0, 0, CANON_FEE);
        return 0;
    }
    function sampleStatus(address who, uint256 trackId) external view returns (uint8) {
        if (who == _tracks[trackId].artist) return 1;
        return hasHeardSample[who][trackId] ? 2 : 0;
    }

    // ---- pin / buy (layout 24) ----
    function pinForSale(uint256 tokenId, uint256 price) external notPaused nonReentrant {
        _requireAccount(msg.sender);
        _requireTokenOwner(tokenId);
        if (price < minPinPrice) revert PinBelowFloor();
        Track storage t = _tracks[tokenTrack[tokenId]];
        _requireTradable(t);
        _preflight(msg.sender, CANON_FEE);
        _removePin(tokenId); // re-pin replaces bucket entry, never duplicates
        pins[tokenId] = Pin(msg.sender, price, true); _addPin(tokenId);
        _pay(msg.sender, treasury, CANON_FEE);
        emit Pinned(tokenId, msg.sender, price);
        emit FeeBreakdown(msg.sender, "PIN", 0, 0, CANON_FEE, CANON_FEE);
    }
    function unpinFromSale(uint256 tokenId) external { // exit: always allowed
        if (pins[tokenId].seller != msg.sender) revert NotTokenOwner();
        _removePin(tokenId); emit Unpinned(tokenId);
    }
    function buyPinned(uint256 tokenId, uint256 maxTotal) external notPaused nonReentrant {
        _buyPinned(tokenId, maxTotal, bytes32(0));
    }
    /// @notice Anchored buy: pattern is bound to this exact tokenId in the
    /// same tx, no prediction race (layout 8). Zero hash = explicit error.
    function buyPinnedAndAnchor(uint256 tokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        if (wotsPkHash == bytes32(0)) revert NoWotsSignature();
        _buyPinned(tokenId, maxTotal, wotsPkHash);
    }
    function _buyPinned(uint256 tokenId, uint256 maxTotal, bytes32 anchor) internal {
        _requireAccount(msg.sender);
        Pin storage p = pins[tokenId]; if (!p.active) revert NotPinned();
        Track storage t = _tracks[tokenTrack[tokenId]];
        _requireTradable(t);
        (uint256 a, uint256 s, uint256 tr, uint256 total) = quoteBuyPinned(msg.sender, tokenId);
        if (total > maxTotal) revert MaxTotal();
        _preflight(msg.sender, total);
        address seller = p.seller; _removePin(tokenId);
        _profile(msg.sender);
        _move(tokenId, seller, msg.sender, false);
        if (anchor != bytes32(0)) _anchor(tokenId, anchor);
        _payArtistLeg(msg.sender, t.artist, a); _pay(msg.sender, seller, s); _pay(msg.sender, treasury, tr);
        emit FeeBreakdown(msg.sender, "BUY_PINNED", a, s, tr, total);
    }

    // ---- send/gift: exit transfers survive pause/freeze (layout 25) ----
    /// @notice D-PAUSED-EXIT: while paused or track frozen/delisted, owner
    /// exit send is allowed and send fees are waived (exitWaived=true).
    /// Normal sends keep the canonical fee split. Plain ERC-721 stays blocked.
    function sendCopy(uint256 tokenId, address to) external nonReentrant {
        _sendCopy(tokenId, to, bytes32(0));
    }
    /// @notice Gift + recipient anchor in ONE tx when recipient pattern is
    /// known (invite flow): recipient can play/enter immediately, no
    /// separate anchor step. Pattern must be recipient-derived; a wrong
    /// pattern is harmless to funds and owner can re-anchor/revoke.
    function sendCopyAndAnchor(uint256 tokenId, address to, bytes32 recipientPkHash)
        external nonReentrant {
        if (recipientPkHash == bytes32(0)) revert NoWotsSignature();
        _sendCopy(tokenId, to, recipientPkHash);
    }
    function _sendCopy(uint256 tokenId, address to, bytes32 anchor) internal {
        if (to == msg.sender) revert SelfTransfer(); // would clear anchor + charge fees for nothing
        if (ownerOf[tokenId] != msg.sender || to == address(0)) revert NotTokenOwner();
        Track storage t = _tracks[tokenTrack[tokenId]];
        bool exitWaived = paused || t.frozen || t.delisted;
        if (!exitWaived) _requireAccount(msg.sender); // exit send stays ungated
        (uint256 a, uint256 tr, uint256 total) = exitWaived ? (0, 0, 0) : quoteTransfer(msg.sender, tokenTrack[tokenId]);
        _preflight(msg.sender, total);
        _removePin(tokenId); _move(tokenId, msg.sender, to, exitWaived); // recipient creates account explicitly
        if (anchor != bytes32(0)) _anchor(tokenId, anchor);
        _payArtistLeg(msg.sender, t.artist, a); _pay(msg.sender, treasury, tr);
        emit FeeBreakdown(msg.sender, "SEND", a, 0, tr, total);
    }
    function sendBatch(uint256[] calldata tokenIds, address to) external nonReentrant {
        _sendBatch(tokenIds, to, new bytes32[](0));
    }
    function sendBatchAndAnchor(uint256[] calldata tokenIds, address to,
        bytes32[] calldata recipientPkHashes) external nonReentrant {
        if (recipientPkHashes.length != tokenIds.length) revert AnchorMismatch();
        _sendBatch(tokenIds, to, recipientPkHashes);
    }
    function _sendBatch(uint256[] calldata tokenIds, address to, bytes32[] memory anchors) internal {
        if (tokenIds.length == 0 || tokenIds.length > MAX_OPERATIONAL_BATCH || to == address(0)) revert BadQty();
        if (to == msg.sender) revert SelfTransfer();
        _requireUnique(tokenIds);
        uint256 trackId = tokenTrack[tokenIds[0]];
        Track storage t = _tracks[trackId];
        bool exitWaived = paused || t.frozen || t.delisted;
        if (!exitWaived) _requireAccount(msg.sender); // exit send stays ungated
        (uint256 a, uint256 tr, uint256 total) = exitWaived ? (0, 0, 0) : quoteTransfer(msg.sender, trackId);
        _preflight(msg.sender, total);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            _requireTokenOwner(tokenIds[i]);
            if (tokenTrack[tokenIds[i]] != trackId) revert BadQty();
            _removePin(tokenIds[i]); _move(tokenIds[i], msg.sender, to, exitWaived);
            if (anchors.length != 0) _anchor(tokenIds[i], anchors[i]);
        }
        // recipient creates account explicitly via createAccount()
        _payArtistLeg(msg.sender, t.artist, a); _pay(msg.sender, treasury, tr);
        emit FeeBreakdown(msg.sender, "SEND_BATCH", a, 0, tr, total);
    }
    function _move(uint256 tokenId, address from, address to, bool exitWaived) internal {
        bytes32 old = tokenWotsPkHash[tokenId];
        uint256 trackId = tokenTrack[tokenId];
        if (old != bytes32(0)) {
            delete anchorUsedBy[old]; tokenWotsPkHash[tokenId] = bytes32(0);
            _unindexAnchored(from, trackId, tokenId);
        } else _unanchoredByHolderTrack[from][trackId]--;
        _unanchoredByHolderTrack[to][trackId]++;
        // Explicit PendingKey until same-tx anchored variant or recipient
        // Sync anchors. Pending is never playable/entry-open.
        tokenKeyState[tokenId] = KeyState.PendingKey;
        ownerOf[tokenId] = to; balanceOf[from]--; balanceOf[to]++;
        _removeOwnerToken(from, tokenId); _addOwnerToken(to, tokenId);
        emit Sent(tokenId, from, to, exitWaived);
        emit KeyPending(tokenId, to);
    }
    function transferFrom(address, address, uint256) external pure { revert PlainTransferBlocked(); }

    // ---- anchor / re-anchor / revoke / recovery (layout 9,10) ----
    function _anchor(uint256 tokenId, bytes32 pkHash) internal {
        if (pkHash == bytes32(0)) revert NoWotsSignature();
        uint256 usedBy = anchorUsedBy[pkHash];
        if (usedBy != 0 && usedBy != tokenId) revert DuplicateWotsLine();
        bytes32 old = tokenWotsPkHash[tokenId];
        if (old != bytes32(0) && old != pkHash) delete anchorUsedBy[old];
        if (old == bytes32(0)) {
            address who = ownerOf[tokenId]; uint256 trackId = tokenTrack[tokenId];
            _unanchoredByHolderTrack[who][trackId]--;
            _indexAnchored(who, trackId, tokenId);
        }
        tokenWotsPkHash[tokenId] = pkHash; anchorUsedBy[pkHash] = tokenId;
        tokenKeyState[tokenId] = KeyState.Anchored;
        emit WotsAnchored(tokenId, pkHash);
    }
    function anchorTokenWots(uint256 tokenId, bytes32 pkHash) external {
        _requireTokenOwner(tokenId);
        _anchor(tokenId, pkHash); // allowed while paused: recovery is an exit right
    }
    /// Anchor proof-of-possession is LOCAL ONLY (Exodus re-review item 8):
    /// the app verifies the loaded line recovers to pkHash for the exact
    /// registry/wallet/token/track/chain unlock challenge before calling
    /// anchorTokenWots/anchorBatch. The standing WOTS signature itself is
    /// NEVER sent on-chain: public calldata would publish the unlock line
    /// and any second-digest use would weaken the one-time pattern. Plain
    /// anchoring is owner-only; a wrong pkHash can only self-lock that
    /// copy (re-anchor/revoke heals it) and cannot steal playback, which
    /// still needs the real line + fresh wallet signature at key release.
    function anchorBatch(uint256[] calldata tokenIds, bytes32[] calldata pkHashes) external {
        if (tokenIds.length == 0 || tokenIds.length > MAX_OPERATIONAL_BATCH || tokenIds.length != pkHashes.length)
            revert BadQty();
        _requireUnique(tokenIds);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            _requireTokenOwner(tokenIds[i]);
            _anchor(tokenIds[i], pkHashes[i]);
        }
    }
    /// @notice Revocation ceremony step: owner clears a compromised/lost line.
    /// Recovery = revoke + anchorBatch with a freshly generated seed/pattern
    /// set + reprint (app design docs/KEYFILE_RECOVERY.md). Old line then
    /// fails canPlay/key-release because the anchor no longer matches.
    function revokeAnchor(uint256 tokenId) external {
        _requireTokenOwner(tokenId);
        bytes32 old = tokenWotsPkHash[tokenId];
        if (old == bytes32(0)) revert BadWotsLine();
        delete anchorUsedBy[old]; tokenWotsPkHash[tokenId] = bytes32(0);
        _unindexAnchored(msg.sender, tokenTrack[tokenId], tokenId);
        _unanchoredByHolderTrack[msg.sender][tokenTrack[tokenId]]++;
        tokenKeyState[tokenId] = KeyState.Revoked;
        emit WotsRevoked(tokenId, old);
    }
    /// @notice Explicit play-gate reason. 0=OK 2=NO_PROFILE 3=NOT_OWNER
    /// 4=PENDING_KEY 7=NO_TOKEN 8=REVOKED. Paid-playback remedy (Exodus
    /// fix-first): pause/freeze/delist stop NEW commerce only; they never
    /// revoke an owned+anchored copy's playback, so no refund is owed for
    /// a right that was not taken. Codes 1/5/6 retired, never returned.
    /// No creator/masterkey bypass: owned + anchored always required.
    function canPlayReason(uint256 tokenId, address who) public view returns (uint8) {
        if (ownerOf[tokenId] == address(0)) return 7;
        if (!profiles[who]) return 2;
        if (ownerOf[tokenId] != who) return 3;
        if (tokenKeyState[tokenId] == KeyState.Revoked) return 8;
        if (tokenWotsPkHash[tokenId] == bytes32(0)) return 4;
        return 0;
    }
    function canPlay(uint256 tokenId, address who) public view returns (bool) {
        return canPlayReason(tokenId, who) == 0;
    }

    // ---- entry gate / masterkeys (layout 11, contract side) ----
    /// @notice Set-once: the entry (masterkey) track. Dormant (0) until set;
    /// the app/server MUST label a dormant gate ungated, never gated.
    /// Masterkey copies are ordinary copies of this track (bulk-mint the
    /// deck, gift by sendCopy, sender mints another to invite again).
    /// Ownership + standing WOTS anchor are checked on every entry read;
    /// transfer zeroes the anchor, so a gifted key does not open until the
    /// recipient re-anchors. Creator of the entry track is the sole bypass.
    function setEntryGate(uint256 trackId) external onlyOwner {
        if (entryTrackId != 0) revert EntryGateSetAlready();
        if (!_tracks[trackId].exists) revert TrackMissing();
        entryTrackId = trackId;
        emit EntryGateSet(trackId, _tracks[trackId].artist);
    }
    function entryCreator() public view returns (address) {
        return entryTrackId == 0 ? address(0) : _tracks[entryTrackId].artist;
    }
    /// @notice Representative anchored entry token held by `who`, else 0.
    /// O(1): reads the maintained anchored set, never scans holder tokens.
    function entryKeyToken(address who) public view returns (uint256) {
        if (entryTrackId == 0) return 0;
        uint256[] storage a = _anchoredByHolderTrack[who][entryTrackId];
        return a.length == 0 ? 0 : a[0];
    }
    /// @notice Authoritative entry check agreeing with entryStatus/canEnter: CREATOR or entry-track creator bypass, or a profiled holder of ANY anchored gateway copy. entryKeyToken only names an entryTrack copy and may return 0 for other gateway holders and for bypasses; hasEntryKey is authoritative. 
    function hasEntryKey(address who) public view returns (bool) { return who == CREATOR || (entryTrackId != 0 && who == entryCreator()) || (profiles[who] && anchoredGatewayCount[who] != 0); }
    /// @notice 0=HOLDER_OK 1=CREATOR_OK 2=DORMANT_UNGATED 3=NO_PROFILE
    /// 4=NON_HOLDER 5=HOLDER_NO_ANCHOR. Pause/freeze/delist never revoke
    /// a paid entry key (same remedy as canPlay); codes 6/7 retired. O(1).
    function entryStatus(address who) public view returns (uint8) {
        if (who == CREATOR) return 1;
        if (profiles[who] && anchoredGatewayCount[who] != 0) return 0;
        if (entryTrackId == 0) return 2;
        if (who == entryCreator()) return 1; // sole bypass
        if (!profiles[who]) return 3;
        if (_anchoredByHolderTrack[who][entryTrackId].length != 0) return 0;
        return _unanchoredByHolderTrack[who][entryTrackId] != 0 ? 5 : 4;
    }
    function canEnter(address who) public view returns (bool) {
        uint8 st = entryStatus(who);
        return st == 0 || st == 1; // dormant (2) is NOT an entry pass
    }

    /// @notice Uniform key status for app collection list. Codes mirror
    /// canPlayReason; anchor returned for one-file line comparison.
    function keyStatus(uint256 tokenId, address who)
        external view returns (uint8 reason, uint256 trackId, bytes32 anchor) {
        return (canPlayReason(tokenId, who), tokenTrack[tokenId], tokenWotsPkHash[tokenId]);
    }
    /// @notice Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
    function keyStateOf(uint256 tokenId) external view returns (uint8) {
        return uint8(tokenKeyState[tokenId]);
    }
    /// @notice Bounded collection page: cursor = offset into holder's own
    /// token index, work O(limit) never O(total tokens). limit <= 100.
    function collectionPage(address who, uint256 cursor, uint256 limit)
        external view returns (uint256[] memory ids, uint256[] memory tracks,
            bytes32[] memory anchors, uint8[] memory reasons, uint256 nextCursor) {
        _page(limit);
        uint256[] storage mine = _ownerTokens[who];
        uint256 start = cursor > mine.length ? mine.length : cursor;
        uint256 n = mine.length - start; if (n > limit) n = limit;
        ids = new uint256[](n); tracks = new uint256[](n);
        anchors = new bytes32[](n); reasons = new uint8[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 id = mine[start + i];
            ids[i] = id; tracks[i] = tokenTrack[id];
            anchors[i] = tokenWotsPkHash[id]; reasons[i] = canPlayReason(id, who);
        }
        nextCursor = start + n;
    }

    // ---- campaigns hook ----
    /// @notice Initial router set at deploy; rotation is timelocked and
    /// public (RouterProposed + eta), never instant. Owner should be a
    /// multisig; two-step transfer below prevents fat-finger loss. The
    /// router contract itself enforces buyer == caller; a replacement
    /// router is visible for ROUTER_DELAY before it can settle anyone.
    function setCommissionRouter(address router) external onlyOwner {
        if (router == address(0) || router.code.length == 0) revert ZeroAddr();
        if (commissionRouter == address(0)) {
            commissionRouter = router; emit CommissionRouterSet(router); return;
        }
        pendingRouter = router; routerEta = block.timestamp + ROUTER_DELAY;
        emit RouterProposed(router, routerEta);
    }
    function executeRouterRotation() external onlyOwner {
        if (pendingRouter == address(0) || block.timestamp < routerEta
            || block.timestamp > routerEta + GOVERNANCE_WINDOW) revert Timelock();
        commissionRouter = pendingRouter; pendingRouter = address(0); routerEta = 0;
        emit CommissionRouterSet(commissionRouter);
    }
    function cancelRouterRotation() external onlyOwner {
        pendingRouter = address(0); routerEta = 0;
    }
    /// Old router keeps settling during ROUTER_DELAY (named behaviour);
    /// proposal expires GOVERNANCE_WINDOW after eta if not executed.
    function proposeOwner(address next) external onlyOwner {
        if (next == address(0)) revert ZeroAddr();
        pendingOwner = next; pendingOwnerEta = block.timestamp + GOVERNANCE_WINDOW;
        emit OwnerProposed(next);
    }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || block.timestamp > pendingOwnerEta)
            revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); pendingOwnerEta = 0;
        emit OwnerAccepted(owner);
    }
    function settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal)
        external nonReentrant returns (uint256 total) {
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, new bytes32[](0));
    }
    /// @notice Campaign settlement + buyer anchors atomically (same order
    /// as moved pinned copies). Buyer plays immediately; no anchor step.
    function settleSlotBuyAndAnchor(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] calldata buyerPkHashes) external nonReentrant returns (uint256 total) {
        if (buyerPkHashes.length != qty) revert AnchorMismatch();
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, buyerPkHashes);
    }
    function _settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors) internal returns (uint256 total) {
        if (msg.sender != commissionRouter) revert NotRouter();
        _requireAccount(buyer);
        if (paused) revert PausedErr();
        Track storage t = _tracks[trackId];
        if (!t.exists) revert TrackMissing();
        _requireTradable(t);
        if (pricePerCopy < minPinPrice) revert PinBelowFloor();
        if (qty == 0 || qty > MAX_OPERATIONAL_BATCH) revert BadQty();
        if (buyer == address(0) || seller == address(0)) revert ZeroAddr();
        if (buyer == seller) revert SelfTransfer();
        if (commissionBps > 5_000) revert BadBps();
        if (commissionBps > 0 && (affiliate == address(0) || affiliate == seller
            || affiliate == buyer || affiliate == t.artist)) revert SelfDealing();
        uint256 artistAmt = CANON_FEE; // $0.02 per send tx, not per copy
        uint256 treasuryAmt = CANON_FEE;
        uint256 gross = pricePerCopy * qty;
        uint256 commission = (gross * commissionBps) / 10_000;
        uint256 sellerAmt = gross - commission;
        total = artistAmt + gross + treasuryAmt;
        if (total > maxTotal) revert MaxTotal();
        _preflight(buyer, total);
        if (pinnedCount(seller, trackId, pricePerCopy) < qty) revert NotPinned();
        _profile(buyer);
        bytes32 k = _pinKey(seller, trackId, pricePerCopy);
        uint256[] memory ids = new uint256[](qty);
        for (uint256 i = 0; i < qty; i++) ids[i] = _pinBucket[k][i]; // FIFO selection
        for (uint256 moved = 0; moved < qty; moved++) {
            _removePin(ids[moved]); _move(ids[moved], seller, buyer, false);
            if (anchors.length != 0) _anchor(ids[moved], anchors[moved]);
        }
        _payArtistLeg(buyer, t.artist, artistAmt); _pay(buyer, seller, sellerAmt);
        if (commission > 0) _pay(buyer, affiliate, commission);
        _pay(buyer, treasury, treasuryAmt);
        emit FeeBreakdown(buyer, "SLOT_BUY", artistAmt, sellerAmt, treasuryAmt, total);
    }

    function setPaused(bool p, bytes32 reasonHash) external onlyOwner {
        paused = p; emit Paused(p, reasonHash);
    }
    function freezeTrack(uint256 trackId, bool f, bytes32 reasonHash) external onlyOwner {
        if (!_tracks[trackId].exists) revert TrackMissing();
        _tracks[trackId].frozen = f; emit TrackFrozen(trackId, f, reasonHash);
    }
    function appealRemedy(uint256 trackId, bytes32 appealHash) external {
        if (!_tracks[trackId].exists) revert TrackMissing();
        emit RemedyAppeal(trackId, msg.sender, appealHash); // D-REMEDY: notice/appeal record
    }
    function cancelOwnerProposal() external onlyOwner {
        pendingOwner = address(0); pendingOwnerEta = 0;
    }
    /// Renounce is deliberately impossible: governance must transfer to a
    /// named successor (multisig recommended), never vanish.
    function renounceOwnership() external pure { revert NotOwner(); }
}
