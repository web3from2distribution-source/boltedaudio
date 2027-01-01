// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryStatePart1.sol";

abstract contract BavRegistryStatePart2 is BavRegistryStatePart1 {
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
}
