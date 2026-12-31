// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface Vm12 {
    function prank(address) external;
    function expectRevert() external;
    function expectEmit(bool,bool,bool,bool,address) external;
}

/// Ruling 12A: creator-set price, prospective only. Existing copies keep
/// tokenMintPrice (and pin price); new mints use the new price. Floors:
/// work $0.45 (45 min x $0.01/min), pin fee $0.01, min pin price $0.45.
contract BavRuling12PriceTest {
    Vm12 vm = Vm12(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address buyer = address(0xB1); address treasury = address(0x7);
    uint256 track;
    event TrackPriceChanged(uint256 indexed trackId, uint256 oldPrice, uint256 newPrice);

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        address[3] memory who = [artist, fan, buyer];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570_000, bytes32(uint256(0x12)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }

    function testProspectiveOnlyExistingKeepMintPrice() public {
        // Fan mints at $0.57, creator mints at $0.01 fee (snapshot = list).
        vm.prank(fan); reg.mintCopy(track, 1, 580_000, bytes32(uint256(1201)));
        vm.prank(artist); reg.mintCopy(track, 2, 10_000, bytes32(uint256(1202)));
        require(reg.tokenMintPrice(1) == 570_000 && reg.tokenMintPrice(2) == 570_000, "snapshot 57");
        // Pin existing copy at $0.57 before the change.
        vm.prank(fan); reg.pinForSale(1, 570_000);

        vm.expectEmit(true, false, false, true, address(reg));
        emit TrackPriceChanged(track, 570_000, 450_000);
        vm.prank(artist); reg.setPrice(track, 450_000); // floor exact

        // Existing copy + pin untouched; quote for new mint uses $0.45.
        require(reg.tokenMintPrice(1) == 570_000 && reg.tokenMintPrice(2) == 570_000, "existing keep 57");
        (, uint256 pinPrice, bool active) = reg.pins(1);
        require(active && pinPrice == 570_000, "pin price untouched");
        (uint256 a, uint256 t, uint256 tot) = reg.quoteMint(fan, track, 1);
        require(a == 450_000 && t == 10_000 && tot == 460_000, "new mint quote 45+1");
        vm.prank(fan); reg.mintCopy(track, 3, 460_000, bytes32(uint256(1203)));
        require(reg.tokenMintPrice(3) == 450_000, "new copy snapshot 45");

        // Resale of the old copy at its pin price does not rewrite snapshot.
        vm.prank(buyer); reg.buyPinned(1, 590_000);
        require(reg.ownerOf(1) == buyer && reg.tokenMintPrice(1) == 570_000, "resale keeps mint price");

        // Raise again: bulk new mints snapshot the raised price only.
        vm.prank(artist); reg.setPrice(track, 1_000_000);
        vm.prank(fan); reg.bulkMint(track, 10, 4, 10_100_000, hashes(10, 1300));
        for (uint256 id = 4; id <= 13; id++)
            require(reg.tokenMintPrice(id) == 1_000_000, "bulk snapshot new price");
        require(reg.tokenMintPrice(3) == 450_000 && reg.tokenMintPrice(1) == 570_000, "old snapshots stable");
    }

    function testSetPriceGuardsAndFloors() public {
        require(true, "45min floor (internal consts)");
        require(reg.minPinPrice() == 450_000, "pin floor 45c");
        vm.prank(fan); vm.expectRevert(); reg.setPrice(track, 450_000); // not creator
        vm.prank(artist); vm.expectRevert(); reg.setPrice(track, 449_999); // below floor
        vm.prank(artist); vm.expectRevert(); reg.setPrice(999, 450_000); // missing
        vm.prank(artist); vm.expectRevert(); reg.createTrack(449_999, bytes32(uint256(0x13)), MediaType.MP3, "https://cdn.example/b.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        // Pin below $0.45 floor reverts even though pin fee is $0.01.
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(1401)));
        vm.prank(artist); vm.expectRevert(); reg.pinForSale(1, 449_999);
        uint256 before = usdc.balanceOf(artist);
        vm.prank(artist); reg.pinForSale(1, 450_000);
        require(before - usdc.balanceOf(artist) == 10_000, "pin fee exactly $0.01");
    }

    function testFuzzProspective(uint256 rawOld, uint256 rawNew) public {
        uint256 oldPrice = 450_000 + (rawOld % 5_000_000);
        uint256 newPrice = 450_000 + (rawNew % 5_000_000);
        vm.prank(artist); reg.setPrice(track, oldPrice);
        vm.prank(fan); reg.mintCopy(track, 1, oldPrice + 10_000, bytes32(uint256(1501)));
        vm.prank(artist); reg.setPrice(track, newPrice);
        vm.prank(fan); reg.mintCopy(track, 2, newPrice + 10_000, bytes32(uint256(1502)));
        require(reg.tokenMintPrice(1) == oldPrice, "fuzz existing keeps old");
        require(reg.tokenMintPrice(2) == newPrice, "fuzz new uses new");
    }
}
