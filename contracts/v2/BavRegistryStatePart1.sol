// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";

abstract contract BavRegistryStatePart1 {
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
