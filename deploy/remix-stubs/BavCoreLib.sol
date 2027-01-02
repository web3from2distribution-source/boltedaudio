// SPDX-License-Identifier: LicenseRef-Proprietary
pragma solidity 0.8.24;
import "./BavTypes.sol";
// REMIX COMPILE STUB ONLY - signatures/events/errors identical to deployed BavCoreLib.
// NEVER deploy this stub. Link the already-deployed BavCoreLib address in Remix.
library BavCoreLib {
    event ProfileCreated(address indexed who);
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
    event PartExplicitSet(uint256 indexed trackId, uint256 indexed partIndex, address indexed creator);
    event WorkUpdated(uint256 indexed trackId, address indexed creator, bytes32 indexed action, uint256 workVersion);
    event CreatorTransferProposed(uint256 indexed trackId, address indexed from, address indexed to);
    event CreatorTransferred(uint256 indexed trackId, address indexed from, address indexed to);
    event V1GenesisClaimed(uint256 indexed v1TrackId, uint256 indexed trackId, address indexed creator);
    event TrackDelisted(uint256 indexed trackId, bool delisted);
    event TrackExplicitSet(uint256 indexed trackId, bool explicit);
    error ExplicitLocked();
    event Unpinned(uint256 indexed tokenId);
    event TrackFrozen(uint256 indexed trackId, bool frozen, bytes32 reasonHash);
    event RemedyAppeal(uint256 indexed trackId, address indexed who, bytes32 appealHash);
    event CommissionRouterSet(address indexed router);
    event RouterProposed(address indexed router, uint256 eta);
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event BindingAttestorProposed(address indexed attestor, uint256 eta);
    event EntryGateSet(uint256 indexed trackId, address indexed creator);
    error EntryGateSetAlready();
    error NotOwner();
    function profile(BavState storage S, address who) public { revert("stub"); }
    function getTrack(BavState storage S, uint256 id) public view returns (address, uint256, bytes32, MediaType, string memory, string memory, string memory, bytes32, bool, bool, bool, bool) { revert("stub"); }
    function quoteMint(BavState storage S, address minter, uint256 trackId, uint256 qty, uint256 minBulk, uint256 maxBatch) public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) { revert("stub"); }
    function quoteBuyPinned(BavState storage S, address buyer, uint256 tokenId) public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) { revert("stub"); }
    function verifyAttestation(BavState storage S, address attestor, BavCreate memory c, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function verifyPartAttestation(BavState storage S, address attestor, uint256 trackId, uint256 partIndex, bytes32 contentHash, MediaType mediaType, string calldata mediaURI, uint256 durationMinutes, uint256 storageBytes, bool explicit, uint256 expiry, bytes calldata sig) public { revert("stub"); }
    function priceFloor(BavState storage S, uint256 trackId, uint256 minWorkPrice) public view returns (uint256) { revert("stub"); }
    function createTrack(BavState storage S, address storageLedger, uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice, uint256 maxPerDay, BavCreate memory c, bool attested) public returns (uint256 id) { revert("stub"); }
    function setSample(BavState storage S, address storageLedger, uint256 trackId, string calldata sampleURI, bytes32 sampleHash, uint256 storageBytes) public { revert("stub"); }
    function setTracklist(BavState storage S, address storageLedger, uint256 trackId, string calldata tracklistURI, uint256 storageBytes) public { revert("stub"); }
    function setPartExplicit(BavState storage S, uint256 trackId, uint256 partIndex) public { revert("stub"); }
    function proposeCreatorTransfer(BavState storage S, uint256 trackId, address to) public { revert("stub"); }
    function acceptCreatorTransfer(BavState storage S, uint256 trackId) public { revert("stub"); }
    function cancelCreatorTransfer(BavState storage S, uint256 trackId) public { revert("stub"); }
    function getPart(BavState storage S, uint256 trackId, uint256 partIndex) public view returns (bytes32, MediaType, string memory, uint256, uint256, bool) { revert("stub"); }
    function partsPage(BavState storage S, uint256 maxPage, uint256 trackId, uint256 cursor, uint256 limit) public view returns (bytes32[] memory hashes, uint8[] memory mediaTypes, string[] memory mediaURIs, uint256[] memory durations, uint256 nextCursor) { revert("stub"); }
    function quoteTransfer(BavState storage S, bool paused, address sender, uint256 trackId) public view returns (uint256, uint256, uint256) { revert("stub"); }
    function delistTrack(BavState storage S, uint256 relistCooldown, uint256 trackId, bool delisted) public { revert("stub"); }
    function recordSlotConsent(BavState storage S, uint256 minPinPrice, address seller, uint256 trackId, uint256 price, uint256 maxBps, uint256 qty, uint256 expiry) public { revert("stub"); }
    function revokeSlotConsent(BavState storage S, uint256 trackId, uint256 price) public { revert("stub"); }
    function setExplicit(BavState storage S, uint256 trackId, bool explicit) public { revert("stub"); }
    function setPrice(BavState storage S, uint256 minWorkPrice, uint256 trackId, uint256 price) public { revert("stub"); }
    function claimV1Genesis(BavState storage S, address storageLedger, uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice, uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c, bool attested) public returns (uint256 id) { revert("stub"); }
    function sampleStatus(BavState storage S, address who, uint256 trackId) public view returns (uint8) { revert("stub"); }
    function unpinFromSale(BavState storage S, uint256 tokenId) public { revert("stub"); }
    function freezeTrack(BavState storage S, uint256 trackId, bool f, bytes32 reasonHash) public { revert("stub"); }
    function appealRemedy(BavState storage S, uint256 trackId, bytes32 appealHash) public { revert("stub"); }
    function entryKeyToken(BavState storage S, uint256 entryTrackId, address who) public view returns (uint256) { revert("stub"); }
    function createRightsAttested(BavState storage S, address storageLedger, uint256 nextTrackId, address attestor, uint256 minWorkPrice, uint256 maxPerDay, bytes32 rightsHash, BavCreate memory c, uint256 expiry, bytes calldata sig) public returns (uint256 id) { revert("stub"); }
    function claimV1GenesisAttested(BavState storage S, address storageLedger, uint256 nextTrackId, address attestor, uint256 minWorkPrice, uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c, uint256 expiry, bytes calldata sig) public returns (uint256 id) { revert("stub"); }
    function verifyMintQuote(BavState storage S, address registry, uint256 feeVersion, uint256 nextTokenId, uint256 minBulk, uint256 maxBatch, QuoteReceipt calldata q, bytes32 quoteHash) public view { revert("stub"); }
    function quoteMintReceipt(BavState storage S, address registry, uint256 feeVersion, uint256 nextTokenId, uint256 minBulk, uint256 maxBatch, address minter, uint256 trackId, uint256 qty, uint256 expiry) public view returns (QuoteReceipt memory q, bytes32) { revert("stub"); }
    function setCommissionRouter(BavState storage S, uint256 routerDelay, address registry, address router) public { revert("stub"); }
    function executeRouterRotation(BavState storage S, uint256 govWindow) public { revert("stub"); }
    function proposeOwner(BavState storage S, uint256 govWindow, address next) public { revert("stub"); }
    function acceptOwnership(BavState storage S) public { revert("stub"); }
    function setBindingAttestor(BavState storage S, uint256 routerDelay, address a) public { revert("stub"); }
    function executeBindingAttestorRotation(BavState storage S, uint256 govWindow) public { revert("stub"); }
    function cancelAttestorProposal(BavState storage S) public { revert("stub"); }
    function setEntryGate(BavState storage S, uint256 trackId) public { revert("stub"); }
}
