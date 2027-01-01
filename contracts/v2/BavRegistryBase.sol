// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BoltedAudioValueRegistryV2.sol for Remix (page froze on the
/// 800-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";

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



abstract contract BavRegistryBase {
    /// Mint ceiling only. The app deliberately exposes at most 100 copies
    /// until a later revenue/operations unlock. A 10,000-copy single call
    /// is expected to exceed ordinary Polygon block/RPC gas limits (local
    /// measurement: ~159k gas/copy at 100), so this ceiling is future
    /// headroom, not a promise that one 10,000-copy transaction can land.
    uint256 internal constant MAX_BATCH = 10_000;
    /// Operational loops stay bounded independently of the mint ceiling:
    /// send/anchor/campaign settlement and collection paging remain <=100.
    uint256 internal constant MAX_OPERATIONAL_BATCH = 100;
    uint256 internal constant MAX_PAGE = 100;
    uint256 internal constant MIN_BULK = 10;
    uint256 internal constant FEE_VERSION = 2;
    // D-FEE-PIN (layout 1): canonical schedule hard-pinned at construction.
    // $0.01 = 10_000 USDC base units (6dp). A different schedule is a new
    // FEE_VERSION + deployment pack entry, never a silent constructor arg.
    uint256 internal constant CANON_FEE = 10_000; // pin/mint/sample/send leg: $0.01
    uint256 internal constant MIN_WORK_MINUTES = 45;
    uint256 internal constant MIN_WORK_PRICE = 450_000; // $0.45 = 45 min x $0.01/min
    uint256 internal constant MIN_PIN_PRICE = 450_000; // same floor across the board
    uint256 internal constant MAX_TRACKS_PER_DAY = 20; // D-RATE-TRACKS backstop
    /// Anti-manufactured-waiver: relist only this long after delisting.
    uint256 internal constant RELIST_COOLDOWN = 7 days;

    // FeeSchedule struct stays declared on BoltedAudioValueRegistryV2
    // (tests/ABI reference BoltedAudioValueRegistryV2.FeeSchedule);
    // this base constructor takes the identical-field BavFees.
    // BavTrack/BavFees/BavState live in BavTypes.sol (size split).

    IBavUsdc public immutable usdc;
    address public immutable treasury;
    /// Residual 4: storage escrow ledger, bound at construction
    /// (deploy BavStorageLedger BEFORE this registry).
    address public immutable storageLedger;
    function minPinPrice() external pure returns (uint256) { return MIN_PIN_PRICE; }
    function owner() external view returns (address) { return S.owner; }
    function pendingOwner() external view returns (address) { return S.pendingOwner; }
    function commissionRouter() external view returns (address) { return S.commissionRouter; }
    function pendingRouter() external view returns (address) { return S.pendingRouter; }
    uint256 internal constant ROUTER_DELAY = 2 days;
    function bindingAttestor() external view returns (address) { return S.bindingAttestor; }
    function pendingBindingAttestor() external view returns (address) { return S.pendingBindingAttestor; }
    function wiringDeadline() external view returns (uint256) { return S.wiringDeadline; }
    function trackFrozen(uint256 id) external view returns (bool) {
        return BavMoveLib.isFrozen(S, id); }
    uint256 internal constant GOVERNANCE_WINDOW = 7 days;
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
    function profiles(address a) external view returns (bool) { return S.profiles[a]; }
    function ownerOf(uint256 id) external view returns (address) { return S.ownerOf[id]; }
    function tokenTrack(uint256 id) external view returns (uint256) { return S.tokenTrack[id]; }
    function tokenMintPrice(uint256 id) external view returns (uint256) { return S.tokenMintPrice[id]; }
    function tokenWotsPkHash(uint256 id) external view returns (bytes32) { return S.wots[id]; }
    function anchorUsedBy(bytes32 h) external view returns (uint256) { return S.anchorUsedBy[h]; }
    function anchorTombstoned(bytes32 h) external view returns (bool) { return S.tomb[h]; }
    function proposedAnchor(uint256 id) external view returns (bytes32) { return S.proposed[id]; }
    function pins(uint256 id) external view returns (address, uint256, bool) {
        BavPin storage pin = S.pins[id]; return (pin.seller, pin.price, pin.active);
    }
    function hasHeardSample(address a, uint256 t) external view returns (bool) { return S.heard[a][t]; }
    function balanceOf(address a) external view returns (uint256) { return S.balanceOf[a]; }
    function trackByContent(bytes32 h) external view returns (uint256) { return S.trackByContent[h]; }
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

    constructor(address usdc_, address treasury_, address storageLedger_,
        BavFees memory fees_, uint256 minPinPrice_) {
        if (usdc_ == address(0) || treasury_ == address(0)
            || storageLedger_ == address(0)) revert ZeroAddr();
        if (fees_.mintFee != CANON_FEE || fees_.sampleFee != CANON_FEE || fees_.pinFee != CANON_FEE
            || fees_.sendArtistFee != CANON_FEE || fees_.sendTreasuryFee != CANON_FEE)
            revert FeeScheduleMismatch();
        if (minPinPrice_ != MIN_PIN_PRICE) revert PinBelowFloor();
        usdc = IBavUsdc(usdc_); treasury = treasury_; storageLedger = storageLedger_;
        S.fees = fees_;
        S.owner = msg.sender;
        S.nextTokenId = 1; S.nextTrackId = 1;
        S.wiringDeadline = block.timestamp + 7 days; // fix 2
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
    function _requireLine(bytes32 h) internal pure {
        if (h == bytes32(0)) revert NoWotsSignature();
    }
    // ---- track creation with truth validation (layout 19,20,22) ----
    /// Living work: durationMinutes is the genesis part length (>=45);
    /// price must clear $0.45 and a penny per minute (ruling 4C).
    function createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) external notPaused nonReentrant returns (uint256 id) {
        return _createTrack(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes);
    }
    /// @notice Attested path: server that stored the ciphertext signs the
    /// binding (EIP-191 over bindingHash+chain+registry+expiry). Required
    /// once S.bindingAttestor is set (D-BINDING); until then tracks are
    /// created unattested and MUST be labelled so in catalog/UI.
    function createTrackAttested(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createTrackAttested(S, storageLedger,
            id, S.bindingAttestor, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            price, contentHash, mediaType, mediaURI, sampleURI, sampleHash,
            coverURI, durationMinutes, explicit, storageBytes, expiry, sig);
    }
    function _createTrack(uint256 price, bytes32 contentHash, MediaType mediaType,
        string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) internal returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createPlain(S, storageLedger, id,
            S.bindingAttestor != address(0), MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            price, contentHash, mediaType, mediaURI, sampleURI, sampleHash,
            coverURI, durationMinutes, explicit, storageBytes);
    }
    /// Ruling 21A: rights-attested creation (attestor signs rights hash).
    function createTrackRightsAttested(uint256 price, bytes32 contentHash, bytes32 rightsHash,
        MediaType mediaType, string calldata mediaURI, string calldata sampleURI,
        bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes,
        bool explicit, uint256 storageBytes, uint256 expiry,
        bytes calldata sig) external notPaused nonReentrant returns (uint256 id) {
        id = S.nextTrackId; S.nextTrackId = id + 1;
        id = BavTradeLib.createRights(S, storageLedger,
            id, S.bindingAttestor, MIN_WORK_PRICE, MAX_TRACKS_PER_DAY,
            rightsHash, price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes,
            expiry, sig);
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
        BavCoreLib.recordSlotConsent(S, MIN_PIN_PRICE, seller, trackId, price,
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
        BavCoreLib.executeBindingAttestorRotation(S, GOVERNANCE_WINDOW);
    }
    function cancelBindingAttestorProposal() external onlyOwner {
        BavCoreLib.cancelAttestorProposal(S);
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
        uint256 storageBytes, bool explicit) external notPaused nonReentrant
        returns (uint256 partIndex) {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        return BavTradeLib.addPart(S, storageLedger,
            MIN_WORK_PRICE, trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit);
    }
    function addPartAttested(uint256 trackId, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes,
        bool explicit, uint256 expiry, bytes calldata sig)
        external notPaused nonReentrant returns (uint256 partIndex) {
        return BavTradeLib.addPartAttested(S, storageLedger,
            MIN_WORK_PRICE, trackId, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit, expiry, sig);
    }
    function replacePart(uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes, bool explicit)
        external notPaused nonReentrant {
        if (S.bindingAttestor != address(0)) revert BadAttestation();
        BavTradeLib.replacePart(S, storageLedger,
            MIN_WORK_PRICE, trackId, partIndex, contentHash, mediaType,
            mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function replacePartAttested(uint256 trackId, uint256 partIndex,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) external notPaused nonReentrant {
        BavTradeLib.replacePartAttested(S, storageLedger,
            MIN_WORK_PRICE, trackId, partIndex, contentHash, mediaType, mediaURI,
            durationMinutes, newPrice, storageBytes, explicit, expiry, sig);
    }
    /// Ruling 5B (Mr. Redd, 2026-12-26): sample updates with public
    /// history; supersedes ruling 54 sample-lock. Creator pays added
    /// storage (7A). Owners/sample buyers keep access.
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
