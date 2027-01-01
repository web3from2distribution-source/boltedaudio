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



abstract contract BavRegistryState {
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
}
