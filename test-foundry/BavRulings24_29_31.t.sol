// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmR {
    function prank(address) external;
    function expectRevert() external;
    function addr(uint256) external returns (address);
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
}

/// Rulings 24B (flat batch send fee), 29A (WOTS tombstone never-reuse +
/// recipient anchors own line, gift PendingKey), 31A (coverURI is
/// uploaded-cover form only). Contracts lane; no app/worker changes.
contract BavRulings24_29_31Test {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address guest = address(0x61); address treasury = address(0x7);
    uint256 track;
    string constant MEDIA = "https://cdn.example/v.boltenc";
    string constant COVER_A =
        "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000, 10_000, 10_000, 10_000, 10_000), 450_000); ledger.setRegistry(address(reg));
        address[3] memory who = [artist, fan, guest];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist); track = reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP4, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER_A, 57, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function ids(uint256 n, uint256 base) internal pure returns (uint256[] memory a) {
        a = new uint256[](n); for (uint256 i = 0; i < n; i++) a[i] = base + i;
    }
    function _hex(string memory eight) internal pure returns (string memory) {
        return string.concat(eight, eight, eight, eight, eight, eight, eight, eight); // 64
    }
    function _cover(string memory host, string memory hex64, string memory ext)
        internal pure returns (string memory) {
        return string.concat("https://", host, "/cover/", hex64, ".", ext);
    }

    // ---- 24B: 100-copy batch fee == 1-copy fee, split as single send ----
    function test24BFlatBatchFee100Equals1() public {
        (uint256 qa, uint256 qt, uint256 qTotal) = reg.quoteTransfer(artist, track);
        require(qa == 10_000 && qt == 10_000 && qTotal == 20_000, "quote one send fee");
        (qa, qt, qTotal) = reg.quoteTransfer(fan, track);
        require(qa == 10_000 && qt == 10_000 && qTotal == 20_000, "quote same any sender");

        vm.prank(artist); reg.bulkMint(track, 100, 1, 1_000_000, hashes(100, 1000));
        uint256 bA = usdc.balanceOf(artist); uint256 bT = usdc.balanceOf(treasury);
        vm.prank(artist); reg.sendBatch(ids(100, 1), fan);
        require(bA - usdc.balanceOf(artist) == 20_000, "100-copy batch = 1-copy fee");
        require(usdc.balanceOf(treasury) - bT == 20_000,
            "artist sender: both legs once, to treasury");

        // sendBatchAndAnchor is flat too; non-artist split legs once each.
        bA = usdc.balanceOf(artist); bT = usdc.balanceOf(treasury);
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendBatchAndAnchor(ids(100, 1), guest, hashes(100, 5000));
        require(bF - usdc.balanceOf(fan) == 20_000, "100-copy anchored batch flat");
        require(usdc.balanceOf(artist) - bA == 10_000, "artist leg once");
        require(usdc.balanceOf(treasury) - bT == 10_000, "treasury leg once");
        require(!reg.canPlay(1, guest) && !reg.canPlay(100, guest), "batch gift PendingKey");
        require(reg.proposedAnchor(100) == bytes32(uint256(5099)), "proposal per copy");

        // Single sendCopy charges exactly the same total/split.
        vm.prank(guest); reg.anchorBatch(ids(100, 1), hashes(100, 6000)); // own lines
        require(reg.canPlay(1, guest), "recipient own-line anchor opens");
        bA = usdc.balanceOf(artist); bT = usdc.balanceOf(treasury);
        uint256 bG = usdc.balanceOf(guest);
        vm.prank(guest); reg.sendCopy(1, fan);
        require(bG - usdc.balanceOf(guest) == 20_000, "1-copy send = 100-copy batch fee");
        require(usdc.balanceOf(artist) - bA == 10_000
            && usdc.balanceOf(treasury) - bT == 10_000, "single split = batch split");

        // 1-copy sendBatch also flat (no minimum-batch surcharge).
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(7001)));
        bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendBatch(ids(1, 1), guest);
        require(bF - usdc.balanceOf(fan) == 20_000, "1-copy batch same fee");
    }

    // ---- 24B quote consistency: quote == actual incl. exit waiver ----
    function test24BQuoteMatchesWaivedAndUnwaivedBatch() public {
        vm.prank(artist); reg.bulkMint(track, 20, 1, 200_000, hashes(20, 1000));
        vm.prank(artist); reg.sendBatch(ids(10, 1), fan); // fan 1-10, artist 11-20
        vm.prank(artist); reg.delistTrack(track, true);
        (,, uint256 qFan) = reg.quoteTransfer(fan, track);
        (,, uint256 qArtist) = reg.quoteTransfer(artist, track);
        require(qFan == 0, "delisted holder quote waived");
        require(qArtist == 20_000, "artist own delist quote not waived");
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendBatch(ids(10, 1), guest);
        require(usdc.balanceOf(fan) == bF, "waived batch charges quote (0)");
        uint256 bA = usdc.balanceOf(artist);
        vm.prank(artist); reg.sendBatch(ids(10, 11), guest);
        require(bA - usdc.balanceOf(artist) == qArtist, "unwaived batch charges quote");
        reg.setPaused(true, bytes32(uint256(9)));
        (,, qArtist) = reg.quoteTransfer(artist, track);
        require(qArtist == 0, "paused quote waived for artist too");
        reg.setPaused(false, bytes32(0));
        reg.freezeTrack(track, true, bytes32(uint256(3)));
        (,, qFan) = reg.quoteTransfer(fan, track);
        require(qFan == 0, "frozen quote waived");
    }

    // ---- 29A: recipient anchors OWN line; proposal is not standing ----
    function test29ARecipientAnchorsOwnLine() public {
        bytes32 mine = bytes32(uint256(1001));
        bytes32 proposed = bytes32(uint256(1002));
        bytes32 own = bytes32(uint256(1003));
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, mine);
        vm.prank(artist); reg.sendCopyAndAnchor(1, fan, proposed);
        require(reg.keyStateOf(1) == 2 && !reg.canPlay(1, fan), "gift PendingKey");
        require(reg.tokenWotsPkHash(1) == bytes32(0)
            && reg.proposedAnchor(1) == proposed, "proposal not standing");
        require(reg.anchorTombstoned(mine), "sender line tombstoned on gift");
        // Nobody but the recipient-owner can anchor their copy.
        vm.prank(artist); vm.expectRevert(); reg.anchorTokenWots(1, own);
        vm.prank(guest); vm.expectRevert(); reg.anchorTokenWots(1, own);
        // Recipient ignores the sender proposal, anchors their own line.
        vm.prank(fan); reg.anchorTokenWots(1, own);
        require(reg.canPlay(1, fan) && reg.keyStateOf(1) == 1, "own line opens");
        require(reg.proposedAnchor(1) == bytes32(0), "proposal cleared by own anchor");
        // Proposed line never stood, so it is neither tombstoned nor used;
        // the sender's transferred line is dead for anchor/mint/proposal.
        require(!reg.anchorTombstoned(proposed)
            && reg.anchorUsedBy(proposed) == 0, "never-standing proposal not tombstoned");
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(1, mine);
        require(reg.tokenWotsPkHash(1) == own && reg.canPlay(1, fan),
            "failed resurrection leaves standing line intact");
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track, 2, 580_000, mine);
        vm.prank(fan); vm.expectRevert(); reg.sendCopyAndAnchor(1, guest, mine);
        require(reg.ownerOf(1) == fan, "failed proposal moves nothing");
    }

    // ---- 29A: batch proposal vs standing/tombstoned line, atomic ----
    function test29ABatchTombstoneAtomic() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 1000));
        uint256 bA = usdc.balanceOf(artist);
        // anchors[1] = token 1's standing line: tombstoned when token 1
        // moves inside the loop, so proposing it for token 2 must revert
        // the whole batch (no partial move, no fee).
        bytes32[] memory bad = new bytes32[](2);
        bad[0] = bytes32(uint256(2001)); bad[1] = bytes32(uint256(1000));
        vm.prank(artist); vm.expectRevert(); reg.sendBatchAndAnchor(ids(2, 1), fan, bad);
        require(reg.ownerOf(1) == artist && reg.ownerOf(2) == artist, "batch atomic owners");
        require(reg.tokenWotsPkHash(1) == bytes32(uint256(1000))
            && reg.canPlay(1, artist), "batch atomic anchor intact");
        require(reg.proposedAnchor(1) == bytes32(0)
            && usdc.balanceOf(artist) == bA, "batch atomic no proposal/fee");
        // anchors[0] = token 2's still-standing line: also rejected.
        bad[0] = bytes32(uint256(1001)); bad[1] = bytes32(uint256(2002));
        vm.prank(artist); vm.expectRevert(); reg.sendBatchAndAnchor(ids(2, 1), fan, bad);
        require(reg.ownerOf(1) == artist && reg.ownerOf(2) == artist, "standing proposal atomic");

        // Plain batch gift, then anchorBatch hitting a tombstone second:
        // the first (fresh) anchor must roll back too.
        vm.prank(artist); reg.sendBatch(ids(2, 1), fan);
        require(reg.anchorTombstoned(bytes32(uint256(1000)))
            && reg.anchorTombstoned(bytes32(uint256(1001))), "both sender lines tombstoned");
        bytes32[] memory mix = new bytes32[](2);
        mix[0] = bytes32(uint256(3001)); mix[1] = bytes32(uint256(1001));
        vm.prank(fan); vm.expectRevert(); reg.anchorBatch(ids(2, 1), mix);
        require(reg.tokenWotsPkHash(1) == bytes32(0) && !reg.canPlay(1, fan),
            "anchorBatch atomic: fresh first anchor rolled back");
        mix[1] = bytes32(uint256(3002));
        vm.prank(fan); reg.anchorBatch(ids(2, 1), mix);
        require(reg.canPlay(1, fan) && reg.canPlay(2, fan), "own fresh lines open");
    }

    // ---- 29A: anchored buy cannot resurrect the seller's line ----
    function test29ABuyPinnedCannotReuseSellerLine() public {
        bytes32 sellerLine = bytes32(uint256(4001));
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, sellerLine);
        vm.prank(artist); reg.pinForSale(1, 570_000);
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); vm.expectRevert();
        reg.buyPinnedAndAnchor(1, 580_000, sellerLine); // tombstoned by the move
        (, , bool active) = reg.pins(1);
        require(active && reg.ownerOf(1) == artist
            && usdc.balanceOf(fan) == bF, "resurrection buy atomic");
        vm.prank(fan); reg.buyPinnedAndAnchor(1, 580_000, bytes32(uint256(4002)));
        require(reg.canPlay(1, fan) && reg.anchorTombstoned(sellerLine), "fresh buyer line");
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(1, sellerLine);
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track, 2, 580_000, sellerLine);
    }

    // ---- 31A: createTrack accepts uploaded-cover form only ----
    function test31ACreateTrackCoverFormOnly() public {
        string memory a = _hex("aaaaaaaa"); string memory b = _hex("bbbbbbbb");
        string memory c = _hex("0123abcd");
        // Valid: jpg/png/webp, subdomain and port hosts.
        vm.prank(artist); reg.createTrack(570_000, bytes32(uint256(11)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), _cover("cdn.example", b, "jpg"), 57, false, 1000000);
        vm.prank(artist); reg.createTrack(570_000, bytes32(uint256(12)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), _cover("media.keys.example.co", c, "webp"), 57, false, 1000000);
        vm.prank(artist); reg.createTrack(570_000, bytes32(uint256(13)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), _cover("keys.example:8443", a, "png"), 57, false, 1000000);
        require(reg.nextTrackId() - 1 == 4, "valid uploaded covers accepted");

        string[] memory bad = new string[](22);
        bad[0] = "https://cdn.example/c.png"; // arbitrary external
        bad[1] = _cover("cdn.example", a, "jpeg");
        bad[2] = _cover("cdn.example", a, "gif");
        bad[3] = _cover("cdn.example", a, "PNG"); // uppercase ext
        bad[4] = _cover("cdn.example", _hex("AAAAAAAA"), "png"); // uppercase hex
        bad[5] = _cover("cdn.example", string.concat(_hex("aaaaaaaa"), "a"), "png"); // 65
        bad[6] = string.concat("https://cdn.example/cover/",
            "aaaaaaaa", "aaaaaaaa", "aaaaaaaa", "aaaaaaaa",
            "aaaaaaaa", "aaaaaaaa", "aaaaaaaa", "aaaaaaa", ".png"); // 63
        bad[7] = _cover("cdn.example", _hex("gggggggg"), "png"); // non-hex
        bad[8] = string.concat("ipfs://bafy/cover/", a, ".png");
        bad[9] = "data:image/png;base64,iVBORw0KGgo=";
        bad[10] = string.concat("http://cdn.example/cover/", a, ".png");
        bad[11] = string.concat("https://cdn.example/x/cover/", a, ".png"); // prefix path
        bad[12] = string.concat(_cover("cdn.example", a, "png"), "?v=1");
        bad[13] = string.concat(_cover("cdn.example", a, "png"), "#frag");
        bad[14] = string.concat(_cover("cdn.example", a, "png"), "/");
        bad[15] = string.concat("https:///cover/", a, ".png"); // empty host
        bad[16] = string.concat("https://user@cdn.example/cover/", a, ".png");
        bad[17] = string.concat("//cdn.example/cover/", a, ".png");
        bad[18] = string.concat("/cover/", a, ".png"); // relative
        bad[19] = string.concat(_cover("cdn.example", a, "png"), "/extra");
        bad[20] = _cover("cdn.example", a, "boltenc");
        bad[21] = ""; // cover required
        for (uint256 i = 0; i < bad.length; i++) {
            vm.prank(artist); vm.expectRevert();
            reg.createTrack(570_000, bytes32(uint256(0xBAD)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), bad[i], 57, false, 1000000);
        }
        require(reg.nextTrackId() - 1 == 4, "no bad-cover track created");
    }

    // ---- 31A: setCover enforces the same form, cover intact on fail ----
    function test31ASetCoverCoverFormOnly() public {
        string memory good = _cover("keys.example", _hex("dddddddd"), "webp");
        vm.prank(artist); reg.setCover(track, good, 100000);
        (,,,,,, string memory cover,,,,,) = reg.getTrack(track);
        require(keccak256(bytes(cover)) == keccak256(bytes(good)), "uploaded cover set");
        string[5] memory bad = [
            "https://cdn.example/c.png",
            string.concat("ipfs://bafy/cover/", _hex("eeeeeeee"), ".png"),
            "data:image/png;base64,iVBORw0KGgo=",
            _cover("cdn.example", _hex("FFFFFFFF"), "jpg"),
            string.concat(_cover("cdn.example", _hex("eeeeeeee"), "png"), "?v=2")
        ];
        for (uint256 i = 0; i < bad.length; i++) {
            vm.prank(artist); vm.expectRevert(); reg.setCover(track, bad[i], 100000);
        }
        (,,,,,, cover,,,,,) = reg.getTrack(track);
        require(keccak256(bytes(cover)) == keccak256(bytes(good)),
            "failed setCover leaves cover intact");
    }

    // ---- 31A: attested create funnels through the same cover gate ----
    function test31AAttestedCreateCoverGate() public {
        uint256 pk = 0xA77E57;
        reg.setBindingAttestor(vm.addr(pk));
        uint256 expiry = block.timestamp + 600;
        bytes32 bh = keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist,
            bytes32(uint256(77)), keccak256(bytes(MEDIA)), uint8(MediaType.MP3)));
        // Valid attestation over a BAD cover still cannot create.
        string memory badCover = "https://cdn.example/c.png";
        bytes32 digest = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode(bh, uint256(570_000), 57, keccak256(bytes("https://cdn.example/s.boltenc")), bytes32(uint256(0x5A17)),
                keccak256(bytes(badCover)), false, uint256(1000000), block.chainid, address(reg), expiry))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        vm.prank(artist); vm.expectRevert();
        reg.createTrackAttested(570_000, bytes32(uint256(77)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), badCover, 57, false, 1000000, expiry, abi.encodePacked(r, s, v));
        require(reg.nextTrackId() - 1 == 1, "attested bad cover creates nothing");
        // Same attestor, uploaded-form cover: creates.
        digest = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode(bh, uint256(570_000), 57, keccak256(bytes("https://cdn.example/s.boltenc")), bytes32(uint256(0x5A17)),
                keccak256(bytes(COVER_A)), false, uint256(1000000), block.chainid, address(reg), expiry))));
        (v, r, s) = vm.sign(pk, digest);
        vm.prank(artist);
        uint256 id = reg.createTrackAttested(570_000, bytes32(uint256(77)), MediaType.MP3, MEDIA, "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER_A, 57, false, 1000000, expiry, abi.encodePacked(r, s, v));
        require(id == 2, "attested uploaded cover creates");
    }
}
