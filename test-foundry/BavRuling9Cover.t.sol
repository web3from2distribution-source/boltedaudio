// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface Vm9 {
    function prank(address) external;
    function expectRevert() external;
    function expectEmit(bool,bool,bool,bool,address) external;
    function warp(uint256) external;
}

/// Ruling 9A: cover is presentation only, never rights or unlock.
/// Artist may fix cover art any time; ONLY coverURI changes. Every
/// change (genesis included) appends immutable CoverChanged history:
/// old/new cover hash + creator, log block time = change time.
contract BavRuling9CoverTest {
    Vm9 vm = Vm9(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address treasury = address(0x7);
    uint256 track;
    string constant COVER0 = "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";
    string constant COVER1 = "https://cdn.example/cover/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.jpg";
    string constant COVER2 = "https://cdn.example/cover/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc.webp";
    event CoverChanged(uint256 indexed trackId, address indexed creator,
        bytes32 oldCoverHash, bytes32 newCoverHash, string newCoverURI);

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        address[2] memory who = [artist, fan];
        for (uint256 i = 0; i < 2; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570_000, bytes32(uint256(0x9)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER0, 57, false, 1000000);
    }
    function _hash(string memory uri) internal pure returns (bytes32) {
        return keccak256(bytes(uri));
    }

    function testGenesisHistoryAndChain() public {
        // Genesis: old hash is zero, creator is the artist.
        vm.expectEmit(true, true, false, true, address(reg));
        emit CoverChanged(2, artist, bytes32(0), _hash(COVER1), COVER1);
        vm.prank(artist);
        uint256 t2 = reg.createTrack(570_000, bytes32(uint256(0x99)), MediaType.MP3, "https://cdn.example/b.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), COVER1, 57, false, 1000000);
        require(t2 == 2, "second track");

        // Chain: each change names the exact previous cover hash.
        vm.warp(1_800_000_000);
        vm.expectEmit(true, true, false, true, address(reg));
        emit CoverChanged(track, artist, _hash(COVER0), _hash(COVER1), COVER1);
        vm.prank(artist); reg.setCover(track, COVER1, 100000);
        vm.warp(1_800_100_000);
        vm.expectEmit(true, true, false, true, address(reg));
        emit CoverChanged(track, artist, _hash(COVER1), _hash(COVER2), COVER2);
        vm.prank(artist); reg.setCover(track, COVER2, 100000);
        (,,,,,, string memory cover,,,,,) = reg.getTrack(track);
        require(_hash(cover) == _hash(COVER2), "current cover is last in chain");
        require(reg.nextTrackId() - 1 == 2, "cover change is not a new edition");
    }

    function testPresentationOnlyRightsUntouched() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(901)));
        vm.prank(fan); reg.pinForSale(1, 570_000);
        reg.setEntryGate(track); // test contract is owner
        require(reg.canPlay(1, fan) && reg.canEnter(fan), "play+enter before");
        uint256 nextBefore = reg.nextTokenId();

        vm.prank(artist); reg.setCover(track, COVER1, 100000);

        (address a, uint256 price, bytes32 ch,, string memory media, string memory sample,
            string memory cover, bytes32 bh, bool att, bool fr, bool de, bool ex) = reg.getTrack(track);
        require(a == artist && price == 570_000 && ch == bytes32(uint256(0x9)), "artist/price/content same");
        require(_hash(media) == _hash("https://cdn.example/a.boltenc"), "media URI same");
        require(_hash(sample) == _hash("https://cdn.example/s.boltenc"), "sample URI same");
        require(_hash(cover) == _hash(COVER1), "only cover changed");
        require(bh != bytes32(0) && !att && !fr && !de && ex, "binding/flags same");
        require(reg.ownerOf(1) == fan && reg.tokenMintPrice(1) == 570_000, "copy+snapshot same");
        require(reg.tokenWotsPkHash(1) == bytes32(uint256(901)), "anchor same");
        (, uint256 pinPrice, bool active) = reg.pins(1);
        require(active && pinPrice == 570_000, "pin same");
        require(reg.canPlay(1, fan) && reg.canEnter(fan), "play+enter after: cover never unlocks");
        require(reg.nextTokenId() == nextBefore && reg.nextTrackId() - 1 == 1, "no remint/edition");
        (uint256 qa,, uint256 tot) = reg.quoteMint(fan, track, 1);
        require(qa == 570_000 && tot == 580_000, "quote same");
    }

    function testSetCoverGuards() public {
        vm.prank(fan); vm.expectRevert(); reg.setCover(track, COVER1, 100000); // not creator
        vm.prank(artist); vm.expectRevert(); reg.setCover(999, COVER1, 100000); // missing
        vm.prank(artist); vm.expectRevert(); reg.setCover(track, "", 100000); // cover required
        vm.prank(artist); vm.expectRevert(); reg.setCover(track, "https://cdn.example/c.boltenc", 100000);
        vm.prank(artist); vm.expectRevert(); reg.setCover(track, "ftp://cdn.example/c.png", 100000);
        vm.prank(artist); vm.expectRevert(); reg.setCover(track, COVER0, 100000); // same cover, no noise
        (,,,,,, string memory cover,,,,,) = reg.getTrack(track);
        require(_hash(cover) == _hash(COVER0), "failed changes leave cover intact");
    }

    function testCoverFixWhilePausedFrozenDelisted() public {
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(902)));
        reg.freezeTrack(track, true, bytes32(uint256(1))); // owner = test contract
        vm.prank(artist); reg.delistTrack(track, true);
        reg.setPaused(true, bytes32(uint256(2)));
        // Rights-issue fix must land even with commerce fully stopped.
        vm.prank(artist); reg.setCover(track, COVER1, 100000);
        (,,,,,, string memory cover,,,,,) = reg.getTrack(track);
        require(_hash(cover) == _hash(COVER1), "cover fixed under freeze");
        require(reg.canPlay(1, fan), "owned play never revoked (10A)");
        vm.prank(fan); vm.expectRevert();
        reg.mintCopy(track, 2, 580_000, bytes32(uint256(903))); // commerce still stopped
    }
}
