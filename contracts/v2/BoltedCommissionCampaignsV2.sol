// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;

/// @title BoltedCommissionCampaignsV2 — layout 24,27 corrections
/// @notice Seller/inventory validation at creation, pin-price floor read
/// from the registry, ONE expiry rule for direct + affiliate + join + pin.
/// NOT deployed/live. Verification pack: docs/CAMPAIGNS_VERIFICATION.md.
interface IRegistryV2 {
    function settleSlotBuy(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal)
        external returns (uint256 total);
    function settleSlotBuyAndAnchor(address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] calldata buyerPkHashes) external returns (uint256 total);
    function trackExists(uint256 id) external view returns (bool);
    function pinnedCount(address seller, uint256 trackId, uint256 price) external view returns (uint256);
    function minPinPrice() external view returns (uint256);
}
contract BoltedCommissionCampaignsV2 {
    uint256 public constant MAX_BPS = 5_000;
    struct Campaign { address seller; uint256 trackId; uint256 pricePerCopy;
        uint256 bps; uint256 expiry; bool active; }
    IRegistryV2 public immutable registry;
    uint256 public nextCampaignId = 1;
    mapping(uint256 => Campaign) public campaigns;
    mapping(uint256 => mapping(address => uint256)) public affiliateMinBps; // minBps+1
    mapping(uint256 => mapping(address => bool)) public slotPinned;

    event CampaignCreated(uint256 indexed id, address indexed seller, uint256 trackId,
        uint256 pricePerCopy, uint256 bps, uint256 expiry, uint256 pinnedInventory);
    event CampaignDeactivated(uint256 indexed id);
    event RateSet(uint256 indexed id, uint256 bps);
    event AffiliateJoined(uint256 indexed id, address indexed affiliate, uint256 minBps);
    event SlotPinned(uint256 indexed id, address indexed affiliate);
    event SlotUnpinned(uint256 indexed id, address indexed affiliate);
    event SlotBought(uint256 indexed id, address indexed buyer, address indexed affiliate, uint256 qty, uint256 total);

    error BadBps(); error BadQty(); error Expired(); error NotJoined(); error NotPinnedSlot();
    error RateBelowFloor(); error ZeroAddr(); error NoInventory(); error BadExpiry();
    error PriceBelowFloor(); error TrackMissing(); error NotSeller(); error CampaignMissing(); error SelfDealing();

    constructor(address registry_) {
        if (registry_ == address(0) || registry_.code.length == 0) revert ZeroAddr();
        registry = IRegistryV2(registry_);
    }
    /// @notice The single expiry rule. expiry==0 means no expiry (D-EXPIRY:
    /// named, deliberate); otherwise live iff block.timestamp <= expiry.
    function isLive(uint256 id) public view returns (bool) {
        Campaign storage c = campaigns[id];
        return c.active && (c.expiry == 0 || block.timestamp <= c.expiry);
    }
    function _requireLive(uint256 id) internal view {
        if (!isLive(id)) revert Expired();
    }
    function _requireLiveQty(uint256 id, uint256 qty) internal view {
        _requireLive(id);
        if (qty == 0) revert BadQty();
    }
    function createCampaign(uint256 trackId, uint256 pricePerCopy, uint256 bps, uint256 expiry)
        external returns (uint256 id) {
        if (bps > MAX_BPS) revert BadBps();
        if (!registry.trackExists(trackId)) revert TrackMissing();
        if (pricePerCopy < registry.minPinPrice()) revert PriceBelowFloor();
        if (expiry != 0 && expiry <= block.timestamp) revert BadExpiry();
        uint256 inv = registry.pinnedCount(msg.sender, trackId, pricePerCopy);
        if (inv == 0) revert NoInventory(); // seller must actually pin copies
        id = nextCampaignId++;
        campaigns[id] = Campaign(msg.sender, trackId, pricePerCopy, bps, expiry, true);
        emit CampaignCreated(id, msg.sender, trackId, pricePerCopy, bps, expiry, inv);
    }
    function deactivateCampaign(uint256 id) external {
        if (campaigns[id].seller == address(0)) revert CampaignMissing();
        if (campaigns[id].seller != msg.sender) revert NotSeller();
        campaigns[id].active = false; emit CampaignDeactivated(id);
    }
    function setRate(uint256 id, uint256 bps) external {
        Campaign storage c = campaigns[id];
        if (c.seller == address(0)) revert CampaignMissing();
        if (c.seller != msg.sender) revert NotSeller();
        if (bps > MAX_BPS) revert BadBps();
        c.bps = bps; emit RateSet(id, bps);
    }
    function joinCampaign(uint256 id, uint256 minBps) external {
        if (campaigns[id].seller == address(0)) revert CampaignMissing();
        if (msg.sender == campaigns[id].seller) revert NotSeller(); // no self-affiliate wash
        _requireLive(id);
        if (minBps > MAX_BPS) revert BadBps();
        affiliateMinBps[id][msg.sender] = minBps + 1;
        emit AffiliateJoined(id, msg.sender, minBps);
    }
    function pinSlot(uint256 id) external {
        _requireLive(id);
        if (affiliateMinBps[id][msg.sender] == 0) revert NotJoined();
        slotPinned[id][msg.sender] = true; emit SlotPinned(id, msg.sender);
    }
    function unpinSlot(uint256 id) external { // exit always, ungated
        if (slotPinned[id][msg.sender]) { slotPinned[id][msg.sender] = false; emit SlotUnpinned(id, msg.sender); }
    }

    function buySlotViaAffiliateProfile(uint256 id, address affiliate, uint256 qty, uint256 maxTotal)
        external returns (uint256 total) {
        return _buySlotViaAffiliateProfile(id, affiliate, qty, maxTotal, new bytes32[](0));
    }
    /// @notice Buyer WOTS anchors ride the same settlement tx: every copy
    /// is a key immediately, no separate anchor transaction/step.
    function buySlotViaAffiliateProfileAndAnchor(uint256 id, address affiliate, uint256 qty,
        uint256 maxTotal, bytes32[] calldata buyerPkHashes) external returns (uint256 total) {
        return _buySlotViaAffiliateProfile(id, affiliate, qty, maxTotal, buyerPkHashes);
    }
    function _buySlotViaAffiliateProfile(uint256 id, address affiliate, uint256 qty,
        uint256 maxTotal, bytes32[] memory anchors) internal returns (uint256 total) {
        _requireLiveQty(id, qty);
        if (affiliate == address(0)) revert ZeroAddr();
        Campaign storage c = campaigns[id];
        if (affiliate == msg.sender || affiliate == c.seller) revert SelfDealing(); // buyer=affiliate wash
        if (!slotPinned[id][affiliate]) revert NotPinnedSlot();
        uint256 floorBps = affiliateMinBps[id][affiliate];
        if (floorBps == 0) revert NotJoined();
        if (c.bps < floorBps - 1) revert RateBelowFloor();
        total = anchors.length == 0
            ? registry.settleSlotBuy(msg.sender, c.seller, c.trackId, qty,
                c.pricePerCopy, affiliate, c.bps, maxTotal)
            : registry.settleSlotBuyAndAnchor(msg.sender, c.seller, c.trackId, qty,
                c.pricePerCopy, affiliate, c.bps, maxTotal, anchors);
        emit SlotBought(id, msg.sender, affiliate, qty, total);
    }
    function buySlotDirect(uint256 id, uint256 qty, uint256 maxTotal) external returns (uint256 total) {
        return _buySlotDirect(id, qty, maxTotal, new bytes32[](0));
    }
    function buySlotDirectAndAnchor(uint256 id, uint256 qty, uint256 maxTotal,
        bytes32[] calldata buyerPkHashes) external returns (uint256 total) {
        return _buySlotDirect(id, qty, maxTotal, buyerPkHashes);
    }
    function _buySlotDirect(uint256 id, uint256 qty, uint256 maxTotal,
        bytes32[] memory anchors) internal returns (uint256 total) {
        _requireLiveQty(id, qty); // unified: direct path honours expiry too
        Campaign storage c = campaigns[id];
        total = anchors.length == 0
            ? registry.settleSlotBuy(msg.sender, c.seller, c.trackId, qty,
                c.pricePerCopy, address(0), 0, maxTotal)
            : registry.settleSlotBuyAndAnchor(msg.sender, c.seller, c.trackId, qty,
                c.pricePerCopy, address(0), 0, maxTotal, anchors);
        emit SlotBought(id, msg.sender, address(0), qty, total);
    }
}
