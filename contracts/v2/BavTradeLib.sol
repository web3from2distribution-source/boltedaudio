// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";
import "./ValidationLib.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";

library BavTradeLib {
    event ProfileCreated(address indexed who);
    event WorkUpdated(uint256 indexed trackId, address indexed creator,
        bytes32 indexed action, uint256 workVersion);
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
    function profile(BavState storage S, address who) internal {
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

    function quoteMint(BavState storage S, address minter, uint256 trackId, uint256 qty,
        uint256 minBulk, uint256 maxBatch)
        internal view returns (uint256 artistAmt, uint256 treasuryAmt, uint256 total) {
        BavTrack storage t = _track(S, trackId);
        if (minter == address(0)) revert ZeroAddr();
        if (qty != 1 && (qty < minBulk || qty > maxBatch)) revert BadQty();
        artistAmt = (minter == t.artist) ? 0 : t.price * qty;
        treasuryAmt = S.fees.mintFee * qty;
        total = artistAmt + treasuryAmt;
    }
    function quoteBuyPinned(BavState storage S, address buyer, uint256 tokenId)
        internal view returns (uint256 artistAmt, uint256 sellerAmt, uint256 treasuryAmt, uint256 total) {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        if (buyer == address(0)) revert ZeroAddr();
        if (buyer == p.seller) revert SelfTransfer();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        artistAmt = p.seller == t.artist ? 0 : S.fees.sendArtistFee;
        sellerAmt = p.price; treasuryAmt = S.fees.sendTreasuryFee;
        total = artistAmt + sellerAmt + treasuryAmt;
    }
    function _requirePriceForMinutes(uint256 price, uint256 minutesTotal,
        uint256 minWorkPrice) internal pure {
        uint256 floor_ = minutesTotal * 10_000;
        if (floor_ < minWorkPrice) floor_ = minWorkPrice;
        if (price < floor_) revert BadPrice();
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
    // quote/escrow: BavMoveLib.quoteStorage/payStorage (residuals 3/4).
    /// Ruling 12A extended to 5B/6B updates: sample/tracklist changes
    /// carry declared storageBytes (7A charge), so once an attestor is
    /// set they need the same verified-bytes attestation as parts —
    /// otherwise a creator declares 1 byte and pays ~nothing for a
    /// gigabyte sample. Digest binds creator/action/track/hash/URI/
    /// storageBytes/chain/registry/expiry; single-use.
    function verifyUpdateAttestation(BavState storage S, address attestor,
        bytes32 action, uint256 trackId, bytes32 contentHash,
        string calldata uri, uint256 storageBytes, uint256 expiry,
        bytes calldata sig) internal {
        if (attestor == address(0) || block.timestamp > expiry) revert BadAttestation();
        bytes32 digest = keccak256(abi.encode("BAV-UPDATE-ATTEST-v1", action,
            msg.sender, trackId, contentHash, keccak256(bytes(uri)),
            storageBytes, block.chainid, address(this), expiry));
        BavMoveLib.consumeAttestation(S, attestor, digest, sig);
    }
    function setSampleAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata sampleURI, bytes32 sampleHash,
        uint256 storageBytes, uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "SAMPLE", trackId,
            sampleHash, sampleURI, storageBytes, expiry, sig);
        BavCoreLib.setSample(S, storageLedger, trackId, sampleURI, sampleHash, storageBytes);
    }
    function setTracklistAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata tracklistURI, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "TRACKLIST", trackId,
            keccak256(bytes(tracklistURI)), tracklistURI, storageBytes, expiry, sig);
        BavCoreLib.setTracklist(S, storageLedger, trackId, tracklistURI, storageBytes);
    }
    /// Ruling 1A/3A/4C: append in creator order; existing owners gain
    /// the addition (same token/WOTS); newPrice prospective, floor-checked.
    // Scalar create wrappers: BavCreate is built inside Trade so the
    // registry dispatcher stays under EIP-170 (fix 3/4/5 parameters).
    function createPlain(BavState storage S, address storageLedger,
        uint256 nextTrackId, bool attestorSet, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) public returns (uint256 id) {
        id = BavCoreLib.createTrack(S, storageLedger, nextTrackId,
            attestorSet, minWorkPrice, maxPerDay,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            false);
    }
    function createTrackAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        BavCreate memory c = BavCreate(price, contentHash, mediaType,
            mediaURI, sampleURI, sampleHash, coverURI, durationMinutes,
            explicit, storageBytes);
        BavCoreLib.verifyAttestation(S, attestor, c, expiry, sig);
        id = BavCoreLib.createTrack(S, storageLedger, nextTrackId, true,
            minWorkPrice, maxPerDay, c, true);
    }
    function createRights(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, bytes32 rightsHash, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        id = BavCoreLib.createRightsAttested(S, storageLedger, nextTrackId,
            attestor, minWorkPrice, maxPerDay, rightsHash,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            expiry, sig);
    }
    function claimPlain(BavState storage S, address storageLedger,
        uint256 nextTrackId, uint256 minWorkPrice, uint256 maxPerDay,
        uint256 v1TrackId, uint256 price, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes) public returns (uint256 id) {
        id = BavCoreLib.claimV1Genesis(S, storageLedger, nextTrackId, false,
            minWorkPrice, maxPerDay, v1TrackId,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            false);
    }
    function claimAttested(BavState storage S, address storageLedger,
        uint256 nextTrackId, address attestor, uint256 minWorkPrice,
        uint256 maxPerDay, uint256 v1TrackId, uint256 price,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        string calldata sampleURI, bytes32 sampleHash,
        string calldata coverURI, uint256 durationMinutes, bool explicit,
        uint256 storageBytes, uint256 expiry, bytes calldata sig)
        public returns (uint256 id) {
        id = BavCoreLib.claimV1GenesisAttested(S, storageLedger, nextTrackId,
            attestor, minWorkPrice, maxPerDay, v1TrackId,
            BavCreate(price, contentHash, mediaType, mediaURI, sampleURI,
            sampleHash, coverURI, durationMinutes, explicit, storageBytes),
            expiry, sig);
    }
    function addPartAttested(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId, bytes32 contentHash,
        MediaType mediaType, string calldata mediaURI, uint256 durationMinutes,
        uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig)
        public returns (uint256) {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            type(uint256).max, contentHash, mediaType, mediaURI,
            durationMinutes, storageBytes, explicit, expiry, sig);
        return addPart(S, storageLedger, minWorkPrice, trackId, contentHash,
            mediaType, mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function replacePartAttested(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId, uint256 partIndex,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit,
        uint256 expiry, bytes calldata sig) public {
        BavCoreLib.verifyPartAttestation(S, S.bindingAttestor, trackId,
            partIndex, contentHash, mediaType, mediaURI, durationMinutes,
            storageBytes, explicit, expiry, sig);
        replacePart(S, storageLedger, minWorkPrice, trackId, partIndex,
            contentHash, mediaType, mediaURI, durationMinutes, newPrice, storageBytes, explicit);
    }
    function addPart(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId,
        bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice, uint256 storageBytes, bool explicit)
        public returns (uint256 partIndex) {
        BavTrack storage t = _livingTrack(S, trackId);
        if (durationMinutes == 0) revert BadDuration();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI,
            t.sampleURI, t.coverURI);
        if (S.trackByContent[contentHash] != 0) revert DuplicateContent();
        uint256 total = S.totalMinutes[trackId] + durationMinutes;
        _requirePriceForMinutes(newPrice, total, minWorkPrice);
        partIndex = S.parts[trackId].length;
        uint256 version = ++S.workVersion[trackId];
        S.parts[trackId].push(BavPart(contentHash, mediaType, mediaURI,
            durationMinutes, version, explicit));
        if (explicit) t.explicit = true; // fix 3: labeled at birth, on-only
        S.trackByContent[contentHash] = trackId;
        S.totalMinutes[trackId] = total;
        _applyLivingPrice(t, trackId, newPrice);
        BavMoveLib.payStorage(S, storageLedger, trackId, "ADD_PART", storageBytes);
        emit PartAdded(trackId, partIndex, msg.sender, contentHash, mediaType,
            mediaURI, durationMinutes, total, version, t.price);
        emit WorkUpdated(trackId, msg.sender, "ADD_PART", version);
    }
    /// Ruling 2B: creator replaces a part; owners hear the newest.
    /// No silent deletion: old hash stays claimed in trackByContent
    /// (cannot be re-registered anywhere) and in PartReplaced history;
    /// there is no delete/remove function. Total must stay >=45 min.
    function replacePart(BavState storage S, address storageLedger,
        uint256 minWorkPrice, uint256 trackId,
        uint256 partIndex, bytes32 contentHash, MediaType mediaType, string calldata mediaURI,
        uint256 durationMinutes, uint256 newPrice,
        uint256 storageBytes, bool explicit) public {
        BavTrack storage t = _livingTrack(S, trackId);
        if (partIndex >= S.parts[trackId].length) revert BadPart();
        if (durationMinutes == 0) revert BadDuration();
        ValidationLib.requireTrackTruth(mediaType, contentHash, mediaURI,
            t.sampleURI, t.coverURI);
        if (S.trackByContent[contentHash] != 0) revert DuplicateContent();
        BavPart storage part = S.parts[trackId][partIndex];
        uint256 total = S.totalMinutes[trackId] - part.durationMinutes + durationMinutes;
        if (total < 45) revert BadDuration();
        _requirePriceForMinutes(newPrice, total, minWorkPrice);
        bytes32 oldHash = part.contentHash;
        uint256 oldDuration = part.durationMinutes;
        uint256 version = ++S.workVersion[trackId];
        part.contentHash = contentHash; part.mediaType = mediaType;
        part.mediaURI = mediaURI; part.durationMinutes = durationMinutes;
        part.version = version;
        part.explicit = explicit; // new part labeled at birth (fix 3)
        if (explicit) t.explicit = true; // work label on-only, never off
        S.trackByContent[contentHash] = trackId; // oldHash mapping retained
        S.totalMinutes[trackId] = total;
        if (partIndex == 0) { // keep legacy getTrack/playback fields current
            t.contentHash = contentHash; t.mediaType = mediaType; t.mediaURI = mediaURI;
            t.bindingHash = ValidationLib.bindingHash(t.artist, contentHash, mediaURI, mediaType);
        }
        _applyLivingPrice(t, trackId, newPrice);
        BavMoveLib.payStorage(S, storageLedger, trackId, "REPLACE_PART", storageBytes);
        emit PartReplaced(trackId, partIndex, msg.sender, oldHash, contentHash,
            mediaType, mediaURI, oldDuration, durationMinutes, total, version, t.price);
        emit WorkUpdated(trackId, msg.sender, "REPLACE_PART", version);
    }
    function setCover(BavState storage S, address storageLedger,
        uint256 trackId, string calldata coverURI, uint256 storageBytes) public {
        BavTrack storage t = _track(S, trackId);
        if (t.artist != msg.sender) revert NotTokenOwner();
        ValidationLib.requireCoverURI(coverURI);
        bytes32 oldHash = keccak256(bytes(t.coverURI));
        if (keccak256(bytes(coverURI)) == oldHash) revert SameCover();
        t.coverURI = coverURI;
        BavMoveLib.payStorage(S, storageLedger, trackId, "COVER", storageBytes); // fix 5
        emit CoverChanged(trackId, msg.sender, oldHash, keccak256(bytes(coverURI)), coverURI);
    }
    function setCoverAttested(BavState storage S, address storageLedger,
        uint256 trackId, string calldata coverURI, uint256 storageBytes,
        uint256 expiry, bytes calldata sig) public {
        verifyUpdateAttestation(S, S.bindingAttestor, "COVER", trackId,
            keccak256(bytes(coverURI)), coverURI, storageBytes, expiry, sig);
        setCover(S, storageLedger, trackId, coverURI, storageBytes);
    }
    function mint(BavState storage S, IBavUsdc usdc, address treasury, uint256 nextTokenId,
        uint256 minBulk, uint256 maxBatch, uint256 trackId, uint256 qty,
        uint256 expectedFirst, uint256 maxTotal, bytes32[] memory hashes, bytes32 quoteHash)
        public returns (uint256) {
        BavTrack storage t = _track(S, trackId);
        _tradable(S, trackId);
        if (hashes.length != qty) revert AnchorMismatch();
        if (expectedFirst != nextTokenId) revert FirstId();
        (uint256 artistAmt, uint256 treasuryAmt, uint256 total) =
            quoteMint(S, msg.sender, trackId, qty, minBulk, maxBatch);
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, msg.sender, total);
        profile(S, msg.sender);
        uint256 first = nextTokenId;
        for (uint256 i = 0; i < qty; i++) {
            if (hashes[i] == bytes32(0)) revert NoWotsSignature();
            if (S.anchorUsedBy[hashes[i]] != 0 || S.tomb[hashes[i]]) revert DuplicateWotsLine();
            uint256 id = nextTokenId++;
            S.ownerOf[id] = msg.sender; S.tokenTrack[id] = trackId;
            S.tokenMintPrice[id] = t.price;
            S.wots[id] = hashes[i]; S.anchorUsedBy[hashes[i]] = id;
            S.keyState[id] = KeyState.Anchored; S.balanceOf[msg.sender]++;
            S.ownerIndex[id] = S.ownerTokens[msg.sender].length;
            S.ownerTokens[msg.sender].push(id);
            BavMoveLib._indexAnchored(S, msg.sender, id);
        }
        uint256 paidArtist = _pay(usdc, msg.sender, t.artist, artistAmt);
        uint256 paidTreasury = _pay(usdc, msg.sender, treasury, treasuryAmt);
        uint256 netCost = paidArtist + paidTreasury;
        emit Minted(msg.sender, trackId, first, qty);
        // 49A gross/back/net: gross = quoted total, receivedBack = self
        // legs that never left the payer, net = actual balance delta.
        emit MintReceipt(msg.sender, trackId, qty, total, total - netCost, netCost, quoteHash);
        _breakdown(msg.sender, "MINT", paidArtist, 0, 0, paidTreasury);
        return nextTokenId;
    }
    function hearSample(BavState storage S, IBavUsdc usdc, uint256 trackId) public returns (uint8) {
        BavTrack storage t = _track(S, trackId);
        _tradable(S, trackId);
        profile(S, msg.sender);
        if (msg.sender == t.artist) { emit SampleResult(msg.sender, trackId, 1, 0); return 1; }
        if (S.heard[msg.sender][trackId]) { emit SampleResult(msg.sender, trackId, 2, 0); return 2; }
        S.heard[msg.sender][trackId] = true;
        _preflight(usdc, msg.sender, S.fees.sampleFee);
        uint256 paid = _pay(usdc, msg.sender, t.artist, S.fees.sampleFee);
        emit SampleResult(msg.sender, trackId, 0, paid);
        _breakdown(msg.sender, "SAMPLE", paid, 0, 0, 0);
        return 0;
    }
    function pinForSale(BavState storage S, IBavUsdc usdc, address treasury,
        uint256 minPinPrice, uint256 tokenId, uint256 price) public {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
        if (price < minPinPrice) revert PinBelowFloor();
        _tradable(S, S.tokenTrack[tokenId]);
        _preflight(usdc, msg.sender, S.fees.pinFee);
        BavMoveLib.removePin(S, tokenId);
        S.pins[tokenId] = BavPin(msg.sender, price, true);
        BavMoveLib.addPin(S, tokenId);
        uint256 paid = _pay(usdc, msg.sender, treasury, S.fees.pinFee);
        emit Pinned(tokenId, msg.sender, price);
        _breakdown(msg.sender, "PIN", 0, 0, 0, paid);
    }
    function buyPinned(BavState storage S, IBavUsdc usdc, address treasury,
        uint256 tokenId, uint256 maxTotal, bytes32 anchor) public {
        BavPin storage p = S.pins[tokenId]; if (!p.active) revert NotPinned();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        _tradable(S, S.tokenTrack[tokenId]);
        (uint256 a, uint256 s, uint256 tr, uint256 total) =
            quoteBuyPinned(S, msg.sender, tokenId);
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, msg.sender, total);
        address seller = p.seller;
        BavMoveLib.removePin(S, tokenId);
        profile(S, msg.sender);
        BavMoveLib.move(S, tokenId, seller, msg.sender, false);
        if (anchor != bytes32(0)) BavMoveLib.anchor(S, tokenId, anchor);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        uint256 ps = _pay(usdc, msg.sender, seller, s);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "BUY_PINNED", pa, ps, 0, ptr);
    }
    function _sendQuote(BavState storage S, uint256 trackId, bool paused)
        internal view returns (uint256 a, uint256 tr, uint256 total, bool exitWaived) {
        // Owner pause/freeze waives for all; artist delist waives only
        // non-artist holders (artist cannot manufacture own waiver).
        BavTrack storage t = S.tracks[trackId];
        exitWaived = paused || BavMoveLib.isFrozen(S, trackId) || (t.delisted && msg.sender != t.artist);
        if (!exitWaived) { a = S.fees.sendArtistFee; tr = S.fees.sendTreasuryFee; total = a + tr; }
    }
    function sendCopy(BavState storage S, IBavUsdc usdc, address treasury, bool paused,
        uint256 tokenId, address to, bytes32 anchor) public {
        if (to == msg.sender) revert SelfTransfer();
        if (S.ownerOf[tokenId] != msg.sender || to == address(0)) revert NotTokenOwner();
        BavTrack storage t = S.tracks[S.tokenTrack[tokenId]];
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, S.tokenTrack[tokenId], paused);
        _preflight(usdc, msg.sender, total);
        if (anchor != bytes32(0)) BavMoveLib.requireProposable(S, tokenId, anchor);
        BavMoveLib.removePin(S, tokenId);
        profile(S, to);
        BavMoveLib.move(S, tokenId, msg.sender, to, exitWaived);
        if (anchor != bytes32(0)) BavMoveLib.propose(S, tokenId, to, anchor);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "SEND", pa, 0, 0, ptr);
    }
    function sendBatch(BavState storage S, IBavUsdc usdc, address treasury, bool paused,
        uint256 maxBatch, uint256[] calldata tokenIds, address to, bytes32[] memory anchors)
        public {
        if (tokenIds.length == 0 || tokenIds.length > maxBatch || to == address(0)) revert BadQty();
        if (to == msg.sender) revert SelfTransfer();
        BavMoveLib.requireUnique(tokenIds);
        uint256 trackId = S.tokenTrack[tokenIds[0]];
        BavTrack storage t = S.tracks[trackId];
        // Ruling 24B: batch send fee is FLAT — one send fee total for the
        // whole batch regardless of copy count (1 copy == 100 copies),
        // split artist/treasury exactly as a single sendCopy. NOT per
        // copy. (Mint/pin/sample/buyPinned/slot-settle fees are separate
        // actions and unchanged.) quoteTransfer returns this same total.
        (uint256 a, uint256 tr, uint256 total, bool exitWaived) = _sendQuote(S, trackId, paused);
        _preflight(usdc, msg.sender, total);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            if (S.ownerOf[tokenIds[i]] != msg.sender) revert NotTokenOwner();
            if (S.tokenTrack[tokenIds[i]] != trackId) revert BadQty();
            if (anchors.length != 0) {
                BavMoveLib.requireProposable(S, tokenIds[i], anchors[i]);
                for (uint256 j = 0; j < i; j++)
                    if (anchors[j] == anchors[i]) revert DuplicateWotsLine();
            }
            BavMoveLib.removePin(S, tokenIds[i]);
            BavMoveLib.move(S, tokenIds[i], msg.sender, to, exitWaived);
            if (anchors.length != 0) BavMoveLib.propose(S, tokenIds[i], to, anchors[i]);
        }
        profile(S, to);
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, msg.sender, t.artist, a);
        ptr += _pay(usdc, msg.sender, treasury, tr);
        _breakdown(msg.sender, "SEND_BATCH", pa, 0, 0, ptr);
    }
    function anchorBatch(BavState storage S, uint256 maxBatch,
        uint256[] calldata tokenIds, bytes32[] calldata pkHashes) public {
        if (tokenIds.length == 0 || tokenIds.length > maxBatch
            || tokenIds.length != pkHashes.length) revert BadQty();
        BavMoveLib.requireUnique(tokenIds);
        for (uint256 i = 0; i < tokenIds.length; i++) {
            if (S.ownerOf[tokenIds[i]] != msg.sender) revert NotTokenOwner();
            BavMoveLib.anchor(S, tokenIds[i], pkHashes[i]);
        }
    }
    function revokeAnchor(BavState storage S, uint256 tokenId) public {
        if (S.ownerOf[tokenId] != msg.sender) revert NotTokenOwner();
        bytes32 old = S.wots[tokenId];
        if (old == bytes32(0)) revert BadWotsLine();
        S.tomb[old] = true; // revoked line is dead forever
        delete S.anchorUsedBy[old]; S.wots[tokenId] = bytes32(0);
        BavMoveLib._unindexAnchored(S, msg.sender, tokenId);
        S.keyState[tokenId] = KeyState.Revoked;
        emit WotsRevoked(tokenId, old);
    }
    function slotIntentDigest(address registry, uint256 nonce, address buyer, address seller,
        uint256 trackId, uint256 qty, uint256 pricePerCopy, address affiliate,
        uint256 commissionBps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry)
        public view returns (bytes32) {
        // All fields fixed-width except the domain string: packed is unambiguous.
        return keccak256(abi.encodePacked("BAV-SLOT-INTENT-v2", registry, block.chainid,
            buyer, seller, trackId, qty, pricePerCopy, affiliate, commissionBps,
            maxTotal, keccak256(abi.encode(anchors)), nonce, expiry));
    }
    function settle(BavState storage S, IBavUsdc usdc, address treasury, address router,
        bool paused, uint256 minPinPrice, uint256 maxBatch,
        address buyer, address seller, uint256 trackId, uint256 qty,
        uint256 pricePerCopy, address affiliate, uint256 commissionBps, uint256 maxTotal,
        bytes32[] memory anchors, uint256 expiry, bytes calldata buyerSig)
        public returns (uint256 total) {
        if (msg.sender != router) revert NotRouter();
        if (expiry == 0 || block.timestamp > expiry) revert BadIntent();
        bytes32 digest = slotIntentDigest(address(this), S.slotIntentNonce[buyer], buyer, seller,
            trackId, qty, pricePerCopy, affiliate, commissionBps, maxTotal, anchors, expiry);
        if (BavMoveLib.recoverEth(digest, buyerSig) != buyer) revert BadIntent();
        S.slotIntentNonce[buyer]++; // one intent, one settlement; replay dies
        if (paused) revert PausedErr();
        BavTrack storage t = _track(S, trackId);
        _tradable(S, trackId);
        if (pricePerCopy < minPinPrice) revert PinBelowFloor();
        if (qty == 0 || qty > maxBatch) revert BadQty();
        if (buyer == address(0) || seller == address(0)) revert ZeroAddr();
        if (buyer == seller) revert SelfTransfer();
        if (commissionBps > 5_000) revert BadBps();
        { // Ruling 19A seller consent: router settles only consented slots.
          BavSlotConsent storage c = S.slotConsent[
              keccak256(abi.encode(seller, trackId, pricePerCopy))];
          if (c.qtyLeft < qty || commissionBps > c.maxBps
              || (c.expiry != 0 && block.timestamp > c.expiry))
              revert NoSellerConsent();
          c.qtyLeft -= uint32(qty);
        }
        if (commissionBps > 0 && (affiliate == address(0) || affiliate == seller
            || affiliate == buyer || affiliate == t.artist)) revert SelfDealing();
        uint256 artistAmt = seller == t.artist ? 0 : S.fees.sendArtistFee * qty;
        uint256 treasuryAmt = S.fees.sendTreasuryFee * qty;
        uint256 gross = pricePerCopy * qty;
        uint256 commission = (gross * commissionBps) / 10_000;
        uint256 sellerAmt = gross - commission;
        total = artistAmt + gross + treasuryAmt;
        if (total > maxTotal) revert MaxTotal();
        _preflight(usdc, buyer, total);
        bytes32 k = BavMoveLib.pinKey(seller, trackId, pricePerCopy);
        if (S.pinBucket[k].length < qty) revert NotPinned();
        profile(S, buyer);
        uint256[] memory ids = new uint256[](qty);
        for (uint256 i = 0; i < qty; i++) ids[i] = S.pinBucket[k][i];
        for (uint256 i = 0; i < qty; i++) {
            BavMoveLib.removePin(S, ids[i]);
            BavMoveLib.move(S, ids[i], seller, buyer, false);
            if (anchors.length != 0) BavMoveLib.anchor(S, ids[i], anchors[i]);
        }
        (uint256 pa, uint256 ptr) = _payArtistLeg(usdc, treasury, buyer, t.artist, artistAmt);
        uint256 ps = _pay(usdc, buyer, seller, sellerAmt);
        uint256 paff = commission > 0 ? _pay(usdc, buyer, affiliate, commission) : 0;
        ptr += _pay(usdc, buyer, treasury, treasuryAmt);
        _breakdown(buyer, "SLOT_BUY", pa, ps, paff, ptr);
    }
}
