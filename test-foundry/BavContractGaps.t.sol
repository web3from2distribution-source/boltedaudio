// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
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
    address guest = address(0x61); address treasury = address(0x7);
    address affiliate = address(0xAF); uint256 track;
    uint256 constant SUPPLY = 400_000_000;

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        ident = new BavProfileIdentity();
        address[4] memory who = [artist, fan, guest, affiliate];
        for (uint256 i = 0; i < 4; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
            vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570_000, bytes32(uint256(0x7A4C)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function bound(uint256 x, uint256 lo, uint256 hi) internal pure returns (uint256) {
        return lo + (x % (hi - lo + 1));
    }
    // Buyer-signed slot intent (see BavLoopholeFixes signIntent pattern).
    function signIntent(uint256 pk, address seller, uint256 qty, uint256 price,
        address aff, uint256 bps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry)
        internal returns (bytes memory)
    {
        bytes32 d = reg.slotIntentDigest(vm.addr(pk), seller, track, qty, price, aff, bps,
            maxTotal, anchors, expiry);
        bytes32 eth = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", d));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, eth);
        return abi.encodePacked(r, s, v);
    }

    // ---- entry gate / masterkeys: holder, non-holder, creator, gift ----
    function testEntryGateMatrix() public {
        require(reg.entryStatus(artist) == 2 && !reg.canEnter(artist), "dormant is not a pass");
        vm.prank(fan); vm.expectRevert(); reg.setEntryGate(track);
        vm.expectRevert(); reg.setEntryGate(999);
        reg.setEntryGate(track);
        vm.expectRevert(); reg.setEntryGate(track); // set-once
        require(reg.entryCreator() == artist, "creator");
        require(reg.entryStatus(artist) == 1 && reg.canEnter(artist), "creator sole bypass");
        require(reg.entryStatus(fan) == 3 && !reg.canEnter(fan), "no profile denied");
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
        reg.setPaused(true, bytes32(uint256(1)));
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan), "paused never revokes paid entry key");
        require(reg.entryStatus(artist) == 1 && reg.canEnter(artist), "paused creator bypass");
        vm.prank(fan); reg.sendCopy(1, guest);
        reg.setPaused(false, bytes32(0));
        require(reg.entryStatus(guest) == 5, "exit-gifted guest needs anchor");
        vm.prank(guest); reg.anchorTokenWots(1, bytes32(uint256(7103)));
        require(reg.canEnter(guest), "guest holder enters");
        // frozen entry track: holder denied, creator bypass, exit allowed
        reg.freezeTrack(track, true, bytes32(uint256(2)));
        require(reg.entryStatus(guest) == 0 && reg.canEnter(guest), "frozen never revokes paid entry key");
        require(reg.canEnter(artist), "frozen creator bypass");
        vm.prank(guest); reg.sendCopy(1, fan);
        reg.freezeTrack(track, false, bytes32(0));
    }

    // ---- track-4 shape proof: MP4 $0.57 mint -> play -> sample -> pin/buy -> gift ----
    function testTrack4MintPlaybackProof() public {
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(4001)));
        require(b - usdc.balanceOf(artist) == 10_000, "creator $0.01 gross=net");
        require(reg.canPlay(1, artist) && reg.canPlayReason(1, artist) == 0, "creator plays MP4");
        require(reg.canPlayReason(1, fan) == 2, "fan no profile reason");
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
        vm.prank(guest); reg.buyPinnedAndAnchor(1, 580_000, bytes32(uint256(4003)));
        require(b - usdc.balanceOf(guest) == 580_000, "buy $0.57+$0.01 treasury");
        require(reg.canPlay(1, guest), "buyer plays immediately");
        vm.prank(guest); reg.sendCopy(1, fan);
        require(reg.canPlayReason(1, fan) == 4, "gift clears anchor");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(4004)));
        require(reg.canPlay(1, fan), "gifted re-anchored plays");
    }

    // ---- WOTS anchor race / duplicate line / revoke tombstones ----
    function testWotsRaceAndDuplicate() public {
        // fan predicts token 1; artist front-runs; fan's expected-id mint reverts,
        // fan pattern is NOT bound to the wrong token and remains usable
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(8001)));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track, 1, 580_000, bytes32(uint256(8002)));
        require(reg.anchorUsedBy(bytes32(uint256(8002))) == 0, "pattern unbound after race");
        vm.prank(fan); reg.mintCopy(track, 2, 580_000, bytes32(uint256(8002)));
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track, 3, 580_000, bytes32(uint256(8002)));
        vm.prank(fan); reg.revokeAnchor(2);
        // Revoked line is tombstoned: dead forever, never reusable by anyone.
        require(reg.anchorTombstoned(bytes32(uint256(8002)))
            && reg.anchorUsedBy(bytes32(uint256(8002))) == 0, "revoked line tombstoned");
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track, 3, 580_000, bytes32(uint256(8002)));
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(2, bytes32(uint256(8002)));
        // A fresh line heals: guest mints/plays on a never-used pattern.
        vm.prank(guest); reg.mintCopy(track, 3, 580_000, bytes32(uint256(8003)));
        require(reg.canPlay(3, guest), "fresh line plays");
    }

    // ---- frozen / delisted / remedy / exit rights ----
    function testFrozenDelistedExit() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 9000));
        vm.prank(artist); reg.pinForSale(1, 570_000);
        vm.expectRevert(); reg.freezeTrack(999, true, bytes32(0));
        vm.prank(fan); vm.expectRevert(); reg.appealRemedy(999, bytes32(uint256(1)));
        reg.freezeTrack(track, true, bytes32(uint256(3)));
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
        reg.freezeTrack(track, false, bytes32(0));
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
        vm.prank(artist); vm.expectRevert(); camp.setRate(id, 499); // below joined floor
        // Campaign buys settle only on a buyer-signed intent (expiry+sig
        // binding qty/price/affiliate/bps/maxTotal/anchors): buyers need keys.
        uint256 fanPk = 0xF1F1; fan = vm.addr(fanPk);
        usdc.mint(fan, 100_000_000); vm.prank(fan); usdc.approve(address(reg), type(uint256).max); vm.prank(fan); usdc.approve(address(ledger), type(uint256).max);
        uint256 expiry = block.timestamp + 600;
        uint256 bFan = usdc.balanceOf(fan); uint256 bAff = usdc.balanceOf(affiliate);
        uint256 bArt = usdc.balanceOf(artist); uint256 bTr = usdc.balanceOf(treasury);
        bytes memory sig = signIntent(fanPk, artist, 2, 570_000, affiliate, 1000,
            2_000_000, new bytes32[](0), expiry);
        vm.prank(fan); uint256 total =
            camp.buySlotViaAffiliateProfile(id, affiliate, 2, 2_000_000, expiry, sig);
        // gross 1_140_000, commission 10% = 114_000, seller 1_026_000, treasury 20_000, artist fee 0 (seller=artist)
        require(total == 1_160_000, "slot total");
        require(bFan - usdc.balanceOf(fan) == 1_160_000, "buyer paid total");
        require(usdc.balanceOf(affiliate) - bAff == 114_000, "commission exact");
        require(usdc.balanceOf(artist) - bArt == 1_026_000, "seller exact");
        require(usdc.balanceOf(treasury) - bTr == 20_000, "treasury exact");
        require(reg.ownerOf(1) == fan && reg.ownerOf(2) == fan, "copies moved");
        require(reg.canPlayReason(1, fan) == 4, "slot copy needs anchor");
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(11101)));
        require(reg.canPlay(1, fan), "slot copy plays after anchor");
        uint256 guestPk = 0x6161; guest = vm.addr(guestPk);
        usdc.mint(guest, 100_000_000); vm.prank(guest); usdc.approve(address(reg), type(uint256).max); vm.prank(guest); usdc.approve(address(ledger), type(uint256).max);
        sig = signIntent(guestPk, artist, 1, 570_000, address(0), 0,
            580_000, new bytes32[](0), expiry);
        vm.prank(guest); camp.buySlotDirect(id, 1, 580_000, expiry, sig);
        require(reg.ownerOf(3) == guest, "direct slot moved");
        vm.expectRevert(); camp.deactivateCampaign(999);
        vm.expectRevert(); camp.setRate(999, 100);
        vm.prank(fan); vm.expectRevert(); camp.joinCampaign(999, 100);
        // settle guards via router identity, each with a validly signed
        // intent so the guard itself (not BadIntent) is what reverts
        sig = signIntent(fanPk, artist, 1, 570_000, affiliate, 5001,
            2_000_000, new bytes32[](0), expiry);
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(fan, artist, track, 1, 570_000, affiliate, 5001, 2_000_000, expiry, sig);
        sig = signIntent(fanPk, fan, 1, 570_000, affiliate, 1000,
            2_000_000, new bytes32[](0), expiry); // buyer == seller
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(fan, fan, track, 1, 570_000, affiliate, 1000, 2_000_000, expiry, sig);
    }

    // ---- storage refund / attestation truth ----
    function testStorageGuards() public {
        bytes32 ch = bytes32(uint256(4242));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.prank(fan); vm.expectRevert(); ledger.prepay(ch, 1000, 1); // stranger top-up
        vm.prank(artist); vm.expectRevert(); ledger.prepay(ch, 2000, 1); // size mismatch
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch);
        require(usdc.balanceOf(artist) == b, "pre-commit amount non-refundable");
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        ledger.setAttestor(address(this));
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
        reg.setBindingAttestor(vm.addr(pk));
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(uint256(1)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000); // unattested blocked
        bytes32 bh = keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist, bytes32(uint256(77)),
            keccak256(bytes("https://cdn.example/a.boltenc")), uint8(MediaType.MP3)));
        uint256 expiry = block.timestamp + 600;
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode(bh, uint256(450_000), 45, keccak256(bytes("https://cdn.example/s.boltenc")), bytes32(uint256(0x5A17)),
                keccak256(bytes("https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png")), false, uint256(1000000), block.chainid, address(reg), expiry))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        bytes memory sig = abi.encodePacked(r, s, v);
        vm.prank(artist); vm.expectRevert(); reg.createTrackAttested(999_000, bytes32(uint256(77)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000, expiry, sig);
        vm.prank(artist);
        uint256 id = reg.createTrackAttested(450_000, bytes32(uint256(77)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000, expiry, sig);
        require(id == 2, "attested track created");
        vm.prank(artist); vm.expectRevert(); reg.createTrackAttested(450_000, bytes32(uint256(77)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000, expiry, sig);
    }

    // ---- identity 48C: signed wallet profile, duplicates, no badge ----
    function testIdentityGuards() public {
        uint256 pkA = 0x1D3A; uint256 pkF = 0x1D3F;
        address a = vm.addr(pkA); address f = vm.addr(pkF);
        bytes32 nameHash = keccak256("artist-name");
        uint256 expiry = block.timestamp + 600;
        bytes32 d = ident.profileDigest(a, nameHash, bytes32(uint256(9)), expiry);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pkA, d);
        vm.prank(a); ident.setProfile(nameHash, "https://cdn.example/a.png", bytes32(uint256(9)), expiry,
            abi.encodePacked(r, s, v));
        (bytes32 heldHash, , , ) = ident.profiles(a);
        require(heldHash == nameHash, "name label set");
        bytes32 d2 = ident.profileDigest(f, nameHash, bytes32(uint256(9)), expiry);
        (v, r, s) = vm.sign(pkF, d2);
        // 40C: duplicate display name allowed; wallet is identity.
        vm.prank(f); ident.setProfile(nameHash, "", bytes32(uint256(9)), expiry,
            abi.encodePacked(r, s, v));
        (bytes32 dupHash, , , ) = ident.profiles(f);
        require(dupHash == nameHash, "duplicate name, wallet identity, no badge");
        vm.prank(a); ident.releaseName();
        (bytes32 afterHash, , , ) = ident.profiles(a);
        require(afterHash == bytes32(0), "name released");
    }

    // ---- fuzz: quote identity + bulk execution + pin floor ----
    function testFuzzQuoteIdentity(uint256 priceRaw, uint256 qtyRaw) public {
        uint256 price = bound(priceRaw, 450_000, 10_000_000);
        uint256 qty = qtyRaw % 2 == 0 ? 1 : bound(qtyRaw, 10, 100);
        vm.prank(artist);
        uint256 id = reg.createTrack(price, bytes32(uint256(0xF00D)), MediaType.WAV, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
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
        usdc.approve(address(reg), type(uint256).max);
        usdc.approve(reg.storageLedger(), type(uint256).max);
        track = reg.createTrack(570_000, bytes32(uint256(0xBEEF)), MediaType.MP4, "https://cdn.example/v.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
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
    BavStorageLedger ledger;
    address treasury = address(0x7);
    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000);
        ledger.setRegistry(address(reg));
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
            + usdc.balanceOf(treasury) + usdc.balanceOf(address(ledger));
        require(sum == 100_000_000, "usdc conserved, fees only move");
    }
}
