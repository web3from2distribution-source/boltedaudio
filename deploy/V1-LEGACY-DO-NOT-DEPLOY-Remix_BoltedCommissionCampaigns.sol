// LEGACY V1 — DO NOT DEPLOY. Superseded by contracts/v2 + clean-restart pack.
// BoltedCommissionCampaigns — flattened single file for Remix (copy/paste or import from GitHub).
// Source: contracts/BoltedCommissionCampaigns.sol + OpenZeppelin dependencies inlined.
// Compiler: solc 0.8.24 (pinned), EVM cancun, viaIR ON, optimizer ON 200 runs.
// Deploy on Polygon mainnet (chain 137) AFTER the registry. constructor arg: registry_ (address).
// Deployed size 10,578 bytes. See deploy/DEPLOYMENT-DIRECTIONS.md.
// Test beta; unaudited; deployment-ready pending final review, not yet deployed.


// SPDX-License-Identifier: MIT

// File @openzeppelin/contracts/utils/Context.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.0.1) (utils/Context.sol)

pragma solidity ^0.8.20;

/**
 * @dev Provides information about the current execution context, including the
 * sender of the transaction and its data. While these are generally available
 * via msg.sender and msg.data, they should not be accessed in such a direct
 * manner, since when dealing with meta-transactions the account sending and
 * paying for execution may not be the actual sender (as far as an application
 * is concerned).
 *
 * This contract is only required for intermediate, library-like contracts.
 */
abstract contract Context {
    function _msgSender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _msgData() internal view virtual returns (bytes calldata) {
        return msg.data;
    }

    function _contextSuffixLength() internal view virtual returns (uint256) {
        return 0;
    }
}


// File @openzeppelin/contracts/access/Ownable.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.0.0) (access/Ownable.sol)

pragma solidity ^0.8.20;

/**
 * @dev Contract module which provides a basic access control mechanism, where
 * there is an account (an owner) that can be granted exclusive access to
 * specific functions.
 *
 * The initial owner is set to the address provided by the deployer. This can
 * later be changed with {transferOwnership}.
 *
 * This module is used through inheritance. It will make available the modifier
 * `onlyOwner`, which can be applied to your functions to restrict their use to
 * the owner.
 */
abstract contract Ownable is Context {
    address private _owner;

    /**
     * @dev The caller account is not authorized to perform an operation.
     */
    error OwnableUnauthorizedAccount(address account);

    /**
     * @dev The owner is not a valid owner account. (eg. `address(0)`)
     */
    error OwnableInvalidOwner(address owner);

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /**
     * @dev Initializes the contract setting the address provided by the deployer as the initial owner.
     */
    constructor(address initialOwner) {
        if (initialOwner == address(0)) {
            revert OwnableInvalidOwner(address(0));
        }
        _transferOwnership(initialOwner);
    }

    /**
     * @dev Throws if called by any account other than the owner.
     */
    modifier onlyOwner() {
        _checkOwner();
        _;
    }

    /**
     * @dev Returns the address of the current owner.
     */
    function owner() public view virtual returns (address) {
        return _owner;
    }

    /**
     * @dev Throws if the sender is not the owner.
     */
    function _checkOwner() internal view virtual {
        if (owner() != _msgSender()) {
            revert OwnableUnauthorizedAccount(_msgSender());
        }
    }

    /**
     * @dev Leaves the contract without owner. It will not be possible to call
     * `onlyOwner` functions. Can only be called by the current owner.
     *
     * NOTE: Renouncing ownership will leave the contract without an owner,
     * thereby disabling any functionality that is only available to the owner.
     */
    function renounceOwnership() public virtual onlyOwner {
        _transferOwnership(address(0));
    }

    /**
     * @dev Transfers ownership of the contract to a new account (`newOwner`).
     * Can only be called by the current owner.
     */
    function transferOwnership(address newOwner) public virtual onlyOwner {
        if (newOwner == address(0)) {
            revert OwnableInvalidOwner(address(0));
        }
        _transferOwnership(newOwner);
    }

    /**
     * @dev Transfers ownership of the contract to a new account (`newOwner`).
     * Internal function without access restriction.
     */
    function _transferOwnership(address newOwner) internal virtual {
        address oldOwner = _owner;
        _owner = newOwner;
        emit OwnershipTransferred(oldOwner, newOwner);
    }
}


// File @openzeppelin/contracts/access/Ownable2Step.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.1.0) (access/Ownable2Step.sol)

pragma solidity ^0.8.20;

/**
 * @dev Contract module which provides access control mechanism, where
 * there is an account (an owner) that can be granted exclusive access to
 * specific functions.
 *
 * This extension of the {Ownable} contract includes a two-step mechanism to transfer
 * ownership, where the new owner must call {acceptOwnership} in order to replace the
 * old one. This can help prevent common mistakes, such as transfers of ownership to
 * incorrect accounts, or to contracts that are unable to interact with the
 * permission system.
 *
 * The initial owner is specified at deployment time in the constructor for `Ownable`. This
 * can later be changed with {transferOwnership} and {acceptOwnership}.
 *
 * This module is used through inheritance. It will make available all functions
 * from parent (Ownable).
 */
abstract contract Ownable2Step is Ownable {
    address private _pendingOwner;

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);

    /**
     * @dev Returns the address of the pending owner.
     */
    function pendingOwner() public view virtual returns (address) {
        return _pendingOwner;
    }

    /**
     * @dev Starts the ownership transfer of the contract to a new account. Replaces the pending transfer if there is one.
     * Can only be called by the current owner.
     *
     * Setting `newOwner` to the zero address is allowed; this can be used to cancel an initiated ownership transfer.
     */
    function transferOwnership(address newOwner) public virtual override onlyOwner {
        _pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner(), newOwner);
    }

    /**
     * @dev Transfers ownership of the contract to a new account (`newOwner`) and deletes any pending owner.
     * Internal function without access restriction.
     */
    function _transferOwnership(address newOwner) internal virtual override {
        delete _pendingOwner;
        super._transferOwnership(newOwner);
    }

    /**
     * @dev The new owner accepts the ownership transfer.
     */
    function acceptOwnership() public virtual {
        address sender = _msgSender();
        if (pendingOwner() != sender) {
            revert OwnableUnauthorizedAccount(sender);
        }
        _transferOwnership(sender);
    }
}


// File @openzeppelin/contracts/utils/Pausable.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.3.0) (utils/Pausable.sol)

pragma solidity ^0.8.20;

/**
 * @dev Contract module which allows children to implement an emergency stop
 * mechanism that can be triggered by an authorized account.
 *
 * This module is used through inheritance. It will make available the
 * modifiers `whenNotPaused` and `whenPaused`, which can be applied to
 * the functions of your contract. Note that they will not be pausable by
 * simply including this module, only once the modifiers are put in place.
 */
abstract contract Pausable is Context {
    bool private _paused;

    /**
     * @dev Emitted when the pause is triggered by `account`.
     */
    event Paused(address account);

    /**
     * @dev Emitted when the pause is lifted by `account`.
     */
    event Unpaused(address account);

    /**
     * @dev The operation failed because the contract is paused.
     */
    error EnforcedPause();

    /**
     * @dev The operation failed because the contract is not paused.
     */
    error ExpectedPause();

    /**
     * @dev Modifier to make a function callable only when the contract is not paused.
     *
     * Requirements:
     *
     * - The contract must not be paused.
     */
    modifier whenNotPaused() {
        _requireNotPaused();
        _;
    }

    /**
     * @dev Modifier to make a function callable only when the contract is paused.
     *
     * Requirements:
     *
     * - The contract must be paused.
     */
    modifier whenPaused() {
        _requirePaused();
        _;
    }

    /**
     * @dev Returns true if the contract is paused, and false otherwise.
     */
    function paused() public view virtual returns (bool) {
        return _paused;
    }

    /**
     * @dev Throws if the contract is paused.
     */
    function _requireNotPaused() internal view virtual {
        if (paused()) {
            revert EnforcedPause();
        }
    }

    /**
     * @dev Throws if the contract is not paused.
     */
    function _requirePaused() internal view virtual {
        if (!paused()) {
            revert ExpectedPause();
        }
    }

    /**
     * @dev Triggers stopped state.
     *
     * Requirements:
     *
     * - The contract must not be paused.
     */
    function _pause() internal virtual whenNotPaused {
        _paused = true;
        emit Paused(_msgSender());
    }

    /**
     * @dev Returns to normal state.
     *
     * Requirements:
     *
     * - The contract must be paused.
     */
    function _unpause() internal virtual whenPaused {
        _paused = false;
        emit Unpaused(_msgSender());
    }
}


// File @openzeppelin/contracts/utils/StorageSlot.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.1.0) (utils/StorageSlot.sol)
// This file was procedurally generated from scripts/generate/templates/StorageSlot.js.

pragma solidity ^0.8.20;

/**
 * @dev Library for reading and writing primitive types to specific storage slots.
 *
 * Storage slots are often used to avoid storage conflict when dealing with upgradeable contracts.
 * This library helps with reading and writing to such slots without the need for inline assembly.
 *
 * The functions in this library return Slot structs that contain a `value` member that can be used to read or write.
 *
 * Example usage to set ERC-1967 implementation slot:
 * ```solidity
 * contract ERC1967 {
 *     // Define the slot. Alternatively, use the SlotDerivation library to derive the slot.
 *     bytes32 internal constant _IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
 *
 *     function _getImplementation() internal view returns (address) {
 *         return StorageSlot.getAddressSlot(_IMPLEMENTATION_SLOT).value;
 *     }
 *
 *     function _setImplementation(address newImplementation) internal {
 *         require(newImplementation.code.length > 0);
 *         StorageSlot.getAddressSlot(_IMPLEMENTATION_SLOT).value = newImplementation;
 *     }
 * }
 * ```
 *
 * TIP: Consider using this library along with {SlotDerivation}.
 */
library StorageSlot {
    struct AddressSlot {
        address value;
    }

    struct BooleanSlot {
        bool value;
    }

    struct Bytes32Slot {
        bytes32 value;
    }

    struct Uint256Slot {
        uint256 value;
    }

    struct Int256Slot {
        int256 value;
    }

    struct StringSlot {
        string value;
    }

    struct BytesSlot {
        bytes value;
    }

    /**
     * @dev Returns an `AddressSlot` with member `value` located at `slot`.
     */
    function getAddressSlot(bytes32 slot) internal pure returns (AddressSlot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns a `BooleanSlot` with member `value` located at `slot`.
     */
    function getBooleanSlot(bytes32 slot) internal pure returns (BooleanSlot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns a `Bytes32Slot` with member `value` located at `slot`.
     */
    function getBytes32Slot(bytes32 slot) internal pure returns (Bytes32Slot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns a `Uint256Slot` with member `value` located at `slot`.
     */
    function getUint256Slot(bytes32 slot) internal pure returns (Uint256Slot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns a `Int256Slot` with member `value` located at `slot`.
     */
    function getInt256Slot(bytes32 slot) internal pure returns (Int256Slot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns a `StringSlot` with member `value` located at `slot`.
     */
    function getStringSlot(bytes32 slot) internal pure returns (StringSlot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns an `StringSlot` representation of the string storage pointer `store`.
     */
    function getStringSlot(string storage store) internal pure returns (StringSlot storage r) {
        assembly ("memory-safe") {
            r.slot := store.slot
        }
    }

    /**
     * @dev Returns a `BytesSlot` with member `value` located at `slot`.
     */
    function getBytesSlot(bytes32 slot) internal pure returns (BytesSlot storage r) {
        assembly ("memory-safe") {
            r.slot := slot
        }
    }

    /**
     * @dev Returns an `BytesSlot` representation of the bytes storage pointer `store`.
     */
    function getBytesSlot(bytes storage store) internal pure returns (BytesSlot storage r) {
        assembly ("memory-safe") {
            r.slot := store.slot
        }
    }
}


// File @openzeppelin/contracts/utils/ReentrancyGuard.sol@v5.6.1

// Original license: SPDX_License_Identifier: MIT
// OpenZeppelin Contracts (last updated v5.5.0) (utils/ReentrancyGuard.sol)

pragma solidity ^0.8.20;

/**
 * @dev Contract module that helps prevent reentrant calls to a function.
 *
 * Inheriting from `ReentrancyGuard` will make the {nonReentrant} modifier
 * available, which can be applied to functions to make sure there are no nested
 * (reentrant) calls to them.
 *
 * Note that because there is a single `nonReentrant` guard, functions marked as
 * `nonReentrant` may not call one another. This can be worked around by making
 * those functions `private`, and then adding `external` `nonReentrant` entry
 * points to them.
 *
 * TIP: If EIP-1153 (transient storage) is available on the chain you're deploying at,
 * consider using {ReentrancyGuardTransient} instead.
 *
 * TIP: If you would like to learn more about reentrancy and alternative ways
 * to protect against it, check out our blog post
 * https://blog.openzeppelin.com/reentrancy-after-istanbul/[Reentrancy After Istanbul].
 *
 * IMPORTANT: Deprecated. This storage-based reentrancy guard will be removed and replaced
 * by the {ReentrancyGuardTransient} variant in v6.0.
 *
 * @custom:stateless
 */
abstract contract ReentrancyGuard {
    using StorageSlot for bytes32;

    // keccak256(abi.encode(uint256(keccak256("openzeppelin.storage.ReentrancyGuard")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant REENTRANCY_GUARD_STORAGE =
        0x9b779b17422d0df92223018b32b4d1fa46e071723d6817e2486d003becc55f00;

    // Booleans are more expensive than uint256 or any type that takes up a full
    // word because each write operation emits an extra SLOAD to first read the
    // slot's contents, replace the bits taken up by the boolean, and then write
    // back. This is the compiler's defense against contract upgrades and
    // pointer aliasing, and it cannot be disabled.

    // The values being non-zero value makes deployment a bit more expensive,
    // but in exchange the refund on every call to nonReentrant will be lower in
    // amount. Since refunds are capped to a percentage of the total
    // transaction's gas, it is best to keep them low in cases like this one, to
    // increase the likelihood of the full refund coming into effect.
    uint256 private constant NOT_ENTERED = 1;
    uint256 private constant ENTERED = 2;

    /**
     * @dev Unauthorized reentrant call.
     */
    error ReentrancyGuardReentrantCall();

    constructor() {
        _reentrancyGuardStorageSlot().getUint256Slot().value = NOT_ENTERED;
    }

    /**
     * @dev Prevents a contract from calling itself, directly or indirectly.
     * Calling a `nonReentrant` function from another `nonReentrant`
     * function is not supported. It is possible to prevent this from happening
     * by making the `nonReentrant` function external, and making it call a
     * `private` function that does the actual work.
     */
    modifier nonReentrant() {
        _nonReentrantBefore();
        _;
        _nonReentrantAfter();
    }

    /**
     * @dev A `view` only version of {nonReentrant}. Use to block view functions
     * from being called, preventing reading from inconsistent contract state.
     *
     * CAUTION: This is a "view" modifier and does not change the reentrancy
     * status. Use it only on view functions. For payable or non-payable functions,
     * use the standard {nonReentrant} modifier instead.
     */
    modifier nonReentrantView() {
        _nonReentrantBeforeView();
        _;
    }

    function _nonReentrantBeforeView() private view {
        if (_reentrancyGuardEntered()) {
            revert ReentrancyGuardReentrantCall();
        }
    }

    function _nonReentrantBefore() private {
        // On the first call to nonReentrant, _status will be NOT_ENTERED
        _nonReentrantBeforeView();

        // Any calls to nonReentrant after this point will fail
        _reentrancyGuardStorageSlot().getUint256Slot().value = ENTERED;
    }

    function _nonReentrantAfter() private {
        // By storing the original value once again, a refund is triggered (see
        // https://eips.ethereum.org/EIPS/eip-2200)
        _reentrancyGuardStorageSlot().getUint256Slot().value = NOT_ENTERED;
    }

    /**
     * @dev Returns true if the reentrancy guard is currently set to "entered", which indicates there is a
     * `nonReentrant` function in the call stack.
     */
    function _reentrancyGuardEntered() internal view returns (bool) {
        return _reentrancyGuardStorageSlot().getUint256Slot().value == ENTERED;
    }

    function _reentrancyGuardStorageSlot() internal pure virtual returns (bytes32) {
        return REENTRANCY_GUARD_STORAGE;
    }
}


// File contracts/BoltedCommissionCampaigns.sol

// Original license: SPDX_License_Identifier: MIT
pragma solidity 0.8.24;




/// @notice The slice of BoltedAudioValueRegistry this contract needs.
///         The registry stays the platform law (minting, pinning,
///         playback, WOTS patterns, fee schedule); this contract is a
///         separate router for commission campaigns and multi-copy
///         product-slot checkout. It never holds USDC or NFTs.
interface IBoltedRegistry {
    function listings(uint256 tokenId)
        external
        view
        returns (address seller, uint256 price, bool active);
    function fileTrack(uint256 tokenId) external view returns (uint256);
    function tracks(uint256 trackId)
        external
        view
        returns (
            address artist,
            uint8 mediaType,
            bytes32 contentHash,
            string memory description,
            string memory imageURI,
            string memory sampleURI,
            string memory mediaURI,
            uint256 price,
            bool exists
        );
    function quoteBuyPinned(uint256 tokenId)
        external
        view
        returns (
            address seller,
            uint256 sellerAmount,
            uint256 artistAmount,
            uint256 treasuryAmount,
            uint256 total
        );
    function buyPinnedViaCampaign(
        uint256 tokenId,
        address buyer,
        address affiliate,
        uint256 commissionAmount,
        uint256 maxTotal
    ) external;
}

/// @title BoltedCommissionCampaigns — Gumroad-style commission campaigns
///        and multi-copy product slots for Bolted Audio.
/// @notice Every seller can create a commission campaign for the music
///         NFTs they have for sale: affiliates promote the seller's
///         pinned copies and earn a seller-chosen commission on every
///         sale they drive. Sellers can also list MULTIPLE copies in
///         one product slot (same seller + track + price, shown as
///         "30x copies"); buyers choose how many copies to buy and the
///         whole quantity settles atomically in one transaction.
///
///         Attribution is deliberate and on-chain, not linkshare-only:
///         an affiliate PINS a campaign's product slot onto their own
///         profile/storefront (an on-chain pin record), the pinned
///         commission assets display on that profile badged with the
///         rate, and purchases from the affiliate's profile slot
///         attribute commission to that affiliate automatically.
///         Share links still exist, but they are only a door to the
///         affiliate's profile — attribution lives in the pin record
///         plus the sale events, never in link parameters. This is
///         enforced, not just documented: commission is ONLY paid via
///         buyViaAffiliateProfile / buySlotViaAffiliateProfile, which
///         require the affiliate's active profile pin. There is no
///         caller-named-affiliate path. buySlotCopies is the direct
///         no-affiliate slot checkout and pays no commission.
///         Affiliates set a personal minBps floor when joining; a
///         purchase reverts if the seller has since cut the campaign
///         rate below that floor, so nobody promotes at one rate and
///         settles at another. Every purchase carries a buyer-set
///         maxTotal guard on the whole checkout total (price + fees,
///         all copies); settlement reverts above it. No "0 = no
///         guard" mode.
///
///         Money rules (settled BAV schedule, unchanged):
///         - Buyer pays, PER COPY: listed price + send fee on top of
///           gas ($0.02 split $0.01 treasury / $0.01 artist, or $0.01
///           treasury-only when the seller is the artist). A 5-copy
///           slot purchase is 5 x (price + fee). There is no batch
///           discount on sales; the flat batch fee in the registry is
///           for person-to-person batch SENDS, not purchases.
///         - Commission comes OUT of the seller's proceeds, per copy:
///           commission = floor(price * bps / 10000), seller net =
///           price - commission. Never added on top for the buyer,
///           never taken from the artist/treasury fee cents.
///         - USDC split and POL gas are two separate lines, never
///           blended. Quote views return the exact USDC split before
///           signing; the interface shows gas estimated/held/actual/
///           remainder per action.
///         - This contract holds no funds and no NFTs. Settlement runs
///           through the registry's buyPinnedViaCampaign hook, which
///           only this contract (wired set-once as the registry's
///           commission router) may call. The buyer approves the
///           REGISTRY for the USDC total, exactly as in a plain
///           buyPinned. Each copy's anchored WOTS pattern is cleared
///           by the registry on transfer, as in any sale.
/// @dev Polygon (137). Only payment types: POL (gas) and native USDC on
///      Polygon (settled inside the registry). Campaigns are per
///      seller + track: they apply to any copy of that track the
///      seller has pinned, including every copy in a product slot.
contract BoltedCommissionCampaigns is Ownable2Step, Pausable, ReentrancyGuard {
    /// @notice Hard cap on commission rate: 50% of the listed price.
    ///         The registry enforces the same cap independently.
    uint256 public constant MAX_COMMISSION_BPS = 5_000;
    /// @notice Max copies in one slot checkout (matches registry batch).
    uint256 public constant MAX_SLOT_QUANTITY = 100;

    IBoltedRegistry public immutable registry;

    struct Campaign {
        address seller; // campaign creator; must be the listing seller
        uint256 trackId; // applies to this seller's pinned copies of it
        uint16 bps; // commission rate, basis points of listed price
        bool active;
        uint64 expiry; // 0 = no expiry; unix seconds otherwise
        uint256 sales; // copies sold through this campaign
        uint256 volume; // gross listed-price volume (USDC units)
        uint256 commissionPaid; // total commission paid (USDC units)
    }

    uint256 public nextCampaignId = 1; // 0 means "none / no campaign"
    mapping(uint256 => Campaign) public campaigns;
    mapping(uint256 => mapping(address => bool)) public isAffiliate;
    /// @notice Affiliate's personal rate floor (bps) per campaign, set
    ///         at join, changeable by the affiliate alone. A commission
    ///         purchase reverts while campaign bps < this floor.
    ///         0 = no floor. Cleared on leave.
    mapping(uint256 => mapping(address => uint16)) public affiliateMinBps;
    /// @notice Lifetime commission earned per affiliate wallet.
    mapping(address => uint256) public affiliateEarnings;
    /// @notice Commission earned per affiliate within one campaign.
    mapping(uint256 => mapping(address => uint256))
        public campaignAffiliateEarnings;

    /// @notice Affiliate profile pin: the affiliate has deliberately
    ///         pinned this campaign's product slot(s) onto their own
    ///         profile/storefront. Purchases through the pinned slot
    ///         attribute commission to the pinning affiliate.
    struct AffiliatePin {
        bool active;
        uint64 pinnedAt;
    }
    mapping(uint256 => mapping(address => AffiliatePin))
        public affiliatePins;

    // --- Custom errors --------------------------------------------------
    error ZeroAddress();
    error TrackNotFound(uint256 trackId);
    error CampaignNotFound(uint256 campaignId);
    error NotCampaignSeller(uint256 campaignId, address caller);
    error InvalidRate(uint256 bps);
    error InvalidExpiry(uint64 expiry);
    error CampaignInactive(uint256 campaignId);
    error CampaignExpired(uint256 campaignId);
    error SellerCannotAffiliate(uint256 campaignId);
    error AlreadyAffiliate(uint256 campaignId, address affiliate);
    error NotAffiliate(uint256 campaignId, address affiliate);
    error SelfReferral();
    error NotPinned(uint256 tokenId);
    error ListingMismatch(uint256 tokenId);
    error InvalidQuantity(uint256 quantity);
    error NotPinnedToProfile(uint256 campaignId, address affiliate);
    error AlreadyPinnedToProfile(uint256 campaignId, address affiliate);
    error RateBelowAffiliateMin(
        uint256 campaignId,
        uint16 campaignBps,
        uint16 affiliateMinBps
    );
    error TotalExceedsMax(uint256 total, uint256 maxTotal);

    // --- Events ---------------------------------------------------------
    event CampaignCreated(
        uint256 indexed campaignId,
        address indexed seller,
        uint256 indexed trackId,
        uint16 bps,
        uint64 expiry
    );
    event CampaignRateUpdated(
        uint256 indexed campaignId,
        uint16 oldBps,
        uint16 newBps
    );
    event CampaignActiveSet(uint256 indexed campaignId, bool active);
    event CampaignExpiryUpdated(uint256 indexed campaignId, uint64 expiry);
    event AffiliateJoined(
        uint256 indexed campaignId,
        address indexed affiliate,
        uint16 minBps
    );
    event AffiliateMinBpsUpdated(
        uint256 indexed campaignId,
        address indexed affiliate,
        uint16 minBps
    );
    event AffiliateLeft(
        uint256 indexed campaignId,
        address indexed affiliate
    );
    event AffiliatePinnedToProfile(
        uint256 indexed campaignId,
        address indexed affiliate,
        uint256 indexed trackId,
        address seller,
        uint16 bps
    );
    event AffiliateUnpinnedFromProfile(
        uint256 indexed campaignId,
        address indexed affiliate
    );
    /// @notice Exact commission split for ONE copy sold through a
    ///         campaign. price == commission + sellerNet;
    ///         total == price + artistAmount + treasuryAmount (the
    ///         buyer's USDC total for this copy, gas excluded).
    event CommissionBreakdown(
        uint256 indexed campaignId,
        uint256 indexed tokenId,
        address indexed affiliate,
        address buyer,
        address seller,
        uint256 price,
        uint256 commission,
        uint256 sellerNet,
        uint256 artistAmount,
        uint256 treasuryAmount,
        uint256 total
    );
    /// @notice One product-slot checkout: `quantity` copies of one
    ///         track from one seller at one unit price, settled
    ///         atomically. campaignId 0 = direct buySlotCopies checkout
    ///         (no affiliate, no commission).
    ///         totalPaid == priceTotal + artistFeeTotal +
    ///         treasuryFeeTotal; priceTotal == commissionTotal +
    ///         sellerNetTotal. Gas is separate, shown by the interface.
    event SlotPurchase(
        address indexed buyer,
        address indexed seller,
        uint256 indexed campaignId,
        address affiliate,
        uint256 trackId,
        uint256 quantity,
        uint256 unitPrice,
        uint256 priceTotal,
        uint256 commissionTotal,
        uint256 sellerNetTotal,
        uint256 artistFeeTotal,
        uint256 treasuryFeeTotal,
        uint256 totalPaid
    );

    constructor(address registry_) Ownable(msg.sender) {
        if (registry_ == address(0)) revert ZeroAddress();
        registry = IBoltedRegistry(registry_);
    }

    /// @notice Ownership can never be renounced (same rule as the
    ///         registry): renouncing while paused would brick campaigns
    ///         and slot checkout permanently. Transfer two-step instead.
    function renounceOwnership() public override onlyOwner {
        revert("renounce disabled");
    }

    // --- Admin ----------------------------------------------------------
    /// @notice Emergency stop for campaigns/slot checkout only. Plain
    ///         registry sales (buyPinned) are unaffected.
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // --- Campaign lifecycle (seller) ------------------------------------
    /// @notice Create a commission campaign for your pinned copies of a
    ///         track. Any seller may create one — artist or reseller.
    ///         Rate is seller-chosen, 1..5000 bps (0.01%..50%).
    ///         `expiry` 0 = no expiry. The campaign only ever applies
    ///         to listings where YOU are the seller of THIS track, so
    ///         creating one for a track you don't sell is harmless and
    ///         simply never settles.
    function createCampaign(
        uint256 trackId,
        uint16 bps,
        uint64 expiry
    ) external whenNotPaused returns (uint256 campaignId) {
        if (bps == 0 || bps > MAX_COMMISSION_BPS) revert InvalidRate(bps);
        if (expiry != 0 && expiry <= block.timestamp)
            revert InvalidExpiry(expiry);
        (, , , , , , , , bool exists) = registry.tracks(trackId);
        if (!exists) revert TrackNotFound(trackId);
        campaignId = nextCampaignId++;
        campaigns[campaignId] = Campaign({
            seller: msg.sender,
            trackId: trackId,
            bps: bps,
            active: true,
            expiry: expiry,
            sales: 0,
            volume: 0,
            commissionPaid: 0
        });
        emit CampaignCreated(campaignId, msg.sender, trackId, bps, expiry);
    }

    /// @notice Change the rate. Applies only going forward: sales that
    ///         already settled keep the rate they settled at (there is
    ///         no escrow to re-price).
    function updateCampaignRate(uint256 campaignId, uint16 bps) external {
        Campaign storage c = _campaign(campaignId);
        if (c.seller != msg.sender)
            revert NotCampaignSeller(campaignId, msg.sender);
        if (bps == 0 || bps > MAX_COMMISSION_BPS) revert InvalidRate(bps);
        emit CampaignRateUpdated(campaignId, c.bps, bps);
        c.bps = bps;
    }

    /// @notice Activate/deactivate. Deactivation stops future
    ///         commissions immediately; settled sales are final.
    function setCampaignActive(uint256 campaignId, bool active) external {
        Campaign storage c = _campaign(campaignId);
        if (c.seller != msg.sender)
            revert NotCampaignSeller(campaignId, msg.sender);
        c.active = active;
        emit CampaignActiveSet(campaignId, active);
    }

    function updateCampaignExpiry(uint256 campaignId, uint64 expiry) external {
        Campaign storage c = _campaign(campaignId);
        if (c.seller != msg.sender)
            revert NotCampaignSeller(campaignId, msg.sender);
        if (expiry != 0 && expiry <= block.timestamp)
            revert InvalidExpiry(expiry);
        c.expiry = expiry;
        emit CampaignExpiryUpdated(campaignId, expiry);
    }

    // --- Affiliates ------------------------------------------------------
    /// @notice Join a campaign as an affiliate. Your wallet is your
    ///         affiliate identity. `minBps` is your personal rate
    ///         floor (0..5000; 0 = no floor): commission purchases
    ///         revert while the campaign rate is below it, so a seller
    ///         rate cut cannot silently re-price your promotion. The
    ///         seller cannot affiliate their own campaign.
    function joinCampaign(uint256 campaignId, uint16 minBps)
        external
        whenNotPaused
    {
        Campaign storage c = _campaign(campaignId);
        _requireLive(campaignId, c);
        if (minBps > MAX_COMMISSION_BPS) revert InvalidRate(minBps);
        if (msg.sender == c.seller) revert SellerCannotAffiliate(campaignId);
        if (isAffiliate[campaignId][msg.sender])
            revert AlreadyAffiliate(campaignId, msg.sender);
        isAffiliate[campaignId][msg.sender] = true;
        affiliateMinBps[campaignId][msg.sender] = minBps;
        emit AffiliateJoined(campaignId, msg.sender, minBps);
    }

    /// @notice Change your own minBps floor for a campaign you have
    ///         joined. Only the affiliate themselves; takes effect on
    ///         the next purchase.
    function updateAffiliateMinBps(uint256 campaignId, uint16 minBps)
        external
    {
        if (!isAffiliate[campaignId][msg.sender])
            revert NotAffiliate(campaignId, msg.sender);
        if (minBps > MAX_COMMISSION_BPS) revert InvalidRate(minBps);
        affiliateMinBps[campaignId][msg.sender] = minBps;
        emit AffiliateMinBpsUpdated(campaignId, msg.sender, minBps);
    }

    function leaveCampaign(uint256 campaignId) external {
        if (!isAffiliate[campaignId][msg.sender])
            revert NotAffiliate(campaignId, msg.sender);
        isAffiliate[campaignId][msg.sender] = false;
        affiliateMinBps[campaignId][msg.sender] = 0;
        if (affiliatePins[campaignId][msg.sender].active) {
            affiliatePins[campaignId][msg.sender].active = false;
            emit AffiliateUnpinnedFromProfile(campaignId, msg.sender);
        }
        emit AffiliateLeft(campaignId, msg.sender);
    }

    /// @notice Pin a campaign's product slot(s) onto YOUR profile.
    ///         Deliberate, on-chain, and easier to track than link
    ///         parameters: the pinned commission assets display on
    ///         your storefront badged with the rate, and purchases
    ///         from your profile slot pay you automatically. You must
    ///         have joined the campaign first. Unpin anytime.
    function pinCampaignToProfile(uint256 campaignId) external whenNotPaused {
        Campaign storage c = _campaign(campaignId);
        _requireLive(campaignId, c);
        if (!isAffiliate[campaignId][msg.sender])
            revert NotAffiliate(campaignId, msg.sender);
        if (affiliatePins[campaignId][msg.sender].active)
            revert AlreadyPinnedToProfile(campaignId, msg.sender);
        affiliatePins[campaignId][msg.sender] = AffiliatePin({
            active: true,
            pinnedAt: uint64(block.timestamp)
        });
        emit AffiliatePinnedToProfile(
            campaignId,
            msg.sender,
            c.trackId,
            c.seller,
            c.bps
        );
    }

    /// @notice Remove a campaign slot from your profile. Later sales
    ///         through your profile earn you nothing (the pin record
    ///         is the attribution). Works even if the campaign has
    ///         since been deactivated or expired.
    function unpinCampaignFromProfile(uint256 campaignId) external {
        if (!affiliatePins[campaignId][msg.sender].active)
            revert NotPinnedToProfile(campaignId, msg.sender);
        affiliatePins[campaignId][msg.sender].active = false;
        emit AffiliateUnpinnedFromProfile(campaignId, msg.sender);
    }

    // --- Quotes (show the exact split before signing) -------------------
    /// @notice Exact split for ONE copy bought through an affiliate's
    ///         profile slot (reverts unless that affiliate has an
    ///         active profile pin and the rate meets their minBps).
    function quoteCampaignBuy(
        uint256 campaignId,
        uint256 tokenId,
        address affiliate
    )
        external
        view
        returns (
            uint256 price,
            uint256 commission,
            uint256 sellerNet,
            uint256 artistAmount,
            uint256 treasuryAmount,
            uint256 total
        )
    {
        Campaign storage c = _campaign(campaignId);
        _requireLive(campaignId, c);
        _requireAffiliate(campaignId, c, affiliate, address(0));
        _requireProfilePin(campaignId, affiliate);
        _requireMinBps(campaignId, c, affiliate);
        (address seller, uint256 unitPrice, , ) = _slotTerms(tokenId);
        if (seller != c.seller || registry.fileTrack(tokenId) != c.trackId)
            revert ListingMismatch(tokenId);
        (, , artistAmount, treasuryAmount, total) = registry.quoteBuyPinned(
            tokenId
        );
        price = unitPrice;
        commission = (price * c.bps) / 10_000;
        sellerNet = price - commission;
    }

    /// @notice Exact split for a whole product-slot checkout:
    ///         `tokenIds` are the copies (one seller + track + price —
    ///         the slot). campaignId 0 quotes the direct no-affiliate
    ///         checkout (pass affiliate = address(0)); a non-zero
    ///         campaignId quotes the affiliate-profile checkout and
    ///         requires that affiliate's active profile pin.
    ///         Fees apply PER COPY, exactly as in single buyPinned.
    function quoteSlotBuy(
        uint256 campaignId,
        uint256[] calldata tokenIds,
        address affiliate
    )
        external
        view
        returns (
            uint256 quantity,
            uint256 unitPrice,
            uint256 priceTotal,
            uint256 commissionTotal,
            uint256 sellerNetTotal,
            uint256 artistFeeTotal,
            uint256 treasuryFeeTotal,
            uint256 total
        )
    {
        SlotTerms memory t = _validateSlot(campaignId, tokenIds, affiliate, address(0));
        quantity = tokenIds.length;
        unitPrice = t.unitPrice;
        priceTotal = unitPrice * quantity;
        commissionTotal = t.commissionPerCopy * quantity;
        sellerNetTotal = priceTotal - commissionTotal;
        artistFeeTotal = t.artistPerCopy * quantity;
        treasuryFeeTotal = t.treasuryPerCopy * quantity;
        total = priceTotal + artistFeeTotal + treasuryFeeTotal;
    }

    // --- Purchases --------------------------------------------------------
    /// @notice Buy `tokenIds.length` copies from one product slot
    ///         (same seller + track + price) in ONE atomic transaction,
    ///         DIRECTLY — no campaign, no affiliate, no commission.
    ///         Partial slot depletion is normal: buy 5 of "30x copies"
    ///         and 25 remain pinned. If any copy is no longer pinned
    ///         at the slot terms, the whole checkout reverts and
    ///         nothing settles. `maxTotal` guards the whole checkout:
    ///         total buyer charge (all copies, price + fees) must be
    ///         <= maxTotal. Buyer approves the REGISTRY for the total
    ///         (see quoteSlotBuy with campaignId 0).
    function buySlotCopies(
        uint256[] calldata tokenIds,
        uint256 maxTotal
    ) external nonReentrant whenNotPaused {
        _buySlot(0, tokenIds, address(0), maxTotal);
    }

    /// @notice Buy ONE copy from an affiliate's profile slot. The
    ///         affiliate's on-chain pin record is the attribution —
    ///         no link parameters involved. Reverts if the affiliate
    ///         has not pinned this campaign (or has unpinned it), if
    ///         the campaign rate is below the affiliate's minBps, or
    ///         if the total buyer charge exceeds `maxTotal`. Buyer
    ///         approves the REGISTRY for `total` (see
    ///         quoteCampaignBuy); this contract holds nothing.
    function buyViaAffiliateProfile(
        uint256 campaignId,
        uint256 tokenId,
        address affiliate,
        uint256 maxTotal
    ) external nonReentrant whenNotPaused {
        uint256[] memory ids = new uint256[](1);
        ids[0] = tokenId;
        _buySlot(campaignId, ids, affiliate, maxTotal);
    }

    /// @notice Buy a quantity from an affiliate's profile slot,
    ///         atomically, commission per copy to the pinning
    ///         affiliate. This is the profile-storefront checkout.
    ///         `maxTotal` guards the WHOLE slot total (all copies).
    function buySlotViaAffiliateProfile(
        uint256 campaignId,
        uint256[] calldata tokenIds,
        address affiliate,
        uint256 maxTotal
    ) external nonReentrant whenNotPaused {
        _buySlot(campaignId, tokenIds, affiliate, maxTotal);
    }

    struct SlotTerms {
        address seller;
        uint256 trackId;
        uint256 unitPrice;
        uint256 commissionPerCopy;
        uint256 artistPerCopy;
        uint256 treasuryPerCopy;
    }

    function _buySlot(
        uint256 campaignId,
        uint256[] memory tokenIds,
        address affiliate,
        uint256 maxTotal
    ) internal {
        SlotTerms memory t = _validateSlot(
            campaignId,
            tokenIds,
            affiliate,
            msg.sender
        );
        uint256 quantity = tokenIds.length;
        uint256 priceTotal = t.unitPrice * quantity;
        uint256 commissionTotal = t.commissionPerCopy * quantity;
        uint256 perCopyTotal = t.unitPrice + t.artistPerCopy + t.treasuryPerCopy;
        uint256 total = perCopyTotal * quantity;
        if (total > maxTotal) revert TotalExceedsMax(total, maxTotal);

        // Effects before interactions (revert rolls everything back).
        if (campaignId != 0) {
            Campaign storage c = campaigns[campaignId];
            c.sales += quantity;
            c.volume += priceTotal;
            c.commissionPaid += commissionTotal;
            affiliateEarnings[affiliate] += commissionTotal;
            campaignAffiliateEarnings[campaignId][affiliate] += commissionTotal;
        }

        for (uint256 i = 0; i < quantity; i++) {
            // Per-copy maxTotal = exact per-copy total, so the
            // registry re-checks every leg against repricing too.
            registry.buyPinnedViaCampaign(
                tokenIds[i],
                msg.sender,
                campaignId == 0 ? address(0) : affiliate,
                t.commissionPerCopy,
                perCopyTotal
            );
            if (campaignId != 0) {
                emit CommissionBreakdown(
                    campaignId,
                    tokenIds[i],
                    affiliate,
                    msg.sender,
                    t.seller,
                    t.unitPrice,
                    t.commissionPerCopy,
                    t.unitPrice - t.commissionPerCopy,
                    t.artistPerCopy,
                    t.treasuryPerCopy,
                    t.unitPrice + t.artistPerCopy + t.treasuryPerCopy
                );
            }
        }

        emit SlotPurchase(
            msg.sender,
            t.seller,
            campaignId,
            campaignId == 0 ? address(0) : affiliate,
            t.trackId,
            quantity,
            t.unitPrice,
            priceTotal,
            commissionTotal,
            priceTotal - commissionTotal,
            t.artistPerCopy * quantity,
            t.treasuryPerCopy * quantity,
            priceTotal + (t.artistPerCopy + t.treasuryPerCopy) * quantity
        );
    }

    /// @dev Validate a slot checkout and derive per-copy terms. With
    ///      buyer == address(0) this is a quote (buyer-specific checks
    ///      skipped); otherwise self-referral and seller-buying are
    ///      enforced here, and again inside the registry.
    function _validateSlot(
        uint256 campaignId,
        uint256[] memory tokenIds,
        address affiliate,
        address buyer
    ) internal view returns (SlotTerms memory t) {
        uint256 quantity = tokenIds.length;
        if (quantity == 0 || quantity > MAX_SLOT_QUANTITY)
            revert InvalidQuantity(quantity);
        (t.seller, t.unitPrice, t.artistPerCopy, t.treasuryPerCopy) = _slotTerms(
            tokenIds[0]
        );
        t.trackId = registry.fileTrack(tokenIds[0]);
        for (uint256 i = 1; i < quantity; i++) {
            (address seller, uint256 price, , ) = _slotTerms(tokenIds[i]);
            if (
                seller != t.seller ||
                price != t.unitPrice ||
                registry.fileTrack(tokenIds[i]) != t.trackId
            ) revert ListingMismatch(tokenIds[i]);
        }
        if (buyer != address(0) && buyer == t.seller)
            revert ListingMismatch(tokenIds[0]);

        if (campaignId != 0) {
            Campaign storage c = _campaign(campaignId);
            _requireLive(campaignId, c);
            if (c.seller != t.seller || c.trackId != t.trackId)
                revert ListingMismatch(tokenIds[0]);
            _requireAffiliate(campaignId, c, affiliate, buyer);
            // Commission exists ONLY through an active profile pin.
            _requireProfilePin(campaignId, affiliate);
            _requireMinBps(campaignId, c, affiliate);
            // Per-copy commission, floored; rounding dust stays with
            // the seller. Same amount for every copy in the slot.
            t.commissionPerCopy = (t.unitPrice * c.bps) / 10_000;
        }
    }

    /// @dev Pinned listing terms for one token, or revert.
    function _slotTerms(
        uint256 tokenId
    )
        internal
        view
        returns (
            address seller,
            uint256 price,
            uint256 artistPerCopy,
            uint256 treasuryPerCopy
        )
    {
        bool active;
        (seller, price, active) = registry.listings(tokenId);
        if (!active) revert NotPinned(tokenId);
        (, , artistPerCopy, treasuryPerCopy, ) = registry.quoteBuyPinned(
            tokenId
        );
    }

    function _campaign(
        uint256 campaignId
    ) internal view returns (Campaign storage c) {
        c = campaigns[campaignId];
        if (c.seller == address(0)) revert CampaignNotFound(campaignId);
    }

    function _requireLive(uint256 campaignId, Campaign storage c) internal view {
        if (!c.active) revert CampaignInactive(campaignId);
        if (c.expiry != 0 && block.timestamp > c.expiry)
            revert CampaignExpired(campaignId);
    }

    function _requireAffiliate(
        uint256 campaignId,
        Campaign storage c,
        address affiliate,
        address buyer
    ) internal view {
        if (affiliate == address(0) || !isAffiliate[campaignId][affiliate])
            revert NotAffiliate(campaignId, affiliate);
        if (affiliate == c.seller) revert SellerCannotAffiliate(campaignId);
        if (buyer != address(0) && affiliate == buyer) revert SelfReferral();
    }

    function _requireProfilePin(uint256 campaignId, address affiliate)
        internal
        view
    {
        if (!affiliatePins[campaignId][affiliate].active)
            revert NotPinnedToProfile(campaignId, affiliate);
    }

    function _requireMinBps(
        uint256 campaignId,
        Campaign storage c,
        address affiliate
    ) internal view {
        uint16 minBps = affiliateMinBps[campaignId][affiliate];
        if (c.bps < minBps)
            revert RateBelowAffiliateMin(campaignId, c.bps, minBps);
    }
}
