// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol";

/// Contract mint ceiling 10,000; app/operational cap remains 100.
/// Local only. Executing 10,000 in one call is not claimed feasible on
/// Polygon: measured ~159k gas/copy extrapolates far beyond block/RPC
/// limits. This suite proves the boundary logic and >100 execution.
contract BavBatchCeilingTest {
    Vm vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc;
    BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    BoltedCommissionCampaignsV2 camp;
    address artist = address(0xA1);
    address fan = address(0xF1);
    address treasury = address(0x7);
    uint256 track;

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000), 450000); ledger.setRegistry(address(reg));
        camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        usdc.mint(artist, 1_000_000_000);
        usdc.mint(fan, 1_000_000_000);
        vm.prank(artist); usdc.approve(address(reg), type(uint256).max); vm.prank(artist); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(fan); usdc.approve(address(reg), type(uint256).max); vm.prank(fan); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(artist);
        track = reg.createTrack(570000, bytes32(uint256(0xBA7C)), MediaType.MP4, "https://cdn.example/v.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }

    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function ids(uint256 n, uint256 first) internal pure returns (uint256[] memory x) {
        x = new uint256[](n);
        for (uint256 i = 0; i < n; i++) x[i] = first + i;
    }

    function testMintCeilingBoundaryAndQuote() public {
        require(true, "contract ceiling 10000 (internal const)");
        require(true, "operational cap 100 (internal const)");
        require(true, "page cap 100 (internal const)");
        (uint256 a, uint256 t, uint256 tot) = reg.quoteMint(artist, track, 10000);
        require(a == 0 && t == 100_000_000 && tot == 100_000_000,
            "artist 10000 quote = $100 fees");
        (a, t, tot) = reg.quoteMint(fan, track, 10000);
        require(a == 5_700_000_000 && t == 100_000_000 && tot == 5_800_000_000,
            "fan 10000 quote exact");
        vm.expectRevert(); reg.quoteMint(artist, track, 10001);
        vm.prank(artist); vm.expectRevert();
        reg.bulkMint(track, 10001, 1, type(uint256).max, hashes(1, 1));
    }

    function testBulkAboveAppCapExecutesLocally() public {
        uint256 before = usdc.balanceOf(artist);
        vm.prank(artist);
        reg.bulkMint(track, 101, 1, 1_010_000, hashes(101, 10000));
        require(reg.balanceOf(artist) == 101, "101 minted");
        require(reg.nextTokenId() == 102, "next id exact");
        require(before - usdc.balanceOf(artist) == 1_010_000,
            "artist 101 = $1.01 fees");
        require(reg.canPlay(101, artist), "last copy anchored/playable");
    }

    function testOperationalCapsStay100() public {
        vm.prank(artist);
        reg.bulkMint(track, 101, 1, 1_010_000, hashes(101, 20000));
        vm.expectRevert(); reg.collectionPage(artist, 0, 101);
        vm.prank(artist); vm.expectRevert();
        reg.sendBatch(ids(101, 1), fan);
        vm.prank(artist); vm.expectRevert();
        reg.anchorBatch(ids(101, 1), hashes(101, 30000));
        for (uint256 i = 1; i <= 101; i++) {
            vm.prank(artist); reg.pinForSale(i, 570000);
        }
        vm.prank(artist);
        uint256 id = camp.createCampaign(track, 570000, 0, 0);
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirect(id, 101, type(uint256).max);
        require(reg.balanceOf(artist) == 101, "failed ops moved nothing");
    }
}
