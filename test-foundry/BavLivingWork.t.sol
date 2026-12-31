// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmLiving {
    function prank(address) external;
    function expectRevert() external;
    function sign(uint256 pk, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 pk) external returns (address);
}

/// Living-work rulings 1-7 (Mr. Redd, 2026-12-26):
/// 1A existing owners gain additions; 2B replace/newest/history, no
/// silent deletion; 3A creator order; 4C creator prospective price,
/// floor $0.45 + penny/minute, existing owners free.
contract BavLivingWorkTest {
    VmLiving vm = VmLiving(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address other = address(0xB1); address treasury = address(0x7);
    uint256 track;
    string constant COVER =
        "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        address[3] memory who = [artist, fan, other];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000);
    }

    function testGenesisPartAndFloor() public {
        require(reg.partCount(track) == 1 && reg.workMinutes(track) == 57, "genesis");
        require(reg.workVersion(track) == 1 && reg.priceFloor(track) == 570_000, "floor 57c");
        (bytes32 h, MediaType mt, string memory uri, uint256 dur, uint256 ver,) =
            reg.getPart(track, 0);
        require(h == bytes32(uint256(1)) && mt == MediaType.MP3 && dur == 57 && ver == 1, "part0");
        require(keccak256(bytes(uri)) == keccak256(bytes("https://cdn.example/a.boltenc")), "uri");
        // Below penny/minute and below 45 minutes both revert.
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(569_999, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000);
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(450_000, bytes32(uint256(3)), MediaType.MP3, "https://cdn.example/c.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 44, false, 1000000);
        vm.prank(artist); vm.expectRevert(); reg.setPrice(track, 569_999);
    }

    function testAddPartExistingOwnerFreeProspectivePrice() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(101)));
        uint256 fanBefore = usdc.balanceOf(fan);
        // 57 -> 67 minutes; creator raises prospective price to $2.
        vm.prank(artist);
        uint256 idx = reg.addPart(track, bytes32(uint256(2)), MediaType.WAV, "https://cdn.example/b.boltenc", 10, 2_000_000, 1_000_000, false);
        require(idx == 1 && reg.partCount(track) == 2, "appended in order");
        require(reg.workMinutes(track) == 67 && reg.workVersion(track) == 2, "67min v2");
        require(reg.priceFloor(track) == 670_000, "floor follows minutes");
        require(usdc.balanceOf(fan) == fanBefore, "existing owner charged nothing");
        require(reg.ownerOf(1) == fan && reg.canPlay(1, fan), "same token plays");
        require(reg.tokenMintPrice(1) == 570_000, "snapshot untouched");
        // New mint pays the new prospective price.
        (uint256 a, uint256 t, uint256 tot) = reg.quoteMint(other, track, 1);
        require(a == 2_000_000 && t == 10_000 && tot == 2_010_000, "new price quote");
        vm.prank(other); reg.mintCopy(track, 2, tot, bytes32(uint256(102)));
        require(reg.tokenMintPrice(2) == 2_000_000, "new snapshot");
        // Creator-order sequence page.
        (bytes32[] memory hashes,,,, uint256 next) = reg.partsPage(track, 0, 100);
        require(hashes.length == 2 && hashes[0] == bytes32(uint256(1))
            && hashes[1] == bytes32(uint256(2)) && next == 2, "creator order");
    }

    function testAddPartGuards() public {
        vm.prank(fan); vm.expectRevert(); // creator only
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // duplicate content
        reg.addPart(track, bytes32(uint256(1)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // zero duration
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 0, 670_000, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // price below new floor
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 669_999, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // plain media URI
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.mp3", 10, 670_000, 1_000_000, false);
        require(reg.partCount(track) == 1 && reg.workVersion(track) == 1, "no partial add");
    }

    function testReplacePartNewestHistoryNoSilentDeletion() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(201)));
        vm.prank(artist);
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false);
        uint256 fanBefore = usdc.balanceOf(fan);
        // Replace part 1: 10 -> 13 minutes, price stays at floor $0.70.
        vm.prank(artist);
        reg.replacePart(track, 1, bytes32(uint256(3)), MediaType.MP4, "https://cdn.example/c.boltenc", 13, 700_000, 1_000_000, false);
        (bytes32 h, MediaType mt,, uint256 dur, uint256 ver,) = reg.getPart(track, 1);
        require(h == bytes32(uint256(3)) && mt == MediaType.MP4 && dur == 13 && ver == 3, "newest");
        require(reg.workMinutes(track) == 70 && reg.workVersion(track) == 3, "70min v3");
        require(usdc.balanceOf(fan) == fanBefore && reg.canPlay(1, fan), "owner free, plays");
        // Old hash remains claimed forever: cannot re-register or re-add it.
        require(reg.trackByContent(bytes32(uint256(2))) == track, "old hash retained");
        vm.prank(other); vm.expectRevert();
        reg.createTrack(450_000, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/d.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 45, false, 1000000);
        vm.prank(artist); vm.expectRevert();
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/d.boltenc", 1, 710_000, 1_000_000, false);
        // No delete selector exists.
        (bool okDel,) = address(reg).call(abi.encodeWithSignature(
            "deletePart(uint256,uint256)", track, 1));
        require(!okDel, "no deletePart");
        (bool okRem,) = address(reg).call(abi.encodeWithSignature(
            "removePart(uint256,uint256)", track, 1));
        require(!okRem, "no removePart");
    }

    function testReplaceGuardsAndGenesisSync() public {
        vm.prank(fan); vm.expectRevert();
        reg.replacePart(track, 0, bytes32(uint256(9)), MediaType.MP3, "https://cdn.example/z.boltenc", 57, 570_000, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // bad index
        reg.replacePart(track, 5, bytes32(uint256(9)), MediaType.MP3, "https://cdn.example/z.boltenc", 57, 570_000, 1_000_000, false);
        vm.prank(artist); vm.expectRevert(); // total below 45
        reg.replacePart(track, 0, bytes32(uint256(9)), MediaType.MP3, "https://cdn.example/z.boltenc", 44, 450_000, 1_000_000, false);
        // Replace genesis: getTrack legacy fields follow the newest part 0.
        vm.prank(artist);
        reg.replacePart(track, 0, bytes32(uint256(9)), MediaType.WAV, "https://cdn.example/z.boltenc", 60, 600_000, 1_000_000, false);
        (, uint256 price, bytes32 ch, MediaType mt, string memory uri,,,,,,,) =
            reg.getTrack(track);
        require(price == 600_000 && ch == bytes32(uint256(9)) && mt == MediaType.WAV, "genesis sync");
        require(keccak256(bytes(uri)) == keccak256(bytes("https://cdn.example/z.boltenc")), "uri sync");
        require(reg.trackByContent(bytes32(uint256(1))) == track, "old genesis retained");
    }

    function testSampleTracklistHistoryCreatorPaysStorage() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(301)));
        uint256 fanBefore = usdc.balanceOf(fan);
        uint256 artistBefore = usdc.balanceOf(artist);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        // 5B: sample update, same URI path, new hash binds new preview.
        vm.prank(artist);
        reg.setSample(track, "https://cdn.example/s.boltenc",
            bytes32(uint256(77)), 1_000_000_000); // 1 GB -> $0.45/yr unified
        require(reg.sampleHashOf(track) == bytes32(uint256(77)), "sample hash");
        require(reg.workVersion(track) == 2, "sample version");
        // 6B: tracklist update with history; cover already 9A.
        vm.prank(artist);
        reg.setTracklist(track, "https://cdn.example/list.txt", 1_000_000);
        require(keccak256(bytes(reg.tracklistOf(track)))
            == keccak256(bytes("https://cdn.example/list.txt")), "tracklist");
        require(reg.workVersion(track) == 3, "tracklist version");
        // 7A + residuals 3/4: creator escrowed 450_000 + 10_000 in
        // ledger; fan/owner paid nothing; treasury gets nothing instant.
        require(usdc.balanceOf(fan) == fanBefore, "owner pays no storage");
        require(artistBefore - usdc.balanceOf(artist) == 460_000, "creator pays escrow");
        require(usdc.balanceOf(treasury) == treasuryBefore, "no instant treasury storage");
        require(reg.storageBytesOf(track) == 1_002_000_000, "bytes recorded");
        require(reg.storagePaidOf(track) == 470_000, "paid recorded incl genesis min");
        require(reg.quoteStorage(1) == 10_000, "quote min $0.01 parity");
        require(reg.quoteStorage(1_000_000_000) == 450_000, "quote 1GB yr");
        // Guards: non-creator, same sample, same tracklist, zero bytes.
        vm.prank(fan); vm.expectRevert();
        reg.setSample(track, "https://cdn.example/s2.boltenc", bytes32(uint256(78)), 1);
        vm.prank(artist); vm.expectRevert();
        reg.setSample(track, "https://cdn.example/s.boltenc", bytes32(uint256(77)), 1);
        vm.prank(artist); vm.expectRevert();
        reg.setTracklist(track, "https://cdn.example/list.txt", 1);
        vm.prank(artist); vm.expectRevert();
        reg.setTracklist(track, "https://cdn.example/list2.txt", 0);
        vm.prank(artist); vm.expectRevert(); // plain sample URI
        reg.setSample(track, "https://cdn.example/s.mp3", bytes32(uint256(79)), 1);
        require(reg.workVersion(track) == 3, "no partial update");
    }

    function testAddPartCreatorPaysStorage() public {
        uint256 artistBefore = usdc.balanceOf(artist);
        vm.prank(artist);
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 500_000_000, false);
        require(artistBefore - usdc.balanceOf(artist) == 225_000, "0.5GB yr $0.225");
        require(reg.storagePaidOf(track) == 235_000, "recorded incl genesis min");
    }

    // 8A same WOTS / 9A recipient future / 10A entry permanent:
    // additions ride the same token+line, a gift recipient gains
    // future parts, entry status survives growth.
    function testSameWotsRecipientFutureEntryPermanent() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(401)));
        reg.setEntryGate(track);
        require(reg.canEnter(fan), "entry before growth");
        vm.prank(artist);
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false);
        require(reg.tokenWotsPkHash(1) == bytes32(uint256(401)), "same WOTS line");
        require(reg.canPlay(1, fan) && reg.canEnter(fan), "plays + entry after add");
        // Gift to other (send fee approved), then grow again: recipient
        // gains the future part on the same copy.
        vm.prank(fan); reg.sendCopy(1, other);
        vm.prank(artist);
        reg.addPart(track, bytes32(uint256(3)), MediaType.MP3, "https://cdn.example/c.boltenc", 10, 770_000, 1_000_000, false);
        require(reg.ownerOf(1) == other && reg.partCount(track) == 3, "recipient future");
    }

    // 11A+C explicit on-only + per-part labels; 15A no part limit.
    function testExplicitOnOnlyPartLabelsNoPartLimit() public {
        for (uint256 i = 0; i < 6; i++) {
            vm.prank(artist);
            reg.addPart(track, bytes32(uint256(10 + i)), MediaType.MP3, "https://cdn.example/p.boltenc", 1, 630_000 + i * 10_000, 1_000_000, false);
        }
        require(reg.partCount(track) == 7, "no part cap");
        vm.prank(artist); reg.setPartExplicit(track, 3);
        require(reg.partExplicitOf(track, 3) && reg.explicitOf(track), "part+work explicit");
        require(!reg.partExplicitOf(track, 0), "other parts unlabelled");
        vm.prank(artist); vm.expectRevert(); reg.setExplicit(track, false);
        vm.prank(fan); vm.expectRevert(); reg.setPartExplicit(track, 0);
    }

    // 12A attest every part once attestor set; 13B freeze stops
    // sales/updates, never owned playback.
    function testAttestEveryPartAndFreezeSalesOnly() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(501)));
        uint256 pk = 0xA77E57;
        reg.setBindingAttestor(vm.addr(pk));
        vm.prank(artist); vm.expectRevert(); // plain add blocked
        reg.addPart(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false);
        uint256 expiry = block.timestamp + 600;
        bytes32 bh = keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist,
            bytes32(uint256(2)), keccak256(bytes("https://cdn.example/b.boltenc")),
            uint8(MediaType.MP3)));
        bytes32 digest = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode("BAV-PART-ATTEST-v1", bh, track,
                type(uint256).max, 10, 1_000_000, false, block.chainid,
                address(reg), expiry))));
        (uint8 v, bytes32 r, bytes32 sigS) = vm.sign(pk, digest);
        bytes memory sig = abi.encodePacked(r, sigS, v);
        vm.prank(artist);
        reg.addPartAttested(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false, expiry, sig);
        require(reg.partCount(track) == 2, "attested part added");
        vm.prank(artist); vm.expectRevert(); // single-use
        reg.addPartAttested(track, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/b.boltenc", 10, 670_000, 1_000_000, false, expiry, sig);
        // 13B emergency freeze: sales + living updates stop, play stays.
        reg.freezeTrack(track, true, bytes32(uint256(99)));
        require(reg.canPlay(1, fan), "owned playback survives freeze");
        vm.prank(other); vm.expectRevert();
        reg.mintCopy(track, 2, 680_000, bytes32(uint256(502)));
        vm.prank(artist); vm.expectRevert();
        reg.setSample(track, "https://cdn.example/s2.boltenc",
            bytes32(uint256(88)), 1_000_000);
    }

    function _sign(uint256 pk, bytes32 inner) internal returns (bytes memory) {
        bytes32 digest = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32", inner));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    // 12A extended: sample/tracklist plain paths revert once attestor
    // set; attested variants bind hash/URI/storageBytes, single-use.
    // V1 genesis attestation binds the V1 id (no cross-claim replay).
    function testAttestedSampleTracklistAndV1Binding() public {
        uint256 pk = 0xA77E57;
        reg.setBindingAttestor(vm.addr(pk));
        uint256 expiry = block.timestamp + 600;
        vm.prank(artist); vm.expectRevert();
        reg.setSample(track, "https://cdn.example/s2.boltenc",
            bytes32(uint256(88)), 1);
        vm.prank(artist); vm.expectRevert();
        reg.setTracklist(track, "https://cdn.example/l.txt", 1);
        bytes memory sig = _sign(pk, keccak256(abi.encode(
            "BAV-UPDATE-ATTEST-v1", bytes32("SAMPLE"), artist, track,
            bytes32(uint256(88)),
            keccak256(bytes("https://cdn.example/s2.boltenc")),
            uint256(1_000_000), block.chainid, address(reg), expiry)));
        vm.prank(artist);
        reg.setSampleAttested(track, "https://cdn.example/s2.boltenc",
            bytes32(uint256(88)), 1_000_000, expiry, sig);
        require(reg.sampleHashOf(track) == bytes32(uint256(88)), "attested sample");
        vm.prank(artist); vm.expectRevert(); // single-use
        reg.setSampleAttested(track, "https://cdn.example/s2.boltenc",
            bytes32(uint256(88)), 1_000_000, expiry, sig);
        bytes memory sig2 = _sign(pk, keccak256(abi.encode(
            "BAV-UPDATE-ATTEST-v1", bytes32("TRACKLIST"), artist, track,
            keccak256(bytes("https://cdn.example/l.txt")),
            keccak256(bytes("https://cdn.example/l.txt")),
            uint256(1_000_000), block.chainid, address(reg), expiry)));
        vm.prank(artist);
        reg.setTracklistAttested(track, "https://cdn.example/l.txt",
            1_000_000, expiry, sig2);
        require(keccak256(bytes(reg.tracklistOf(track)))
            == keccak256(bytes("https://cdn.example/l.txt")), "attested tracklist");
        // V1 claim: attestation for v1 id 7 cannot claim id 8.
        bytes32 bh = keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist,
            bytes32(uint256(70)),
            keccak256(bytes("https://cdn.example/v1.boltenc")),
            uint8(MediaType.MP3)));
        bytes memory vsig = _sign(pk, keccak256(abi.encode(
            "BAV-V1-GENESIS-v1", uint256(7), bh, uint256(570_000),
            uint256(57), keccak256(bytes("https://cdn.example/s.boltenc")), bytes32(uint256(0x5A17)),
            keccak256(bytes(COVER)), false, uint256(1000000), block.chainid, address(reg), expiry)));
        vm.prank(artist); vm.expectRevert(); // wrong V1 id
        reg.claimV1GenesisAttested(8, 570_000, bytes32(uint256(70)), MediaType.MP3, "https://cdn.example/v1.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000, expiry, vsig);
        vm.prank(artist);
        uint256 id = reg.claimV1GenesisAttested(7, 570_000, bytes32(uint256(70)), MediaType.MP3, "https://cdn.example/v1.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000, expiry, vsig);
        require(id != 0, "v1 attested claim");
    }

    // 16A V1 genesis once; 19C creator transfer propose/accept;
    // 20B no complete/finalize selector exists.
    function testV1GenesisCreatorTransferNoComplete() public {
        vm.prank(artist);
        uint256 id = reg.claimV1Genesis(7, 570_000, bytes32(uint256(70)), MediaType.MP3, "https://cdn.example/v1.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000);
        require(reg.partCount(id) == 1, "v1 genesis part0");
        vm.prank(artist); vm.expectRevert();
        reg.claimV1Genesis(7, 570_000, bytes32(uint256(71)), MediaType.MP3, "https://cdn.example/v1b.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER, 57, false, 1000000);
        // 19C: propose to a multisig-style address, only it can accept.
        address multisig = address(0x1234);
        usdc.mint(multisig, 100_000_000);
        vm.prank(multisig); usdc.approve(address(reg), type(uint256).max); vm.prank(multisig); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(fan); vm.expectRevert();
        reg.proposeCreatorTransfer(track, multisig);
        vm.prank(artist); reg.proposeCreatorTransfer(track, multisig);
        vm.prank(fan); vm.expectRevert(); reg.acceptCreatorTransfer(track);
        vm.prank(multisig); reg.acceptCreatorTransfer(track);
        (address _a,,,,,,,,,,,) = reg.getTrack(track); require(_a == multisig, "creator transferred");
        vm.prank(artist); vm.expectRevert(); // old creator locked out
        reg.setTracklist(track, "https://cdn.example/l.txt", 1_000_000);
        vm.prank(multisig);
        reg.setTracklist(track, "https://cdn.example/l.txt", 1_000_000);
        // 20B living forever: no complete/finalize/close selector.
        string[3] memory sels = ["completeWork(uint256)",
            "finalizeWork(uint256)", "closeWork(uint256)"];
        for (uint256 i = 0; i < 3; i++) {
            (bool ok,) = address(reg).call(
                abi.encodeWithSignature(sels[i], track));
            require(!ok, "no complete state");
        }
    }
}
