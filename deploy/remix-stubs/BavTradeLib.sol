// SPDX-License-Identifier: LicenseRef-Proprietary
pragma solidity 0.8.24;
import "./BavTypes.sol";
// REMIX COMPILE STUB ONLY - signatures/events/errors identical to deployed BavTradeLib.
// NEVER deploy this stub. Link the already-deployed BavTradeLib address in Remix.
library BavTradeLib {
    event ProfileCreated(address indexed who);
    event WorkUpdated(uint256 indexed trackId, address indexed creator, bytes32 indexed action, uint256 workVersion);
    event TrackCreated(uint256 indexed trackId, address indexed artist, uint256 price, MediaType mediaType, bytes32 bindingHash, bool attested);
    event CoverChanged(uint256 indexed trackId, address indexed creator, bytes32 oldCoverHash, bytes32 newCoverHash, string newCoverURI);
    event Minted(address indexed minter, uint256 indexed trackId, uint256 firstTokenId, uint256 qty);
    event MintReceipt(address indexed minter, uint256 indexed trackId, uint256 qty, uint256 grossPaid, uint256 receivedBack, uint256 netCost, bytes32 quoteHash);
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt, uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event SampleResult(address indexed who, uint256 indexed trackId, uint8 code, uint256 paid);
    event WotsRevoked(uint256 indexed tokenId, bytes32 oldPkHash);
    event SlotConsentSet(address indexed seller, uint256 indexed trackId, uint256 price, uint256 maxBps, uint256 qty, uint256 expiry);
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);
    event PartAdded(uint256 indexed trackId, uint256 indexed partIndex, address indexed creator, bytes32 contentHash, MediaType mediaType, string mediaURI, uint256 durationMinutes, uint256 totalMinutes, uint256 workVersion, uint256 price);
    event SampleChanged(uint256 indexed trackId, address indexed creator, bytes32 oldSampleHash, bytes32 newSampleHash, string newSampleURI, uint256 workVersion);
    event TracklistChanged(uint256 indexed trackId, address indexed creator, bytes32 oldTracklistHash, bytes32 newTracklistHash, string newTracklistURI, uint256 workVersion);
    event StoragePaid(uint256 indexed trackId, address indexed creator, bytes32 indexed action, uint256 storageBytes, uint256 amount, uint256 totalStorageBytes, uint256 totalStoragePaid);
    event PartReplaced(uint256 indexed trackId, uint256 indexed partIndex, address indexed creator, bytes32 oldContentHash, bytes32 newContentHash, MediaType mediaType, string mediaURI, uint256 oldDurationMinutes, uint256 newDurationMinutes, uint256 totalMinutes, uint256 workVersion, uint256 price);
    error PausedErr();
    error Frozen();
    error Delisted();
    error BadQty();
    error BadPrice();
    error NotTokenOwner();
    error NotPinned();
    error MaxTotal();
    error Allowance();
    error Balance();
    error NotRouter();
    error ZeroAddr();
    error AnchorMismatch();
    error FirstId();
    error PinBelowFloor();
    error NoWotsSignature();
    error DuplicateWotsLine();
    error RateLimited();
    error BadAttestation();
    error TrackMissing();
    error SelfTransfer();
    error BadBps();
    error SelfDealing();
    error SameCover();
    error BadIntent();
    error BadWotsLine();
    error DuplicateContent();
    error NoSellerConsent();
    error BadDuration();
    error BadPart();
    error Timelock();
    error SameSample();
    error SameTracklist();
    error BadStorage();
    error BadContentHash();
    function setSampleAttested(BavState storage S, address storageLedger, uint256 trackId, string calldata sampleURI, bytes32 sampleHash, uint256 storageBytes, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function setTracklistAttested(BavState storage S, address storageLedger, uint256 trackId, string calldata tracklistURI, uint256 storageBytes, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function createPlain(BavState storage S, address storageLedger, uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice, uint256 maxPerDay, uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes, bool explicit, uint256 storageBytes) public returns (uint256 id) { revert("stub"); }
    function createTrackAttested(BavState storage S, address storageLedger, uint256 nextTrackId, address attestor, uint256 minWorkPrice, uint256 maxPerDay, uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes, bool explicit, uint256 storageBytes, uint256 expiry, bytes calldata sig) public returns (uint256 id) { revert("stub"); }
    function createRights(BavState storage S, address storageLedger, uint256 nextTrackId, address attestor, uint256 minWorkPrice, uint256 maxPerDay, bytes32 rightsHash, uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes, bool explicit, uint256 storageBytes, uint256 expiry, bytes calldata sig) public returns (uint256 id) { revert("stub"); }
    function claimPlain(BavState storage S, address storageLedger, uint256 nextTrackId, uint256 minWorkPrice, uint256 maxPerDay, uint256 v1TrackId, uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes, bool explicit, uint256 storageBytes) public returns (uint256 id) { revert("stub"); }
    function claimAttested(BavState storage S, address storageLedger, uint256 nextTrackId, address attestor, uint256 minWorkPrice, uint256 maxPerDay, uint256 v1TrackId, uint256 price, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, string calldata sampleURI, bytes32 sampleHash, string calldata coverURI, uint256 durationMinutes, bool explicit, uint256 storageBytes, uint256 expiry, bytes calldata sig) public returns (uint256 id) { revert("stub"); }
    function addPartAttested(BavState storage S, address storageLedger, uint256 minWorkPrice, uint256 trackId, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit, uint256 expiry, bytes calldata sig) public returns (uint256) { revert("stub"); }
    function replacePartAttested(BavState storage S, address storageLedger, uint256 minWorkPrice, uint256 trackId, uint256 partIndex, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function addPart(BavState storage S, address storageLedger, uint256 minWorkPrice, uint256 trackId, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit) public returns (uint256 partIndex) { revert("stub"); }
    function replacePart(BavState storage S, address storageLedger, uint256 minWorkPrice, uint256 trackId, uint256 partIndex, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit) public { revert("stub"); }
    function setCover(BavState storage S, address storageLedger, uint256 trackId, string calldata coverURI, uint256 storageBytes) public { revert("stub"); }
    function setCoverAttested(BavState storage S, address storageLedger, uint256 trackId, string calldata coverURI, uint256 storageBytes, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function mint(BavState storage S, IBavUsdc usdc, address treasury, uint256 nextTokenId, uint256 minBulk, uint256 maxBatch, uint256 trackId, uint256 qty, uint256 expectedFirst, uint256 maxTotal, bytes32[] memory hashes, bytes32 quoteHash) public returns (uint256) { revert("stub"); }
    function hearSample(BavState storage S, IBavUsdc usdc, uint256 trackId) public returns (uint8) { revert("stub"); }
    function pinForSale(BavState storage S, IBavUsdc usdc, address treasury, uint256 minPinPrice, uint256 tokenId, uint256 price) public { revert("stub"); }
    function buyPinned(BavState storage S, IBavUsdc usdc, address treasury, uint256 tokenId, uint256 maxTotal, bytes32 anchor) public { revert("stub"); }
    function sendCopy(BavState storage S, IBavUsdc usdc, address treasury, bool paused, uint256 tokenId, address to, bytes32 anchor) public { revert("stub"); }
    function sendBatch(BavState storage S, IBavUsdc usdc, address treasury, bool paused, uint256 maxBatch, uint256[] calldata tokenIds, address to, bytes32[] memory anchors) public { revert("stub"); }
    function anchorBatch(BavState storage S, uint256 maxBatch, uint256[] calldata tokenIds, bytes32[] calldata pkHashes) public { revert("stub"); }
    function revokeAnchor(BavState storage S, uint256 tokenId) public { revert("stub"); }
    function slotIntentDigest(address registry, uint256 nonce, address buyer, address seller, uint256 trackId, uint256 qty, uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry) public view returns (bytes32) { revert("stub"); }
    function settle(BavState storage S, IBavUsdc usdc, address treasury, address router, bool paused, uint256 minPinPrice, uint256 maxBatch, address buyer, address seller, uint256 trackId, uint256 qty, uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry, bytes calldata buyerSig) public returns (uint256 total) { revert("stub"); }
}
