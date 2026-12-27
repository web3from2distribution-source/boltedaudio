// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRestLibs.sol";

/// @title BoltedAudioValueRegistryV2 — BAV rest corrections (layout 1-28 rest)
/// @notice Builds on rebuild-package/bav (295-line registry). Public HEAD
/// stated d095112f. NOT deployed / NOT live / no fixed claim. Canonical
/// registry remains unproven; this is a new generation, ABI-breaking where
/// noted (mintCopy gains expectedTokenId; createTrack gains mediaType).
/// Uniform NFT key: EVERY work copy is a key under ONE uniform rule —
/// ownership + its standing WOTS anchor unlock it; no special player/
/// entry pattern. "Uniform" is the rule, NOT one shared hash: each token
/// carries its own derived line (one line, one token), so a leaked line
/// endangers one copy, never the whole collection (Exodus uniform review
/// reconsidered 2026-12-24; same-hash wallet pattern rejected on that
/// ground — see docs/rebuild/UNIFORM-KEY-RECONSIDERED.md). Anchor moves
/// atomically behind the scenes on mint/buy and campaign settlement
/// (buyer-chosen line). A GIFT anchor is sender-chosen, so it is only
/// PROPOSED: token stays PendingKey until the recipient anchors it (or
/// another line) in their own tx — recipient consent, never sender fiat.
/// Plain gift clears seller anchor and sets explicit
/// PendingKey state; recipient app Sync auto-anchors from their one
/// collection key file. Creator entry bypass is entry-only (Mr. Redd set
/// sole bypass); it never bypasses canPlay/download for a copy. Stork apart.
/// Decisions named D-* in docs/DECISIONS.md; defaults below are the package
/// defaults, not S.owner-approved policy.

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
    // D-FEE-PIN (layout 1): canonical schedule hard-pinned at construction.
    // $0.01 = 10_000 USDC base units (6dp). A different schedule is a new
    // FEE_VERSION + deployment pack entry, never a silent constructor arg.
    uint256 public constant CANON_FEE = 10_000; // pin/mint/sample/send leg: $0.01
    uint256 public constant MIN_WORK_MINUTES = 45;
    uint256 public constant MIN_WORK_PRICE = 450_000; // $0.45 = 45 min x $0.01/min
    uint256 public constant MIN_PIN_PRICE = 450_000; // same floor across the board
    uint256 public constant MAX_TRACKS_PER_DAY = 20; // D-RATE-TRACKS backstop
    /// Anti-manufactured-waiver: relist only this long after delisting.
    uint256 public constant RELIST_COOLDOWN = 7 days;

    struct FeeSchedule { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
        uint256 sendArtistFee; uint256 sendTreasuryFee; }
    // BavTrack/BavFees/BavState live in BavRestLibs.sol (size split).

    IERC20 public immutable usdc;
    address public immutable treasury;
    uint256 public immutable minPinPrice; // locked MIN_PIN_PRICE ($0.45)
    function owner() external view returns (address) { return S.owner; }
    function pendingOwner() external view returns (address) { return S.pendingOwner; }
    function commissionRouter() external view returns (address) { return S.commissionRouter; }
    function pendingRouter() external view returns (address) { return S.pendingRouter; }
    function routerEta() external view returns (uint256) { return S.routerEta; }
    uint256 public constant ROUTER_DELAY = 2 days;
    function bindingAttestor() external view returns (address) { return S.bindingAttestor; }
    function pendingBindingAttestor() external view returns (address) { return S.pendingBindingAttestor; }
    function bindingAttestorEta() external view returns (uint256) { return S.bindingAttestorEta; }
    function pendingOwnerEta() external view returns (uint256) { return S.pendingOwnerEta; }
    uint256 public constant GOVERNANCE_WINDOW = 7 days;
    function paused() external view returns (bool) { return S.paused; }
    function entryTrackId() external view returns (uint256) { return S.entryTrackId; }
    function nextTokenId() external view returns (uint256) { return S.nextTokenId; }
    function nextTrackId() external view returns (uint256) { return S.nextTrackId; }
    BavState internal S; // all mappings; libraries DELEGATECALL with S
    bool private _lock;
    // Explicit getters preserving the old public-mapping ABI.
    function fees() external view returns (uint256, uint256, uint256, uint256, uint256) {
        return (S.fees.mintFee, S.fees.sampleFee, S.fees.pinFee,
            S.fees.sendArtistFee, S.fees.sendTreasuryFee);
    }
    function attestationUsed(bytes32 k) external view returns (bool) { return S.attestationUsed[k]; }
    function profiles(address a) external view returns (bool) { return S.profiles[a]; }
    function ownerOf(uint256 id) external view returns (address) { return S.ownerOf[id]; }
    function tokenTrack(uint256 id) external view returns (uint256) { return S.tokenTrack[id]; }
    function tokenMintPrice(uint256 id) external view returns (uint256) { return S.tokenMintPrice[id]; }
    function tokenWotsPkHash(uint256 id) external view returns (bytes32) { return S.wots[id]; }
    function anchorUsedBy(bytes32 h) external view returns (uint256) { return S.anchorUsedBy[h]; }
    function anchorTombstoned(bytes32 h) external view returns (bool) { return S.tomb[h]; }
    function proposedAnchor(uint256 id) external view returns (bytes32) { return S.proposed[id]; }
    function tokenKeyState(uint256 id) external view returns (KeyState) { return S.keyState[id]; }
    function pins(uint256 id) external view returns (address, uint256, bool) {
        BavPin storage pin = S.pins[id]; return (pin.seller, pin.price, pin.active);
    }
    function hasHeardSample(address a, uint256 t) external view returns (bool) { return S.heard[a][t]; }
    function balanceOf(address a) external view returns (uint256) { return S.balanceOf[a]; }
    function tracksCreatedDay(address a) external view returns (uint256) { return S.tracksCreatedDay[a]; }
    function tracksCreatedCount(address a) external view returns (uint256) { return S.tracksCreatedCount[a]; }
    function delistedAt(uint256 t) external view returns (uint256) { return S.delistedAt[t]; }
    function slotIntentNonce(address a) external view returns (uint256) { return S.slotIntentNonce[a]; }
    function trackByContent(bytes32 h) external view returns (uint256) { return S.trackByContent[h]; }
    function rightsHashOf(uint256 id) external view returns (bytes32) { return S.rightsHash[id]; }
    function explicitOf(uint256 id) external view returns (bool) { return S.tracks[id].explicit; }
    function slotConsentOf(address seller, uint256 trackId, uint256 price)
        external view returns (uint64 expiry, uint16 maxBps, uint32 qtyLeft) {
        BavSlotConsent storage c = S.slotConsent[keccak256(abi.encode(seller, trackId, price))];
        return (c.expiry, c.maxBps, c.qtyLeft);
    }

    event ProfileCreated(address indexed who);
    event TrackCreated(uint256 indexed trackId, address indexed artist, uint256 price,
        MediaType mediaType, bytes32 bindingHash, bool attested);
    event TrackDelisted(uint256 indexed trackId, bool delisted);
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);
    /// Ruling 9A immutable cover history: genesis (old=0) at creation,
    /// then every change. Hashes are keccak256 of the cover URI (uploaded
    /// covers are content-addressed by sha256 name, so the URI binds the
    /// image bytes). Logs cannot be edited or deleted; the log's block
    /// timestamp is the change time, creator is the artist who made it.
    event CoverChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldCoverHash, bytes32 newCoverHash, string newCoverURI);
    event Minted(address indexed minter, uint256 indexed trackId, uint256 firstTokenId, uint256 qty);
    /// @notice Gross/net receipt (layout 1,3; ruling 49A exact):
    /// grossPaid = quoted total, receivedBack = self-legs that never
    /// left the payer, netCost = actual balance delta (gross - back).
    /// Creator single mint: gross 10_000, back 0, net 10_000;
    /// treasury==creator: gross 10_000, back 10_000, net 0.
    /// Gas (POL) is never blended into these USDC fields; UI shows it apart.
    event MintReceipt(address indexed minter, uint256 indexed trackId, uint256 qty,
        uint256 grossPaid, uint256 receivedBack, uint256 netCost, bytes32 quoteHash);
    /// Ruling 49A exact receipt (see BavCoreLib): legs actually moved,
    /// self-legs 0, affiliate leg separate, legs sum to total.
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt,
        uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event Unpinned(uint256 indexed tokenId);
    /// @notice Explicit sample result, never a silent no-op (layout 6).
    /// code: 0=PAID_FIRST, 1=ARTIST_FREE, 2=ALREADY_HEARD_FREE_REPLAY_DENIED
    event SampleResult(address indexed who, uint256 indexed trackId, uint8 code, uint256 paid);
    event Sent(uint256 indexed tokenId, address indexed from, address indexed to, bool exitWaived);
    event WotsAnchored(uint256 indexed tokenId, bytes32 pkHash);
    event WotsRevoked(uint256 indexed tokenId, bytes32 oldPkHash);
    event KeyPending(uint256 indexed tokenId, address indexed holder);
    event AnchorProposed(uint256 indexed tokenId, address indexed to, bytes32 pkHash);
    event CommissionRouterSet(address indexed router);
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event RouterProposed(address indexed router, uint256 eta);
    event Paused(bool paused, bytes32 reasonHash);
    event TrackFrozen(uint256 indexed trackId, bool frozen, bytes32 reasonHash);
    event RemedyAppeal(uint256 indexed trackId, address indexed who, bytes32 appealHash);
    event EntryGateSet(uint256 indexed trackId, address indexed creator);
    event SlotConsentSet(address indexed seller, uint256 indexed trackId, uint256 price, uint256 maxBps, uint256 qty, uint256 expiry);
    event SampleChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldSampleHash, bytes32 newSampleHash, string newSampleURI,
        uint256 workVersion);
    event TracklistChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldTracklistHash, bytes32 newTracklistHash,
        string newTracklistURI, uint256 workVersion);
    event PartExplicitSet(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator);
    event WorkUpdated(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 workVersion);
    event V1GenesisClaimed(uint256 indexed v1TrackId, uint256 indexed trackId,
        address indexed creator);
    event CreatorTransferProposed(uint256 indexed trackId,
        address indexed from, address indexed to);
    event CreatorTransferred(uint256 indexed trackId,
        address indexed from, address indexed to);
    event StoragePaid(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 storageBytes, uint256 amount,
        uint256 totalStorageBytes, uint256 totalStoragePaid);
    event PartAdded(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 contentHash, MediaType mediaType,
        string mediaURI, uint256 durationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    event PartReplaced(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 oldContentHash, bytes32 newContentHash,
        MediaType mediaType, string mediaURI, uint256 oldDurationMinutes,
        uint256 newDurationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);

    error NotOwner(); error PausedErr(); error Frozen(); error Delisted(); error BadQty();
    error BadPrice(); error NotTokenOwner(); error NotPinned(); error MaxTotal();
    error Allowance(); error Balance(); error Reentrant();
    error NotRouter(); error ZeroAddr(); error AnchorMismatch(); error FirstId();
    error PlainTransferBlocked(); error FeeScheduleMismatch(); error PinBelowFloor();
    error NoWotsSignature(); error BadWotsLine(); error DuplicateWotsLine();
    error RateLimited(); error BadAttestation(); error TrackMissing();
    error SelfTransfer(); error DuplicateToken(); error BadBps(); error EntryGateSetAlready();
    error Timelock(); error SelfDealing(); error SameCover(); error BadIntent();
    error DuplicateContent(); error Takedown(); error NoSellerConsent();
    error BadDuration(); error BadPart();
    error SameSample(); error SameTracklist(); error BadStorage(); error BadContentHash();
    error ExplicitLocked();

    modifier onlyOwner() { if (msg.sender != S.owner) revert NotOwner(); _; }
    modifier notPaused() { if (S.paused) revert PausedErr(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }

    constructor(address usdc_, address treasury_, FeeSchedule memory fees_, uint256 minPinPrice_) {
        if (usdc_ == address(0) || treasury_ == address(0)) revert ZeroAddr();
        if (fees_.mintFee != CANON_FEE || fees_.sampleFee != CANON_FEE || fees_.pinFee != CANON_FEE
            || fees_.sendArtistFee != CANON_FEE || fees_.sendTreasuryFee != CANON_FEE)
            revert FeeScheduleMismatch();
        if (minPinPrice_ != MIN_PIN_PRICE) revert PinBelowFloor();
        usdc = IERC20(usdc_); treasury = treasury_;
        S.fees = BavFees(fees_.mintFee, fees_.sampleFee, fees_.pinFee,
            fees_.sendArtistFee, fees_.sendTreasuryFee);
        minPinPrice = minPinPrice_; S.owner = msg.sender;
        S.nextTokenId = 1; S.nextTrackId = 1;
    }

    // ---- quotes + receipts (layout 1,2,3) ----
    function quoteMint(address minter, uint256 trackId, uint256 qty)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteMint(S, minter, trackId, qty, MIN_BULK, MAX_BATCH);
    }
    function quoteMintReceipt(address minter, uint256 trackId, uint256 qty, uint256 expiry)
        public view returns (QuoteReceipt memory q, bytes32 quoteHash) {
        return BavCoreLib.quoteMintReceipt(S, address(this), FEE_VERSION,
            S.nextTokenId, MIN_BULK, MAX_BATCH, minter, trackId, qty, expiry);
    }
    /// @notice Send quote, ruling 24B: this ONE total is the fee for a
    /// single sendCopy AND for a whole sendBatch/sendBatchAndAnchor of
    /// any copy count (flat, never multiplied by copies) — interfaces
    /// must not scale it by batch size. Exit-waived states quote 0,
    /// exactly what execution charges (pause/freeze waive for all;
    /// delist waives non-artist holders only, mirroring _sendQuote).
    function quoteTransfer(address sender, uint256 trackId)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteTransfer(S, S.paused, sender, trackId);
    }
    function quoteBuyPinned(address buyer, uint256 tokenId)
        public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        return BavCoreLib.quoteBuyPinned(S, buyer, tokenId);
    }

    function registerProfile() external { BavCoreLib.profile(S, msg.sender); }
    function _requireTokenOwner(uint256 tokenId) internal view {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
    }
    function _track(uint256 trackId) internal view returns (BavTrack storage t) {
        t = S.tracks[trackId];
        if (!t.exists) revert TrackMissing();
    }
    function _requireArtistTrack(uint256 trackId) internal view returns (BavTrack storage t) {
        t = _track(trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
    }
    function _requireLine(bytes32 h) internal pure {
        if (h == bytes32(0)) revert NoWotsSignature();
    }
    // ---- track creation with truth validation (layout 19,20,22) ----
    /// Living work: durationMinutes is the genesis part length (>=45);
    /// price must clear $0.45 and a penny per minute (ruling 4C).
    function createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes) external notPaused returns (uint256 id) {
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, durationMinutes, false);
    }
    /// @notice Attested path: server that stored the ciphertext signs the
    /// binding (EIP-191 over bindingHash+chain+registry+expiry). Required
    /// once S.bindingAttestor is set (D-BINDING); until then tracks are
    /// created unattested and MUST be labelled so in catalog/UI.
    function createTrackAttested(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes, uint256 expiry, bytes calldata sig)
        external notPaused returns (uint256 id) {
        BavCoreLib.verifyAttestation(S, S.bindingAttestor, price, contentHash,
            mediaType, mediaURI, sampleURI, coverURI, durationMinutes, expiry, sig);
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, durationMinutes, true);
    }
    function _createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes, bool attested) internal returns (uint256 id) {
        id = BavCoreLib.createTrack(S, S.nextTrackId, S.bindingAttestor != address(0),
            MIN_WORK_PRICE, MAX_TRACKS_PER_DAY, price, contentHash, mediaType,
            mediaURI, sampleURI, coverURI, durationMinutes, attested);
        S.nextTrackId = id + 1;
    }
    /// Ruling 21A: rights-attested creation (attestor signs rights hash).
    function createTrackRightsAttested(uint256 price, bytes32 contentHash, bytes32 rightsHash,
        MediaType mediaType, string calldata mediaURI, string calldata sampleURI,
        string calldata coverURI, uint256 durationMinutes, uint256 expiry,
        bytes calldata sig) external notPaused returns (uint256 id) {
        BavCoreLib.verifyRightsAttestation(S, S.bindingAttestor, price, contentHash, rightsHash,
            mediaType, mediaURI, sampleURI, coverURI, durationMinutes, expiry, sig);
        id = _createTrack(price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, durationMinutes, true);
        S.rightsHash[id] = rightsHash;
    }
    /// Ruling 19A seller consent for router slot settlement. Seller sets
    /// own consent; campaigns router records it from createCampaign.
    function setSlotConsent(uint256 trackId, uint256 price, uint256 maxBps,
        uint256 qty, uint256 expiry) external {
        _recordSlotConsent(msg.sender, trackId, price, maxBps, qty, expiry);
    }
    function recordSlotConsent(address seller, uint256 trackId, uint256 price,
        uint256 maxBps, uint256 qty, uint256 expiry) external {
        if (msg.sender != S.commissionRouter) revert NotRouter();
        _recordSlotConsent(seller, trackId, price, maxBps, qty, expiry);
    }
    function _recordSlotConsent(address seller, uint256 trackId, uint256 price,
        uint256 maxBps, uint256 qty, uint256 expiry) internal {
        BavCoreLib.recordSlotConsent(S, minPinPrice, seller, trackId, price,
            maxBps, qty, expiry);
    }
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
        BavCoreLib.executeBindingAttestorRotation(S);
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
        uint256 storageBytes) external notPaused nonReentrant
        returns (uint256 partIndex) {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        return _addPart(trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes);
    }
    function addPartAttested(uint256 trackId, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) external notPaused nonReentrant
        returns (uint256 partIndex) {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            type(uint256).max, contentHash, mediaType, mediaURI,
            durationMinutes, storageBytes, expiry, sig);
        return _addPart(trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes);
    }
    function _addPart(uint256 trackId, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, uint256 durationMinutes, uint256 newPrice,
        uint256 storageBytes) internal returns (uint256 partIndex) {
        return BavTradeLib.addPart(S, IBavUsdc(address(usdc)), treasury,
            MIN_WORK_PRICE, trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes);
    }
    function replacePart(uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes) external notPaused nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        _replacePart(trackId, partIndex, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes);
    }
    function replacePartAttested(uint256 trackId, uint256 partIndex,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) external notPaused nonReentrant {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            partIndex, contentHash, mediaType, mediaURI, durationMinutes,
            storageBytes, expiry, sig);
        _replacePart(trackId, partIndex, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes);
    }
    function _replacePart(uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes) internal {
        BavTradeLib.replacePart(S, IBavUsdc(address(usdc)), treasury,
            MIN_WORK_PRICE, trackId, partIndex, contentHash, mediaType,
            mediaURI, durationMinutes, newPrice, storageBytes);
    }
    /// Ruling 5B (Mr. Redd, 2026-12-26): sample updates with public
    /// history; supersedes ruling 54 sample-lock. Creator pays added
    /// storage (7A). Owners/sample buyers keep access.
    function setSample(uint256 trackId, string calldata sampleURI,
        bytes32 sampleHash, uint256 storageBytes)
        external notPaused nonReentrant {
        BavCoreLib.setSample(S, IBavUsdc(address(usdc)), treasury, trackId,
            sampleURI, sampleHash, storageBytes);
    }
    /// Ruling 6B: tracklist updates with public history (cover: 9A).
    function setTracklist(uint256 trackId, string calldata tracklistURI,
        uint256 storageBytes) external notPaused nonReentrant {
        BavCoreLib.setTracklist(S, IBavUsdc(address(usdc)), treasury,
            trackId, tracklistURI, storageBytes);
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
    /// Ruling 7A quote: one year at $0.05/GB-month, rounded up.
    function quoteStorage(uint256 storageBytes) external pure returns (uint256) {
        return BavCoreLib.quoteStorage(storageBytes);
    }
    /// Ruling 16A: a V1 work migrates as the genesis part (part 0) of
    /// a living V2 work; each V1 id claims exactly once. Attested path
    /// required once S.bindingAttestor is set (12A).
    function claimV1Genesis(uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes) external notPaused returns (uint256 id) {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        id = _claimV1Genesis(v1TrackId, price, contentHash, mediaType,
            mediaURI, sampleURI, coverURI, durationMinutes, false);
    }
    function claimV1GenesisAttested(uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes, uint256 expiry, bytes calldata sig)
        external notPaused returns (uint256 id) {
        id = BavCoreLib.claimV1GenesisAttested(S, S.nextTrackId, S.bindingAttestor,
            MIN_WORK_PRICE, MAX_TRACKS_PER_DAY, v1TrackId, price, contentHash,
            mediaType, mediaURI, sampleURI, coverURI, durationMinutes, expiry, sig);
        S.nextTrackId = id + 1;
    }
    function _claimV1Genesis(uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI,
        uint256 durationMinutes, bool attested) internal returns (uint256 id) {
        id = BavCoreLib.claimV1Genesis(S, S.nextTrackId,
            S.bindingAttestor != address(0), MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            v1TrackId, price, contentHash, mediaType, mediaURI, sampleURI,
            coverURI, durationMinutes, attested);
        S.nextTrackId = id + 1;
    }
    function v1GenesisOf(uint256 v1TrackId) external view returns (uint256) {
        return S.v1Genesis[v1TrackId];
    }
    /// Ruling 19C: creator rights transfer by propose + accept (the
    /// accepting address may be a multisig). No instant/silent handover;
    /// owners, tokens, WOTS lines, history are untouched.
    function proposeCreatorTransfer(uint256 trackId, address to) external {
        BavCoreLib.proposeCreatorTransfer(S, trackId, to);
    }
    function acceptCreatorTransfer(uint256 trackId) external {
        BavCoreLib.acceptCreatorTransfer(S, trackId);
    }
    function cancelCreatorTransfer(uint256 trackId) external {
        BavCoreLib.cancelCreatorTransfer(S, trackId);
    }
    function pendingCreatorOf(uint256 trackId) external view returns (address) {
        return S.pendingCreator[trackId];
    }
    function partCount(uint256 trackId) external view returns (uint256) {
        return S.parts[trackId].length;
    }
    function getPart(uint256 trackId, uint256 partIndex) external view
        returns (bytes32 contentHash, MediaType mediaType, string memory mediaURI,
            uint256 durationMinutes, uint256 version, bool explicit) {
        return BavCoreLib.getPart(S, trackId, partIndex);
    }
    /// Bounded sequence page (creator order); never unbounded.
    function partsPage(uint256 trackId, uint256 cursor, uint256 limit)
        external view returns (bytes32[] memory hashes, uint8[] memory mediaTypes,
            string[] memory mediaURIs, uint256[] memory durations,
            uint256 nextCursor) {
        return BavCoreLib.partsPage(S, MAX_PAGE, trackId, cursor, limit);
    }
    function workMinutes(uint256 trackId) external view returns (uint256) {
        return S.totalMinutes[trackId];
    }
    function workVersion(uint256 trackId) external view returns (uint256) {
        return S.workVersion[trackId];
    }
    function priceFloor(uint256 trackId) external view returns (uint256) {
        return BavCoreLib.priceFloor(S, trackId, MIN_WORK_PRICE);
    }
    /// Ruling 9A (Mr. Redd, 2026-12-25): cover is presentation only,
    /// never rights or unlock. Artist may fix cover art any time —
    /// including while S.paused/frozen/delisted (e.g. a rights-issue fix) —
    /// and ONLY coverURI changes: contentHash, media/sample URIs, price,
    /// binding, pins, tokens, anchors, canPlay/canEnter are untouched.
    /// Every change appends immutable CoverChanged history (old/new
    /// hash, time, creator), so buyers can prove the cover at purchase.
    /// Ruling 31A: coverURI must be uploaded-cover form only
    /// (https://<host>/cover/<64 lowercase hex>.<jpg|png|webp>), on
    /// createTrack (all variants) and here; arbitrary external/ipfs/
    /// data URIs revert in ValidationLib.requireCoverURI.
    function setCover(uint256 trackId, string calldata coverURI) external {
        BavTradeLib.setCover(S, trackId, coverURI);
    }
    function delistTrack(uint256 trackId, bool delisted) external {
        BavCoreLib.delistTrack(S, RELIST_COOLDOWN, trackId, delisted);
    }
    // Catalog truth views (layout 21): chain is source, indexer must match.
    function trackCount() external view returns (uint256) { return S.nextTrackId - 1; }
    function getTrack(uint256 id) external view returns (address artist, uint256 price,
        bytes32 contentHash, MediaType mediaType, string memory mediaURI, string memory sampleURI,
        string memory coverURI, bytes32 bindingHash, bool attested, bool frozen, bool delisted, bool exists) {
        return BavCoreLib.getTrack(S, id);
    }
    function trackArtist(uint256 id) external view returns (address) { return S.tracks[id].artist; }
    function trackExists(uint256 id) external view returns (bool) { return S.tracks[id].exists; }
    function pinnedCount(address seller, uint256 trackId, uint256 price) public view returns (uint256) {
        return S.pinBucket[BavMoveLib.pinKey(seller, trackId, price)].length;
    }
    /// Bounded pin-bucket page; never returns an unbounded array.
    function pinnedPage(address seller, uint256 trackId, uint256 price,
        uint256 cursor, uint256 limit) external view
        returns (uint256[] memory ids, uint256 nextCursor) {
        return BavMoveLib.pinnedPage(S, seller, trackId, price, cursor, limit, MAX_PAGE);
    }
    function ownerTokenCount(address who) external view returns (uint256) {
        return S.ownerTokens[who].length;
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
        _requireLine(wotsPkHash);
        bytes32[] memory h = new bytes32[](1); h[0] = wotsPkHash;
        _mint(trackId, 1, expectedTokenId, maxTotal, h, bytes32(0));
    }
    function mintWithQuote(QuoteReceipt calldata q, bytes32 quoteHash, bytes32[] calldata wotsPkHashes)
        external notPaused nonReentrant {
        BavCoreLib.verifyMintQuote(S, address(this), FEE_VERSION, S.nextTokenId,
            MIN_BULK, MAX_BATCH, q, quoteHash);
        _mint(q.trackId, q.qty, q.expectedFirstTokenId, q.total, wotsPkHashes, quoteHash);
    }
    function _mint(uint256 trackId, uint256 qty, uint256 expectedFirst, uint256 maxTotal,
        bytes32[] memory hashes, bytes32 quoteHash) internal {
        S.nextTokenId = BavTradeLib.mint(S, IBavUsdc(address(usdc)), treasury, S.nextTokenId,
            MIN_BULK, MAX_BATCH, trackId, qty, expectedFirst, maxTotal, hashes, quoteHash);
    }

    /// @notice Explicit result codes; artist/repeat are named, never silent.
    function hearSample(uint256 trackId) external notPaused nonReentrant returns (uint8 code) {
        return BavTradeLib.hearSample(S, IBavUsdc(address(usdc)), trackId);
    }
    function sampleStatus(address who, uint256 trackId) external view returns (uint8) {
        return BavCoreLib.sampleStatus(S, who, trackId);
    }

    // ---- pin / buy (layout 24) ----
    function pinForSale(uint256 tokenId, uint256 price) external notPaused nonReentrant {
        BavTradeLib.pinForSale(S, IBavUsdc(address(usdc)), treasury, minPinPrice, tokenId, price);
    }
    function unpinFromSale(uint256 tokenId) external { BavCoreLib.unpinFromSale(S, tokenId); }
    function buyPinned(uint256 tokenId, uint256 maxTotal) external notPaused nonReentrant {
        _buyPinned(tokenId, maxTotal, bytes32(0));
    }
    /// @notice Anchored buy: pattern is bound to this exact tokenId in the
    /// same tx, no prediction race (layout 8). Zero hash = explicit error.
    function buyPinnedAndAnchor(uint256 tokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        _requireLine(wotsPkHash);
        _buyPinned(tokenId, maxTotal, wotsPkHash);
    }
    function _buyPinned(uint256 tokenId, uint256 maxTotal, bytes32 anchor) internal {
        BavTradeLib.buyPinned(S, IBavUsdc(address(usdc)), treasury, tokenId, maxTotal, anchor);
    }

    // ---- send/gift: exit transfers survive pause/freeze (layout 25) ----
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
        BavTradeLib.sendCopy(S, IBavUsdc(address(usdc)), treasury, S.paused, tokenId, to, anchor);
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
        BavTradeLib.sendBatch(S, IBavUsdc(address(usdc)), treasury, S.paused,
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
    /// @notice Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
    function keyStateOf(uint256 tokenId) external view returns (uint8) {
        return uint8(S.keyState[tokenId]);
    }
    /// @notice Bounded collection page: cursor = offset into holder's own
    /// token index, work O(limit) never O(total tokens). limit <= 100.
    function collectionPage(address who, uint256 cursor, uint256 limit)
        external view returns (uint256[] memory ids, uint256[] memory tracks,
            bytes32[] memory anchors, uint8[] memory reasons, uint256 nextCursor) {
        return BavMoveLib.collectionPage(S, who, cursor, limit, MAX_PAGE);
    }

    // ---- campaigns hook ----
    /// @notice Initial router set at deploy; rotation is timelocked and
    /// public (RouterProposed + eta), never instant. Owner should be a
    /// multisig; two-step transfer below prevents fat-finger loss. The
    /// router is NOT trusted with buyer funds: settlement additionally
    /// requires the buyer's own signed intent (below), so even a rogue
    /// router cannot force a purchase against a buyer's USDC allowance.
    function setCommissionRouter(address router) external onlyOwner {
        BavCoreLib.setCommissionRouter(S, ROUTER_DELAY, address(this), router);
    }
    function executeRouterRotation() external onlyOwner {
        BavCoreLib.executeRouterRotation(S, GOVERNANCE_WINDOW);
    }
    function cancelRouterRotation() external onlyOwner {
        S.pendingRouter = address(0); S.routerEta = 0;
    }
    /// Old router keeps settling during ROUTER_DELAY (named behaviour);
    /// proposal expires GOVERNANCE_WINDOW after eta if not executed.
    function proposeOwner(address next) external onlyOwner {
        BavCoreLib.proposeOwner(S, GOVERNANCE_WINDOW, next);
    }
    function acceptOwnership() external { BavCoreLib.acceptOwnership(S); }
    /// @notice Buyer intent digest: the exact bytes32 the buyer signs
    /// (EIP-191 signMessage over this digest). Binds registry, chain,
    /// buyer, seller, track, qty, price, affiliate, commission, maxTotal,
    /// the buyer anchor set, a one-time nonce and expiry — a router can
    /// settle ONLY this purchase, once, at or under maxTotal. Any term
    /// changed after signing (rate, price, anchors) invalidates it.
    function slotIntentDigest(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry) public view returns (bytes32) {
        return BavTradeLib.slotIntentDigest(address(this), S.slotIntentNonce[buyer], buyer, seller,
            trackId, qty, pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry);
    }
    // Deprecated pre-intent selectors: always revert (intent required).
    function settleSlotBuy(address, address, uint256, uint256, uint256, address, uint256, uint256)
        external pure returns (uint256) { revert BadIntent(); }
    function settleSlotBuyAndAnchor(address, address, uint256, uint256, uint256, address,
        uint256, uint256, bytes32[] calldata) external pure returns (uint256) { revert BadIntent(); }
    function settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        uint256 expiry, bytes calldata buyerSig)
        external nonReentrant returns (uint256 total) {
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, new bytes32[](0), expiry, buyerSig);
    }
    /// @notice Campaign settlement + buyer anchors atomically (same order
    /// as moved pinned copies). Buyer plays immediately; no anchor step.
    /// Anchors are inside the signed intent, so the router cannot swap in
    /// its own line for the buyer's copies.
    function settleSlotBuyAndAnchor(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] calldata buyerPkHashes, uint256 expiry, bytes calldata buyerSig)
        external nonReentrant returns (uint256 total) {
        if (buyerPkHashes.length != qty) revert AnchorMismatch();
        return _settleSlotBuy(buyer, seller, trackId, qty, pricePerCopy, affiliate,
            commissionBps, maxTotal, buyerPkHashes, expiry, buyerSig);
    }
    function _settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry, bytes calldata buyerSig)
        internal returns (uint256 total) {
        return BavTradeLib.settle(S, IBavUsdc(address(usdc)), treasury, S.commissionRouter,
            S.paused, minPinPrice, MAX_OPERATIONAL_BATCH, buyer, seller, trackId, qty,
            pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry, buyerSig);
    }

    function setPaused(bool p, bytes32 reasonHash) external onlyOwner {
        S.paused = p; emit Paused(p, reasonHash);
    }
    function freezeTrack(uint256 trackId, bool f, bytes32 reasonHash) external onlyOwner {
        BavCoreLib.freezeTrack(S, trackId, f, reasonHash);
    }
    function appealRemedy(uint256 trackId, bytes32 appealHash) external {
        BavCoreLib.appealRemedy(S, trackId, appealHash);
    }
    function cancelOwnerProposal() external onlyOwner {
        S.pendingOwner = address(0); S.pendingOwnerEta = 0;
    }
    /// Renounce is deliberately impossible: governance must transfer to a
    /// named successor (multisig recommended), never vanish.
    function renounceOwnership() external pure { revert NotOwner(); }
}
