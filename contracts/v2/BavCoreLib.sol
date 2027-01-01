// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";
import "./QuoteLib.sol";
import "./ValidationLib.sol";
import "./BavMoveLib.sol";

library BavCoreLib {
    event ProfileCreated(address indexed who);
    event TrackCreated(uint256 indexed trackId, address indexed artist, uint256 price,
        MediaType mediaType, bytes32 bindingHash, bool attested);
    event CoverChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldCoverHash, bytes32 newCoverHash, string newCoverURI);
    event Minted(address indexed minter, uint256 indexed trackId, uint256 firstTokenId, uint256 qty);
    event MintReceipt(address indexed minter, uint256 indexed trackId, uint256 qty,
        uint256 grossPaid, uint256 receivedBack, uint256 netCost, bytes32 quoteHash);
    /// Ruling 49A exact receipt: every leg is the amount ACTUALLY moved
    /// to that payee (self-legs are 0, artist-leg redirect to treasury
    /// counts as treasury, affiliate commission is its own leg);
    /// artist+seller+affiliate+treasury == total == payer balance delta.
    event FeeBreakdown(address indexed payer, bytes32 indexed action, uint256 artistAmt,
        uint256 sellerAmt, uint256 affiliateAmt, uint256 treasuryAmt, uint256 total);
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event SampleResult(address indexed who, uint256 indexed trackId, uint8 code, uint256 paid);
    event WotsRevoked(uint256 indexed tokenId, bytes32 oldPkHash);
    event SlotConsentSet(address indexed seller, uint256 indexed trackId, uint256 price, uint256 maxBps, uint256 qty, uint256 expiry);
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);
    /// Living-work history: genesis part index 0 at creation, then every
    /// addition. Replacement keeps old hash/duration in this log forever.
    event PartAdded(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 contentHash, MediaType mediaType,
        string mediaURI, uint256 durationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    /// Ruling 5B sample history: genesis (old=0) then every update.
    /// URI may stay the same content-addressed path; sampleHash binds
    /// the actual preview bytes, so history cannot bait-switch silently.
    event SampleChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldSampleHash, bytes32 newSampleHash, string newSampleURI,
        uint256 workVersion);
    /// Ruling 6B tracklist history, same shape as cover/sample.
    event TracklistChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldTracklistHash, bytes32 newTracklistHash,
        string newTracklistURI, uint256 workVersion);
    /// Ruling 7A: creator (never buyers/platform) pays added storage.
    event StoragePaid(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 storageBytes, uint256 amount,
        uint256 totalStorageBytes, uint256 totalStoragePaid);
    event PartReplaced(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator, bytes32 oldContentHash, bytes32 newContentHash,
        MediaType mediaType, string mediaURI, uint256 oldDurationMinutes,
        uint256 newDurationMinutes, uint256 totalMinutes,
        uint256 workVersion, uint256 price);
    error PausedErr(); error Frozen(); error Delisted(); error BadQty(); error BadPrice();
    error NotTokenOwner(); error NotPinned(); error MaxTotal(); error Allowance();
    error Balance(); error NotRouter(); error ZeroAddr(); error AnchorMismatch();
    error FirstId(); error PinBelowFloor(); error NoWotsSignature();
    error DuplicateWotsLine(); error RateLimited(); error BadAttestation();
    error TrackMissing(); error SelfTransfer(); error BadBps(); error SelfDealing();
    error SameCover(); error BadIntent(); error BadWotsLine();
    error DuplicateContent(); error NoSellerConsent(); error BadDuration(); error BadPart();
    error Timelock(); error SameSample(); error SameTracklist(); error BadStorage(); error BadContentHash();

    function _track(BavState storage S, uint256 id) internal view returns (BavTrack storage t) {
        t = S.tracks[id]; if (!t.exists) revert TrackMissing();
    }
    function _tradable(BavState storage S, uint256 trackId) internal view {
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
        if (S.tracks[trackId].delisted) revert Delisted();
    }
    function profile(BavState storage S, address who) public {
        if (!S.profiles[who]) { S.profiles[who] = true; emit ProfileCreated(who); }
    }
    function _preflight(IBavUsdc usdc, address payer, uint256 total) internal view {
        if (total == 0) return;
        if (usdc.allowance(payer, address(this)) < total) revert Allowance();
        if (usdc.balanceOf(payer) < total) revert Balance();
    }
    /// Ruling 49A: returns amount actually moved (0 for a self-leg).
    function _pay(IBavUsdc usdc, address payer, address to, uint256 amt)
        internal returns (uint256 moved) {
        if (amt == 0 || to == payer) return 0;
        require(usdc.transferFrom(payer, to, amt), "USDC");
        return amt;
    }
    /// Artist leg: payer==artist redirects to treasury (never waived).
    /// Returns (movedToArtist, movedToTreasury) for exact breakdown.
    function _payArtistLeg(IBavUsdc usdc, address treasury, address payer, address artist, uint256 amt)
        internal returns (uint256 toArtist, uint256 toTreasury) {
        if (payer == artist) toTreasury = _pay(usdc, payer, treasury, amt);
        else toArtist = _pay(usdc, payer, artist, amt);
    }
    function _breakdown(address payer, bytes32 action, uint256 a, uint256 s,
        uint256 aff, uint256 tr) internal {
        emit FeeBreakdown(payer, action, a, s, aff, tr, a + s + aff + tr);
    }

    function getTrack(BavState storage S, uint256 id)
        public view returns (address, uint256, bytes32, MediaType, string memory,
            string memory, string memory, bytes32, bool, bool, bool, bool) {
        BavTrack storage t = S.tracks[id];
        return (t.artist, t.price, t.contentHash, t.mediaType, t.mediaURI, t.sampleURI,
            t.coverURI, t.bindingHash, t.attested, BavMoveLib.isFrozen(S, id), t.delisted, t.exists);
    }
    function quoteMint(BavState storage S, address minter, uint256 trackId, uint256 qty,
        uint256 minBulk, uint256 maxBatch)
        public view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        BavTrack storage t = _track(S, trackId);
        if (minter == address(0)) revert ZeroAddr();
        if (qty != 1 && (qty < minBulk || qty > maxBatch)) revert BadQty();
        artistAmt = (minter == t.artist) ? 0 : t.price * qty;
        treasuryAmt = S.fees.mintFee * qty;
        total = artistAmt + treasuryAmt;
    }
    function quoteBuyPinned(BavState storage S, address buyer, uint256 tokenId)
        public view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        if (buyer == address(0)) revert ZeroAddr();
        if (buyer == p.seller) revert SelfTransfer();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        artistAmt = p.seller == t.artist ? 0 : S.fees.sendArtistFee;
        sellerAmt = p.price; treasuryAmt = S.fees.sendTreasuryFee;
        total = artistAmt + sellerAmt + treasuryAmt;
    }
    function verifyAttestation(BavState storage S, address attestor,
        BavCreate memory c, uint256 expiry, bytes calldata sig) public {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        bytes32 digest = keccak256(abi.encode(bh, c.price, c.durationMinutes,
            keccak256(bytes(c.sampleURI)), c.sampleHash,
            keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 21A rights attestation: attestor signs artist+content+rights
    /// hash+terms; one-time digest, expiry, chain+registry bound.
    function verifyRightsAttestation(BavState storage S, address attestor,
        bytes32 rightsHash, BavCreate memory c,
        uint256 expiry, bytes calldata sig) internal {
        if (attestor == address(0) || rightsHash == bytes32(0) || block.timestamp > expiry)
            revert BadAttestation();
        bytes32 digest = keccak256(abi.encode("BAV-RIGHTS-v2", msg.sender,
            c.contentHash, rightsHash, c.price, c.durationMinutes, c.mediaType,
            keccak256(bytes(c.mediaURI)), keccak256(bytes(c.sampleURI)),
            c.sampleHash, keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 12A: every living part attested like genesis. Digest
    /// binds creator/track/part slot (type(uint256).max = append)/
    /// content/type/URI/duration/storageBytes/chain/registry/expiry.
    function verifyPartAttestation(BavState storage S, address attestor,
        uint256 trackId, uint256 partIndex, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) public {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, contentHash, mediaURI, mediaType);
        bytes32 digest = keccak256(abi.encode("BAV-PART-ATTEST-v1", bh,
            trackId, partIndex, durationMinutes, storageBytes, explicit,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    /// Ruling 4C floor: $0.45 and one penny per current minute,
    /// whichever is higher. Creator may price above it, never below.
    function priceFloor(BavState storage S, uint256 trackId, uint256 minWorkPrice)
        public view returns (uint256) {
        uint256 byMinutes = S.totalMinutes[trackId] * 10_000;
        return byMinutes > minWorkPrice ? byMinutes : minWorkPrice;
    }
    function _requirePriceForMinutes(uint256 price, uint256 minutesTotal,
        uint256 minWorkPrice) internal pure {
        uint256 floor_ = minutesTotal * 10_000;
        if (floor_ < minWorkPrice) floor_ = minWorkPrice;
        if (price < floor_) revert BadPrice();
    }
    function createTrack(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet,
        uint256 minWorkPrice, uint256 maxPerDay, BavCreate memory c,
        bool attested) public returns (uint256 id) {
        if (attestorSet && !attested) revert BadAttestation();
        if (c.sampleHash == bytes32(0)) revert BadContentHash(); // fix 4
        if (c.durationMinutes < 45) revert BadDuration();
        _requirePriceForMinutes(c.price, c.durationMinutes, minWorkPrice);
        ValidationLib.requireTrackTruth(c.mediaType, c.contentHash, c.mediaURI,
            c.sampleURI, c.coverURI);
        if (S.trackByContent[c.contentHash] != 0) revert DuplicateContent();
        uint256 day = block.timestamp / 1 days;
        if (S.tracksCreatedDay[msg.sender] != day) {
            S.tracksCreatedDay[msg.sender] = day; S.tracksCreatedCount[msg.sender] = 0;
        }
        if (++S.tracksCreatedCount[msg.sender] > maxPerDay) revert RateLimited();
        profile(S, msg.sender);
        id = nextTrackId;
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        S.tracks[id] = BavTrack(msg.sender, c.price, c.contentHash, c.mediaType,
            c.mediaURI, c.sampleURI, c.coverURI, "", c.sampleHash, bh, attested,
            false, false, c.explicit, true);
        S.trackByContent[c.contentHash] = id;
        S.parts[id].push(BavPart(c.contentHash, c.mediaType, c.mediaURI,
            c.durationMinutes, 1, c.explicit));
        S.totalMinutes[id] = c.durationMinutes; S.workVersion[id] = 1;
        emit TrackCreated(id, msg.sender, c.price, c.mediaType, bh, attested);
        emit PartAdded(id, 0, msg.sender, c.contentHash, c.mediaType, c.mediaURI,
            c.durationMinutes, c.durationMinutes, 1, c.price);
        emit CoverChanged(id, msg.sender, bytes32(0),
            keccak256(bytes(c.coverURI)), c.coverURI);
        emit SampleChanged(id, msg.sender, bytes32(0), c.sampleHash, c.sampleURI, 1);
        if (c.explicit) { emit TrackExplicitSet(id, true);
            emit PartExplicitSet(id, 0, msg.sender); }
        BavMoveLib.payStorage(S, storageLedger, id, "GENESIS", c.storageBytes);
    }
    function _livingTrack(BavState storage S, uint256 trackId)
        internal view returns (BavTrack storage t) {
        t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner(); // creator only
        if (BavMoveLib.isFrozen(S, trackId)) revert Frozen();
    }
    function _applyLivingPrice(BavTrack storage t, uint256 trackId, uint256 newPrice) internal {
        if (newPrice != t.price) {
            emit TrackPriceChanged(trackId, t.price, newPrice);
            t.price = newPrice; // prospective only; existing owners pay nothing
        }
    }
    /// Residual 3/4: quote + escrow live once in BavMoveLib
    /// (MB-ceil/min-$0.01 parity with the ledger; escrowed, never
    /// instant-to-treasury, no free self-leg).
    /// Ruling 5B: creator updates the sample; public SampleChanged
    /// history (old/new hash + URI + version) makes bait-switch
    /// provable. Supersedes ruling 54 sample-lock. Existing owners
    /// and sample buyers keep access; hearSample state is untouched.
    function setSample(BavState storage S, address storageLedger,
        uint256 trackId, string calldata sampleURI, bytes32 sampleHash,
        uint256 storageBytes) public {
        BavTrack storage t = _livingTrack(S, trackId);
        ValidationLib.requireCiphertextURI(sampleURI);
        if (sampleHash == bytes32(0)) revert BadContentHash();
        if (sampleHash == t.sampleHash
            && keccak256(bytes(sampleURI)) == keccak256(bytes(t.sampleURI)))
            revert SameSample();
        bytes32 oldHash = t.sampleHash;
        uint256 version = ++S.workVersion[trackId];
        t.sampleURI = sampleURI; t.sampleHash = sampleHash;
        BavMoveLib.payStorage(S, storageLedger, trackId, "SAMPLE", storageBytes);
        emit SampleChanged(trackId, msg.sender, oldHash, sampleHash,
            sampleURI, version);
        emit WorkUpdated(trackId, msg.sender, "SAMPLE", version);
    }
    /// Ruling 6B: cover already updates with history (9A); tracklist
    /// gets the same treatment here.
    function setTracklist(BavState storage S, address storageLedger,
        uint256 trackId, string calldata tracklistURI,
        uint256 storageBytes) public {
        BavTrack storage t = _livingTrack(S, trackId);
        ValidationLib.requireTracklistURI(tracklistURI);
        bytes32 oldHash = keccak256(bytes(t.tracklistURI));
        bytes32 newHash = keccak256(bytes(tracklistURI));
        if (newHash == oldHash) revert SameTracklist();
        uint256 version = ++S.workVersion[trackId];
        t.tracklistURI = tracklistURI;
        BavMoveLib.payStorage(S, storageLedger, trackId, "TRACKLIST", storageBytes);
        emit TracklistChanged(trackId, msg.sender, oldHash, newHash,
            tracklistURI, version);
        emit WorkUpdated(trackId, msg.sender, "TRACKLIST", version);
    }
    /// Ruling 11A+C: explicit labels turn ON only, per part; any
    /// explicit part makes the whole work explicit. Label only (35B).
    event PartExplicitSet(uint256 indexed trackId, uint256 indexed partIndex,
        address indexed creator);
    /// Ruling 17A notify: one event every living update; indexers/app
    /// notify owners when workVersion moves. 20B: no complete/final
    /// state exists — a living work can always grow.
    event WorkUpdated(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 workVersion);
    function setPartExplicit(BavState storage S, uint256 trackId,
        uint256 partIndex) public {
        BavTrack storage t = _livingTrack(S, trackId);
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        S.parts[trackId][partIndex].explicit = true;
        t.explicit = true;
        emit PartExplicitSet(trackId, partIndex, msg.sender);
        emit WorkUpdated(trackId, msg.sender, "EXPLICIT", S.workVersion[trackId]);
    }
    event CreatorTransferProposed(uint256 indexed trackId,
        address indexed from, address indexed to);
    event CreatorTransferred(uint256 indexed trackId,
        address indexed from, address indexed to);
    event V1GenesisClaimed(uint256 indexed v1TrackId, uint256 indexed trackId,
        address indexed creator);
    function proposeCreatorTransfer(BavState storage S, uint256 trackId, address to) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (to == address(0) || to == t.artist) revert ZeroAddr();
        S.pendingCreator[trackId] = to;
        emit CreatorTransferProposed(trackId, msg.sender, to);
    }
    function acceptCreatorTransfer(BavState storage S, uint256 trackId) public {
        BavTrack storage t = _track(S, trackId);
        if (S.pendingCreator[trackId] != msg.sender) revert NotTokenOwner();
        address from = t.artist;
        t.artist = msg.sender;
        delete S.pendingCreator[trackId];
        profile(S, msg.sender);
        emit CreatorTransferred(trackId, from, msg.sender);
        emit WorkUpdated(trackId, msg.sender, "CREATOR_TRANSFER",
            S.workVersion[trackId]);
    }
    function cancelCreatorTransfer(BavState storage S, uint256 trackId) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        delete S.pendingCreator[trackId];
    }
    function recordV1Genesis(BavState storage S, uint256 v1TrackId, uint256 id) internal {
        if (v1TrackId == 0 || S.v1Genesis[v1TrackId] != 0) revert DuplicateContent();
        S.v1Genesis[v1TrackId] = id;
        emit V1GenesisClaimed(v1TrackId, id, msg.sender);
    }
    // Size split: registry views/bodies live here (DELEGATECALL).
    function getPart(BavState storage S, uint256 trackId, uint256 partIndex)
        public view returns (bytes32, MediaType, string memory, uint256, uint256, bool) {
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        BavPart storage part = S.parts[trackId][partIndex];
        return (part.contentHash, part.mediaType, part.mediaURI,
            part.durationMinutes, part.version, part.explicit);
    }
    function partsPage(BavState storage S, uint256 maxPage, uint256 trackId,
        uint256 cursor, uint256 limit) public view
        returns (bytes32[] memory hashes, uint8[] memory mediaTypes,
            string[] memory mediaURIs, uint256[] memory durations,
            uint256 nextCursor) {
        (uint256 start, uint256 n) = BavMoveLib.page(
            S.parts[trackId].length, cursor, limit, maxPage);
        hashes = new bytes32[](n); mediaTypes = new uint8[](n);
        mediaURIs = new string[](n); durations = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            BavPart storage part = S.parts[trackId][start + i];
            hashes[i] = part.contentHash; mediaTypes[i] = uint8(part.mediaType);
            mediaURIs[i] = part.mediaURI; durations[i] = part.durationMinutes;
        }
        nextCursor = start + n;
    }
    function quoteTransfer(BavState storage S, bool paused, address sender,
        uint256 trackId) public view returns (uint256, uint256, uint256) {
        BavTrack storage t = _track(S, trackId);
        if (sender == address(0)) revert ZeroAddr();
        if (paused || BavMoveLib.isFrozen(S, trackId) || (t.delisted && sender != t.artist)) return (0, 0, 0);
        return (S.fees.sendArtistFee, S.fees.sendTreasuryFee,
            S.fees.sendArtistFee + S.fees.sendTreasuryFee);
    }
    event TrackDelisted(uint256 indexed trackId, bool delisted);
    function delistTrack(BavState storage S, uint256 relistCooldown,
        uint256 trackId, bool delisted) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (delisted && !t.delisted) S.delistedAt[trackId] = block.timestamp;
        if (!delisted && t.delisted
            && block.timestamp < S.delistedAt[trackId] + relistCooldown) revert Timelock();
        t.delisted = delisted;
        emit TrackDelisted(trackId, delisted);
    }
    event TrackExplicitSet(uint256 indexed trackId, bool explicit);
    error ExplicitLocked();
    function recordSlotConsent(BavState storage S, uint256 minPinPrice,
        address seller, uint256 trackId, uint256 price, uint256 maxBps,
        uint256 qty, uint256 expiry) public {
        _track(S, trackId);
        if (maxBps > 5_000 || qty > type(uint32).max || price < minPinPrice) revert BadBps();
        S.slotConsent[keccak256(abi.encode(seller, trackId, price))] =
            BavSlotConsent(uint64(expiry), uint16(maxBps), uint32(qty));
        emit SlotConsentSet(seller, trackId, price, maxBps, qty, expiry);
    }
    function revokeSlotConsent(BavState storage S, uint256 trackId, uint256 price) public {
        delete S.slotConsent[keccak256(abi.encode(msg.sender, trackId, price))];
        emit SlotConsentSet(msg.sender, trackId, price, 0, 0, 0);
    }
    function setExplicit(BavState storage S, uint256 trackId, bool explicit) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (t.explicit && !explicit) revert ExplicitLocked();
        t.explicit = explicit;
        emit TrackExplicitSet(trackId, explicit);
    }
    function setPrice(BavState storage S, uint256 minWorkPrice,
        uint256 trackId, uint256 price) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        if (price < priceFloor(S, trackId, minWorkPrice)) revert BadPrice();
        emit TrackPriceChanged(trackId, t.price, price);
        t.price = price;
    }
    function claimV1Genesis(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c,
        bool attested) public returns (uint256 id) {
        if (v1TrackId == 0 || S.v1Genesis[v1TrackId] != 0) revert DuplicateContent();
        id = createTrack(S, storageLedger, nextTrackId, attestorSet, minWorkPrice,
            maxPerDay, c, attested);
        recordV1Genesis(S, v1TrackId, id);
    }
    event Unpinned(uint256 indexed tokenId);
    event TrackFrozen(uint256 indexed trackId, bool frozen, bytes32 reasonHash);
    event RemedyAppeal(uint256 indexed trackId, address indexed who, bytes32 appealHash);
    function sampleStatus(BavState storage S, address who, uint256 trackId)
        public view returns (uint8) {
        if (who == S.tracks[trackId].artist) return 1;
        return S.heard[who][trackId] ? 2 : 0;
    }
    function unpinFromSale(BavState storage S, uint256 tokenId) public {
        if (S.pins[tokenId].seller != msg.sender) revert NotTokenOwner();
        BavMoveLib.removePin(S, tokenId); emit Unpinned(tokenId);
    }
    uint256 internal constant MAX_FREEZE = 30 days; // fix 6 cap
    function freezeTrack(BavState storage S, uint256 trackId, bool f,
        bytes32 reasonHash) public {
        _track(S, trackId).frozen = f;
        S.frozenUntil[trackId] = f ? block.timestamp + MAX_FREEZE : 0;
        emit TrackFrozen(trackId, f, reasonHash);
    }
    function appealRemedy(BavState storage S, uint256 trackId, bytes32 appealHash) public {
        _track(S, trackId);
        emit RemedyAppeal(trackId, msg.sender, appealHash);
    }
    function entryKeyToken(BavState storage S, uint256 entryTrackId, address who)
        public view returns (uint256) {
        if (entryTrackId == 0) return 0;
        uint256[] storage a = S.anchoredAny[who];
        return a.length == 0 ? 0 : a[0];
    }
    function createRightsAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, bytes32 rightsHash, BavCreate memory c,
        uint256 expiry, bytes calldata sig) public returns (uint256 id) {
        verifyRightsAttestation(S, attestor, rightsHash, c, expiry, sig);
        id = createTrack(S, storageLedger, nextTrackId, true, minWorkPrice,
            maxPerDay, c, true);
        S.rightsHash[id] = rightsHash;
    }
    function claimV1GenesisAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, BavCreate memory c,
        uint256 expiry, bytes calldata sig) public returns (uint256 id) {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 bh = ValidationLib.bindingHash(msg.sender, c.contentHash,
            c.mediaURI, c.mediaType);
        bytes32 digest = keccak256(abi.encode("BAV-V1-GENESIS-v1", v1TrackId, bh,
            c.price, c.durationMinutes, keccak256(bytes(c.sampleURI)), c.sampleHash,
            keccak256(bytes(c.coverURI)), c.explicit, c.storageBytes,
            block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
        id = claimV1Genesis(S, storageLedger, nextTrackId, true, minWorkPrice,
            maxPerDay, v1TrackId, c, true);
    }
    function verifyMintQuote(BavState storage S, address registry,
        uint256 feeVersion, uint256 nextTokenId, uint256 minBulk,
        uint256 maxBatch, QuoteReceipt calldata q, bytes32 quoteHash) public view {
        if (q.minter != msg.sender) revert QuoteLib.QuoteMismatch();
        (uint256 a, uint256 tr, uint256 total) = quoteMint(S, msg.sender,
            q.trackId, q.qty, minBulk, maxBatch);
        QuoteReceipt memory fresh = QuoteReceipt(registry, block.chainid,
            msg.sender, q.trackId, q.qty, S.tracks[q.trackId].price, a, tr,
            total, feeVersion, nextTokenId, q.expiry);
        if (QuoteLib.verify(q, fresh, quoteHash) != quoteHash)
            revert QuoteLib.QuoteMismatch();
        if (q.qty != 1 && (q.qty < minBulk || q.qty > maxBatch)) revert BadQty();
    }
    function quoteMintReceipt(BavState storage S, address registry,
        uint256 feeVersion, uint256 nextTokenId, uint256 minBulk,
        uint256 maxBatch, address minter, uint256 trackId, uint256 qty,
        uint256 expiry) public view returns (QuoteReceipt memory q, bytes32) {
        (uint256 a, uint256 tr, uint256 total) = quoteMint(S, minter, trackId,
            qty, minBulk, maxBatch);
        q = QuoteReceipt(registry, block.chainid, minter, trackId, qty,
            S.tracks[trackId].price, a, tr, total, feeVersion, nextTokenId, expiry);
        return (q, QuoteLib.hashQuote(q));
    }
    function validateRouter(address router, address registry) internal view {
        if (router == address(0) || router.code.length == 0) revert ZeroAddr();
        try IRouterRegistry(router).registry() returns (address bound) {
            if (bound != registry) revert ZeroAddr();
        } catch { revert ZeroAddr(); }
    }
    event CommissionRouterSet(address indexed router);
    event RouterProposed(address indexed router, uint256 eta);
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event BindingAttestorProposed(address indexed attestor, uint256 eta);
    event EntryGateSet(uint256 indexed trackId, address indexed creator);
    error EntryGateSetAlready();
    function setCommissionRouter(BavState storage S, uint256 routerDelay,
        address registry, address router) public {
        validateRouter(router, registry);
        // Fix 2: instant first-set only inside the 7-day wiring window;
        // after it, even a first set is a public timelocked proposal.
        if (S.commissionRouter == address(0)
            && block.timestamp <= S.wiringDeadline) {
            S.commissionRouter = router; emit CommissionRouterSet(router); return;
        }
        S.pendingRouter = router; S.routerEta = block.timestamp + routerDelay;
        emit RouterProposed(router, S.routerEta);
    }
    function executeRouterRotation(BavState storage S, uint256 govWindow) public {
        if (S.pendingRouter == address(0) || block.timestamp < S.routerEta
            || block.timestamp > S.routerEta + govWindow) revert Timelock();
        S.commissionRouter = S.pendingRouter; S.pendingRouter = address(0);
        S.routerEta = 0; emit CommissionRouterSet(S.commissionRouter);
    }
    function proposeOwner(BavState storage S, uint256 govWindow, address next) public {
        if (next == address(0)) revert ZeroAddr();
        S.pendingOwner = next; S.pendingOwnerEta = block.timestamp + govWindow;
        emit OwnerProposed(next);
    }
    function acceptOwnership(BavState storage S) public {
        if (msg.sender != S.pendingOwner || block.timestamp > S.pendingOwnerEta)
            revert NotOwner();
        S.owner = msg.sender; S.pendingOwner = address(0); S.pendingOwnerEta = 0;
        emit OwnerAccepted(S.owner);
    }
    error NotOwner();
    function setBindingAttestor(BavState storage S, uint256 routerDelay, address a) public {
        if (a == address(0)) revert ZeroAddr();
        if (S.bindingAttestor == address(0)
            && block.timestamp <= S.wiringDeadline) { S.bindingAttestor = a; return; }
        S.pendingBindingAttestor = a;
        S.bindingAttestorEta = block.timestamp + routerDelay;
        emit BindingAttestorProposed(a, S.bindingAttestorEta);
    }
    function executeBindingAttestorRotation(BavState storage S, uint256 govWindow) public {
        // Proposal expires govWindow after eta (like router rotation):
        // a stale proposal must not be executable years later.
        if (S.pendingBindingAttestor == address(0) || S.bindingAttestorEta == 0
            || block.timestamp < S.bindingAttestorEta
            || block.timestamp > S.bindingAttestorEta + govWindow)
            revert Timelock();
        S.bindingAttestor = S.pendingBindingAttestor;
        S.pendingBindingAttestor = address(0); S.bindingAttestorEta = 0;
    }
    // Fix 6: every pending governance proposal is cancellable by owner.
    function cancelAttestorProposal(BavState storage S) public {
        S.pendingBindingAttestor = address(0); S.bindingAttestorEta = 0; }
    function setEntryGate(BavState storage S, uint256 trackId) public {
        if (S.entryTrackId != 0) revert EntryGateSetAlready();
        S.entryTrackId = trackId;
        emit EntryGateSet(trackId, _track(S, trackId).artist);
    }
}

/// EIP-170 (24,576B) to deploy. Same events/errors/helpers (selectors
/// and topics identical), DELEGATECALL with the same BavState.
