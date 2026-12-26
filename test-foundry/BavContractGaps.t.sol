// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageAndIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface Vm2 {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
    function sign(uint256 pk, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 pk) external returns (address);
}

contract BavContractGapsTest {
    Vm2 vm = Vm2(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    BavStorageLedger ledger; BavProfileIdentity ident;
    address artist = address(0xA1); address fan = address(0xF1);
    address guest = address(0x61); address treasury = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 /* CREATOR: owner+treasury pinned, ctor arg ignored */;
    address affiliate = address(0xAF); uint256 track;
    uint256 constant SUPPLY = 400_000_000;

    function setUp() public {
        usdc = new MockUSDC2();
        reg = new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000);
        camp = new BoltedCommissionCampaignsV2(address(reg));
        vm.prank(treasury); reg.setCommissionRouter(address(camp));
        ledger = new BavStorageLedger(address(usdc), 20000, 90 days);
        ident = new BavProfileIdentity();
        address[4] memory who = [artist, fan, guest, affiliate];
        for (uint256 i = 0; i < 4; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max);
            vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570_000, bytes32(uint256(0x7A4C)), MediaType.MP4,
            "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc",
            "https://cdn.example/c.png");
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function bound(uint256 x, uint256 lo, uint256 hi) internal pure returns (uint256) {
        return lo + (x % (hi - lo + 1));
    }

    // ---- entry gate / masterkeys: holder, non-holder, creator, gift ----
    function testEntryGateMatrix() public {
        require(reg.entryStatus(artist) == 2 && !reg.canEnter(artist), "dormant is not a pass");
        vm.prank(fan); vm.expectRevert(); reg.setEntryGate(track);
        vm.prank(treasury); vm.expectRevert(); reg.setEntryGate(999);
        vm.prank(treasury); reg.setEntryGate(track);
        vm.prank(treasury); vm.expectRevert(); reg.setEntryGate(track); // set-once
        require(reg.entryCreator() == artist, "creator");
        require(reg.entryStatus(artist) == 1 && reg.canEnter(artist), "creator sole bypass");
        require(reg.entryStatus(address(0x99)) == 3 && !reg.canEnter(address(0x99)), "no profile denied");
        vm.prank(fan); reg.registerProfile();
        require(reg.entryStatus(fan) == 4 && !reg.canEnter(fan), "non-holder denied");
        // masterkey deck: artist bulk-mints 10 at $0.10 total gross=net
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 7000));
        require(b - usdc.balanceOf(artist) == 100_000, "deck $0.10");
        require(reg.entryStatus(artist) == 1, "creator still bypass");
        // gift one key: anchor cleared, recipient cannot enter until re-anchor
        vm.prank(artist); reg.sendCopy(1, fan);
        require(reg.entryStatus(fan) == 5 && !reg.canEnter(fan), "gifted, no anchor yet");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(7101)));
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan) && reg.hasEntryKey(fan), "holder enters");
        require(reg.entryKeyToken(fan) == 1 && reg.canPlay(1, fan), "key token plays");
        // sender invites again only by sending/minting another copy
        vm.prank(fan); reg.revokeAnchor(1);
        require(reg.entryStatus(fan) == 5 && !reg.canEnter(fan), "revoked line closes gate");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(7102)));
        // paused: holder blocked, creator bypass stands, exit send still works
        vm.prank(treasury); reg.setPaused(true, bytes32(uint256(1)));
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan), "paused never revokes paid entry key");
        require(reg.entryStatus(artist) == 1 && reg.canEnter(artist), "paused creator bypass");
        vm.prank(fan); reg.sendCopy(1, guest);
        vm.prank(treasury); reg.setPaused(false, bytes32(0));
        require(reg.entryStatus(guest) == 5, "exit-gifted guest needs anchor");
        vm.prank(guest); reg.anchorTokenWots(1, bytes32(uint256(7103)));
        require(reg.canEnter(guest), "guest holder enters");
        // frozen entry track: holder denied, creator bypass, exit allowed
        vm.prank(treasury); reg.freezeTrack(track, true, bytes32(uint256(2)));
        require(reg.entryStatus(guest) == 0 && reg.canEnter(guest), "frozen never revokes paid entry key");
        require(reg.canEnter(artist), "frozen creator bypass");
        vm.prank(guest); reg.sendCopy(1, fan);
        vm.prank(treasury); reg.freezeTrack(track, false, bytes32(0));
    }

    // ---- track-4 shape proof: MP4 $0.57 mint -> play -> sample -> pin/buy -> gift ----
    function testTrack4MintPlaybackProof() public {
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(4001)));
        require(b - usdc.balanceOf(artist) == 10_000, "creator $0.01 gross=net");
        require(reg.canPlay(1, artist) && reg.canPlayReason(1, artist) == 0, "creator plays MP4");
        require(reg.canPlayReason(1, address(0x99)) == 2, "fan no profile reason");
        vm.prank(fan); require(reg.hearSample(track) == 0, "sample paid first");
        require(usdc.balanceOf(artist) == b - 10_000 + 10_000, "sample $0.01 to artist");
        vm.prank(fan); require(reg.hearSample(track) == 2, "sample repeat code");
        b = usdc.balanceOf(fan);
        vm.prank(fan); reg.mintCopy(track, 2, 580_000, bytes32(uint256(4002)));
        require(b - usdc.balanceOf(fan) == 580_000, "fan $0.58");
        require(reg.canPlay(2, fan), "fan plays");
        // pin + anchored buy: exact token, no prediction race
        vm.prank(artist); reg.pinForSale(1, 570_000);
        b = usdc.balanceOf(guest);
        vm.prank(guest); reg.buyPinnedAndAnchor(1, 590_000, bytes32(uint256(4003)));
        require(b - usdc.balanceOf(guest) == 590_000, "ruling1 buy 0.57+0.02 split 50/50 seller=artist");
        require(reg.canPlay(1, guest), "buyer plays immediately");
        vm.prank(guest); reg.sendCopy(1, fan);
        require(reg.canPlayReason(1, fan) == 4, "gift clears anchor");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(4004)));
        require(reg.canPlay(1, fan), "gifted re-anchored plays");
    }

    // ---- WOTS anchor race / duplicate line / revoke frees ----
    function testWotsRaceAndDuplicate() public {
        // fan predicts token 1; artist front-runs; fan's expected-id mint reverts,
        // fan pattern is NOT bound to the wrong token and remains usable
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(8001)));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track, 1, 580_000, bytes32(uint256(8002)));
        require(reg.anchorUsedBy(bytes32(uint256(8002))) == 0, "pattern unbound after race");
        vm.prank(fan); reg.mintCopy(track, 2, 580_000, bytes32(uint256(8002)));
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track, 3, 580_000, bytes32(uint256(8002)));
        vm.prank(fan); reg.revokeAnchor(2);
        vm.prank(guest); reg.mintCopy(track, 3, 580_000, bytes32(uint256(8002))); // freed line reusable
        require(reg.canPlay(3, guest), "reused freed line plays");
    }

    // ---- frozen / delisted / remedy / exit rights ----
    function testFrozenDelistedExit() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 9000));
        vm.prank(artist); reg.pinForSale(1, 570_000);
        vm.prank(treasury); vm.expectRevert(); reg.freezeTrack(999, true, bytes32(0));
        vm.prank(fan); vm.expectRevert(); reg.appealRemedy(999, bytes32(uint256(1)));
        vm.prank(treasury); reg.freezeTrack(track, true, bytes32(uint256(3)));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track, 11, 580_000, bytes32(uint256(9101)));
        vm.prank(fan); vm.expectRevert(); reg.hearSample(track);
        vm.prank(artist); vm.expectRevert(); reg.pinForSale(2, 570_000);
        vm.prank(fan); vm.expectRevert(); reg.buyPinned(1, 580_000);
        require(reg.canPlayReason(2, artist) == 0, "frozen stops commerce, paid playback preserved");
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); reg.unpinFromSale(1);
        vm.prank(artist); reg.sendCopy(1, fan); // exit, fee waived
        require(usdc.balanceOf(artist) == b, "frozen exit waived");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(9102))); // recovery right
        vm.prank(fan); reg.appealRemedy(track, bytes32(uint256(4)));
        vm.prank(treasury); reg.freezeTrack(track, false, bytes32(0));
        vm.prank(artist); reg.delistTrack(track, true);
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track, 11, 580_000, bytes32(uint256(9103)));
        require(reg.canPlayReason(1, fan) == 0, "delisted stops commerce, paid playback preserved");
        b = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendCopy(1, guest);
        require(usdc.balanceOf(fan) == b, "delisted exit waived");
    }

    // ---- self / duplicate / quote guards ----
    function testSelfDuplicateQuoteGuards() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 10000));
        vm.prank(artist); vm.expectRevert(); reg.sendCopy(1, artist);
        vm.prank(artist); reg.pinForSale(1, 570_000);
        vm.prank(artist); vm.expectRevert(); reg.buyPinned(1, 580_000); // self-buy
        uint256[] memory dup = new uint256[](2); dup[0] = 2; dup[1] = 2;
        vm.prank(artist); vm.expectRevert(); reg.sendBatch(dup, fan);
        vm.prank(artist); vm.expectRevert(); reg.anchorBatch(dup, hashes(2, 10100));
        vm.expectRevert(); reg.quoteMint(fan, track, 0);
        vm.expectRevert(); reg.quoteMint(fan, track, 9);
        vm.expectRevert(); reg.quoteMint(fan, track, 10001);
        vm.expectRevert(); reg.quoteTransfer(fan, 999);
        vm.expectRevert(); reg.quoteMint(address(0), track, 1);
        vm.prank(fan); vm.expectRevert(); reg.setPrice(999, 1);
        vm.prank(fan); vm.expectRevert(); reg.delistTrack(999, true);
    }

    // ---- campaigns full settle splits + guards ----
    function testCampaignSettleSplits() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 11000));
        for (uint256 i = 1; i <= 3; i++) { vm.prank(artist); reg.pinForSale(i, 570_000); }
        vm.prank(artist); uint256 id = camp.createCampaign(track, 570_000, 1000, 0);
        vm.prank(artist); vm.expectRevert(); camp.joinCampaign(id, 500); // self-affiliate
        vm.prank(affiliate); camp.joinCampaign(id, 500);
        vm.prank(affiliate); camp.pinSlot(id);
        vm.prank(artist); camp.setRate(id, 499); vm.prank(fan); vm.expectRevert(); camp.buySlotViaAffiliateProfile(id, affiliate, 1, 2_000_000); vm.prank(artist); camp.setRate(id, 1000); // setRate has no floor check; below-floor rate reverts at buy, then restore
        uint256 bFan = usdc.balanceOf(fan); uint256 bAff = usdc.balanceOf(affiliate);
        uint256 bArt = usdc.balanceOf(artist); uint256 bTr = usdc.balanceOf(treasury);
        vm.prank(fan); uint256 total = camp.buySlotViaAffiliateProfile(id, affiliate, 2, 2_000_000);
        // gross 1_140_000, commission 10% = 114_000, seller 1_026_000, treasury 20_000, artist fee 0 (seller=artist)
        require(total == 1_160_000, "slot total");
        require(bFan - usdc.balanceOf(fan) == 1_160_000, "buyer paid total");
        require(usdc.balanceOf(affiliate) - bAff == 114_000, "commission exact");
        require(usdc.balanceOf(artist) - bArt == 1_036_000 /* seller 1_026_000 + flat $0.01 artist leg */, "seller exact");
        require(usdc.balanceOf(treasury) - bTr == 10_000, "treasury flat $0.01/tx exact");
        require(reg.ownerOf(1) == fan && reg.ownerOf(2) == fan, "copies moved");
        require(reg.canPlayReason(1, fan) == 4, "slot copy needs anchor");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(11101)));
        require(reg.canPlay(1, fan), "slot copy plays after anchor");
        vm.prank(guest); camp.buySlotDirect(id, 1, 590_000);
        require(reg.ownerOf(3) == guest, "direct slot moved");
        vm.expectRevert(); camp.deactivateCampaign(999);
        vm.expectRevert(); camp.setRate(999, 100);
        vm.prank(fan); vm.expectRevert(); camp.joinCampaign(999, 100);
        // settle guards via router identity
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(fan, artist, track, 1, 570_000, affiliate, 5001, 2_000_000);
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(artist, artist, track, 1, 570_000, affiliate, 1000, 2_000_000);
    }

    // ---- storage refund / attestation truth ----
    function testStorageGuards() public {
        bytes32 ch = bytes32(uint256(4242));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.prank(fan); vm.expectRevert(); ledger.prepay(ch, 1000, 1); // stranger top-up
        vm.prank(artist); vm.expectRevert(); ledger.prepay(ch, 2000, 1); // size mismatch
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); ledger.refundUnused(ch);
        require(usdc.balanceOf(artist) - b == 1000, "pre-commit refund exact");
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.prank(treasury); ledger.setAttestor(address(this));
        vm.expectRevert(); ledger.markCommitted(ch, bytes32(0), 1000);
        vm.expectRevert(); ledger.markCommitted(ch, bytes32(uint256(5)), 999);
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        vm.expectRevert(); ledger.attestStored(ch, 1000, bytes32(uint256(6)), block.timestamp);
        vm.expectRevert(); ledger.attestStored(ch, 1000, bytes32(uint256(5)), block.timestamp + 1);
        require(ledger.attestStored(ch, 1000, bytes32(uint256(5)), block.timestamp), "attest ok");
        require(!ledger.sweepAllowed(ch), "never delete");
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch);
    }

    // ---- attested create: bound fields + single use ----
    function testAttestedBindingSingleUse() public {
        uint256 pk = 0xA77E57;
        vm.prank(treasury); reg.setBindingAttestor(vm.addr(pk));
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(uint256(1)), MediaType.MP3,
            "https://cdn.example/a.boltenc", "", "https://cdn.example/c.png"); // unattested blocked
        bytes32 bh = keccak256(abi.encode("BAV-TRACK-BINDING-v3", block.chainid, address(reg), artist, bytes32(uint256(77)),
            keccak256(bytes("https://cdn.example/a.boltenc")), uint8(MediaType.MP3)));
        uint256 expiry = block.timestamp + 600;
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode(bh, uint256(450_000), keccak256(bytes("")),
                keccak256(bytes("https://cdn.example/c.png")), block.chainid, address(reg), expiry))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        bytes memory sig = abi.encodePacked(r, s, v);
        vm.prank(artist); vm.expectRevert(); reg.createTrackAttested(999_000, bytes32(uint256(77)),
            MediaType.MP3, "https://cdn.example/a.boltenc", "", "https://cdn.example/c.png", expiry, sig);
        vm.prank(artist);
        uint256 id = reg.createTrackAttested(450_000, bytes32(uint256(77)), MediaType.MP3,
            "https://cdn.example/a.boltenc", "", "https://cdn.example/c.png", expiry, sig);
        require(id == 2, "attested track created");
        vm.prank(artist); vm.expectRevert(); reg.createTrackAttested(450_000, bytes32(uint256(77)),
            MediaType.MP3, "https://cdn.example/a.boltenc", "", "https://cdn.example/c.png", expiry, sig);
    }

    // ---- identity: signed profile, name taken, no verified ghost ----
    function testIdentityGuards() public {
        uint256 pkA = 0x1D3A; uint256 pkF = 0x1D3F;
        address a = vm.addr(pkA); address f = vm.addr(pkF);
        vm.prank(treasury); vm.expectRevert(); ident.setVerified(a, true); // ghost
        bytes32 nameHash = keccak256("artist-name");
        uint256 expiry = block.timestamp + 600;
        bytes32 d = ident.profileDigest(a, nameHash, bytes32(uint256(9)), expiry);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pkA, d);
        vm.prank(a); ident.setProfile(nameHash, "https://cdn.example/a.png", bytes32(uint256(9)), expiry,
            abi.encodePacked(r, s, v));
        require(ident.nameHolder(nameHash) == a, "name held");
        bytes32 d2 = ident.profileDigest(f, nameHash, bytes32(uint256(9)), expiry);
        (v, r, s) = vm.sign(pkF, d2);
        vm.prank(f); vm.expectRevert(); ident.setProfile(nameHash, "", bytes32(uint256(9)), expiry,
            abi.encodePacked(r, s, v)); // name taken
        vm.prank(treasury); ident.setVerified(a, true);
        (, , , , bool verified) = ident.profiles(a);
        require(verified, "verified after profile");
        vm.prank(a); ident.releaseName();
        require(ident.nameHolder(nameHash) == address(0), "name released");
    }

    // ---- fuzz: quote identity + bulk execution + pin floor ----
    function testFuzzQuoteIdentity(uint256 priceRaw, uint256 qtyRaw) public {
        uint256 price = bound(priceRaw, 450_000, 10_000_000);
        uint256 qty = qtyRaw % 2 == 0 ? 1 : bound(qtyRaw, 10, 100);
        vm.prank(artist);
        uint256 id = reg.createTrack(price, bytes32(uint256(0xF00D)), MediaType.WAV,
            "https://cdn.example/a.boltenc", "", "https://cdn.example/c.png");
        (uint256 a, uint256 t, uint256 tot) = reg.quoteMint(artist, id, qty);
        require(a == 0 && t == 10_000 * qty && tot == t, "artist quote identity");
        (a, t, tot) = reg.quoteMint(fan, id, qty);
        require(a == price * qty && t == 10_000 * qty && tot == a + t, "fan quote identity");
    }
    function testFuzzBulkArtistNet(uint256 qtyRaw) public {
        uint256 qty = bound(qtyRaw, 10, 100);
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); reg.bulkMint(track, qty, 1, 10_000 * qty, hashes(qty, 20000));
        require(b - usdc.balanceOf(artist) == 10_000 * qty, "bulk artist net = fee only");
        require(reg.balanceOf(artist) == qty && reg.nextTokenId() == qty + 1, "bulk minted qty");
    }
    function testFuzzPinFloor(uint256 priceRaw) public {
        uint256 price = bound(priceRaw, 0, 449_999);
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(21001)));
        vm.prank(artist); vm.expectRevert(); reg.pinForSale(1, price);
    }
    function testFuzzQuoteReceiptTamper(uint256 fieldRaw) public {
        (QuoteReceipt memory q, bytes32 h) = reg.quoteMintReceipt(fan, track, 1, block.timestamp + 600);
        uint256 f = fieldRaw % 6;
        QuoteReceipt memory bad = QuoteReceipt(q.registry, q.chainId, q.minter, q.trackId, q.qty,
            q.pricePerCopy, q.artistAmt, q.treasuryAmt, q.total, q.feeVersion,
            q.expectedFirstTokenId, q.expiry);
        if (f == 0) bad.artistAmt = 0;
        else if (f == 1) bad.treasuryAmt = 0;
        else if (f == 2) bad.pricePerCopy += 1;
        else if (f == 3) bad.total += 1;
        else if (f == 4) bad.expectedFirstTokenId += 1;
        else bad.feeVersion += 1;
        vm.prank(fan); vm.expectRevert(); reg.mintWithQuote(bad, h, hashes(1, 22001));
    }
}

// Invariant handler: artist-actor mints/sends/pins/anchors within bounds.
contract BavHandler {
    Vm2 vm = Vm2(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    BoltedAudioValueRegistryV2 public reg; MockUSDC2 public usdc;
    address public fan = address(0xF1); uint256 public track; uint256 public nonce;
    constructor(BoltedAudioValueRegistryV2 reg_, MockUSDC2 usdc_) {
        reg = reg_; usdc = usdc_;
        usdc.mint(address(this), 100_000_000);
        usdc.approve(address(reg), type(uint256).max); reg.createAccount(); vm.prank(fan); reg.createAccount(); track = reg.createTrack(570_000, bytes32(uint256(0xBEEF)), MediaType.MP4,
            "https://cdn.example/v.boltenc", "", "https://cdn.example/c.png");
    }
    function mint(uint256 qtyRaw) external {
        uint256 qty = qtyRaw % 2 == 0 ? 1 : 10 + (qtyRaw % 20);
        bytes32[] memory h = new bytes32[](qty);
        for (uint256 i = 0; i < qty; i++) h[i] = bytes32(0xC0FFEE + nonce * 1000 + i);
        nonce++;
        if (qty == 1) reg.mintCopy(track, reg.nextTokenId(), 10_000, h[0]);
        else reg.bulkMint(track, qty, reg.nextTokenId(), 10_000 * qty, h);
    }
    function send(uint256 idRaw) external {
        uint256 n = reg.nextTokenId(); if (n <= 1) return;
        uint256 id = 1 + (idRaw % (n - 1));
        if (reg.ownerOf(id) == address(this)) reg.sendCopy(id, fan);
    }
    function sendAnchored(uint256 idRaw) external {
        uint256 n = reg.nextTokenId(); if (n <= 1) return;
        uint256 id = 1 + (idRaw % (n - 1));
        if (reg.ownerOf(id) == address(this))
            reg.sendCopyAndAnchor(id, fan, bytes32(0xF00D + nonce++ * 104729 + id));
    }
    function anchor(uint256 idRaw) external {
        uint256 n = reg.nextTokenId(); if (n <= 1) return;
        uint256 id = 1 + (idRaw % (n - 1));
        if (reg.ownerOf(id) == address(this))
            reg.anchorTokenWots(id, bytes32(0xA11CE + nonce++ * 7919 + id));
    }
    function pin(uint256 idRaw) external {
        uint256 n = reg.nextTokenId(); if (n <= 1) return;
        uint256 id = 1 + (idRaw % (n - 1));
        if (reg.ownerOf(id) == address(this)) reg.pinForSale(id, 570_000);
    }
}

contract BavInvariantTest {
    Vm2 vm = Vm2(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavHandler handler;
    address treasury = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 /* CREATOR: owner+treasury pinned, ctor arg ignored */;
    function setUp() public {
        usdc = new MockUSDC2();
        reg = new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000);
        handler = new BavHandler(reg, usdc);
    }
    function targetContracts() external view returns (address[] memory t) {
        t = new address[](1); t[0] = address(handler);
    }
    function invariant_tokenAccounting() public view {
        uint256 minted = reg.nextTokenId() - 1;
        require(reg.balanceOf(address(handler)) + reg.balanceOf(handler.fan()) == minted,
            "balances sum to minted");
        for (uint256 id = 1; id <= minted; id++) {
            require(reg.ownerOf(id) != address(0), "every token owned");
            bytes32 h = reg.tokenWotsPkHash(id);
            if (h != bytes32(0)) require(reg.anchorUsedBy(h) == id, "anchor index consistent");
        }
    }
    function invariant_usdcConserved() public view {
        uint256 sum = usdc.balanceOf(address(handler)) + usdc.balanceOf(handler.fan())
            + usdc.balanceOf(treasury);
        require(sum == 100_000_000, "usdc conserved, fees only move");
    }
}
