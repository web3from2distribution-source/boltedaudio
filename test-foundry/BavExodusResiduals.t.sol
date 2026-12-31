// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmR { function prank(address) external; function expectRevert() external; }

/// Exodus residuals: entryKeyToken/entryStatus are O(1) indexed views,
/// correct through mint (incl. before gate set), gift, anchor, revoke,
/// re-anchor, anchored buy and send-away, with a large holder library.
contract BavExodusResidualsTest {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address guest = address(0x61); address treasury = address(0x7);
    uint256 entryTrack; uint256 otherTrack;

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        address[3] memory who = [artist, fan, guest];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        entryTrack = reg.createTrack(570_000, bytes32(uint256(0xE1)), MediaType.MP4, "https://cdn.example/e.boltenc", "https://cdn.example/es.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc.png", 57, false, 1000000);
        vm.prank(artist);
        otherTrack = reg.createTrack(570_000, bytes32(uint256(0xE2)), MediaType.MP3, "https://cdn.example/o.boltenc", "https://cdn.example/os.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd.png", 57, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }

    function testEntryIndexPreGateMintAndTransitions() public {
        // Fan holds a large non-entry library plus entry copies minted
        // BEFORE the gate is set: index must already be correct.
        vm.prank(fan); reg.bulkMint(otherTrack, 100, 1, 58_000_000, hashes(100, 10_000));
        vm.prank(fan); reg.bulkMint(entryTrack, 10, 101, 5_800_000, hashes(10, 20_000));
        reg.setEntryGate(entryTrack);
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan), "pre-gate holder enters");
        uint256 key = reg.entryKeyToken(fan);
        require(key == 1 && reg.tokenTrack(key) == otherTrack
            && reg.tokenWotsPkHash(key) != bytes32(0), "any BAV NFT representative");
        require(reg.entryStatus(guest) == 3, "no profile");
        vm.prank(guest); reg.registerProfile();
        require(reg.entryStatus(guest) == 4 && reg.entryKeyToken(guest) == 0, "non-holder");

        // Revoke all entry-track copies: still enters via other work.
        for (uint256 id = 101; id <= 110; id++) {
            vm.prank(fan); reg.revokeAnchor(id);
            require(reg.entryStatus(fan) == 0, "any anchored BAV NFT remains");
        }
        // Revoke every other-work copy too: holder-no-anchor.
        for (uint256 id = 1; id <= 100; id++) { vm.prank(fan); reg.revokeAnchor(id); }
        require(reg.entryStatus(fan) == 5 && !reg.canEnter(fan)
            && reg.entryKeyToken(fan) == 0, "all revoked = holder no anchor");
        // Re-anchor one heals.
        vm.prank(fan); reg.anchorTokenWots(105, bytes32(uint256(30_105)));
        require(reg.entryStatus(fan) == 0 && reg.entryKeyToken(fan) == 105, "re-anchor heals");
        // Re-anchor same line again: no double-count corruption.
        vm.prank(fan); reg.anchorTokenWots(105, bytes32(uint256(30_105)));
        vm.prank(fan); reg.revokeAnchor(105);
        require(reg.entryStatus(fan) == 5, "same-line re-anchor did not double count");

        // Gift an unanchored entry copy: fan still 5, guest 5 until anchor.
        vm.prank(fan); reg.sendCopy(101, guest);
        require(reg.entryStatus(fan) == 5 && reg.entryStatus(guest) == 5, "gift pending both sides");
        vm.prank(guest); reg.anchorTokenWots(101, bytes32(uint256(30_101)));
        require(reg.entryStatus(guest) == 0 && reg.entryKeyToken(guest) == 101, "guest anchored");
        // Anchored send-away: guest drops to non-holder (no other entry copy).
        vm.prank(guest); reg.sendCopy(101, fan);
        require(reg.entryStatus(guest) == 4 && reg.entryKeyToken(guest) == 0, "sent away = non-holder");
        require(reg.entryStatus(fan) == 5, "received back unanchored");

        // Anchored buy path indexes buyer immediately.
        vm.prank(fan); reg.anchorTokenWots(102, bytes32(uint256(30_102)));
        vm.prank(fan); reg.pinForSale(102, 570_000);
        vm.prank(guest); reg.buyPinnedAndAnchor(102, 590_000, bytes32(uint256(30_202)));
        require(reg.entryStatus(guest) == 0 && reg.entryKeyToken(guest) == 102, "anchored buy enters");
        // Plain buy: pending until Sync anchors.
        vm.prank(fan); reg.anchorTokenWots(103, bytes32(uint256(30_103)));
        vm.prank(fan); reg.pinForSale(103, 570_000);
        vm.prank(guest); reg.buyPinned(103, 590_000);
        require(reg.entryStatus(guest) == 0, "still holder via 102");
        vm.prank(guest); reg.revokeAnchor(102);
        require(reg.entryStatus(guest) == 5, "plain-bought copy pending, revoked other");
    }
}

contract BavRouterRegistryCheckTest {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    function testRouterMustBindThisRegistry() public {
        MockUSDC2 usdc = new MockUSDC2();
        BoltedAudioValueRegistryV2.FeeSchedule memory fees =
            BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000);
        BavStorageLedger ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        BoltedAudioValueRegistryV2 reg = new BoltedAudioValueRegistryV2(address(usdc),address(0x7), address(ledger),fees,450000);
        BoltedAudioValueRegistryV2 other = new BoltedAudioValueRegistryV2(address(usdc),address(0x7), address(ledger),fees,450000);
        BoltedCommissionCampaignsV2 wrong = new BoltedCommissionCampaignsV2(address(other));
        vm.expectRevert(); reg.setCommissionRouter(address(wrong));
        vm.expectRevert(); reg.setCommissionRouter(address(usdc)); // non-router contract
        BoltedCommissionCampaignsV2 right = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(right));
        require(reg.commissionRouter()==address(right),"bound router set");
        // rotation proposal also checked
        vm.expectRevert(); reg.setCommissionRouter(address(wrong));
        require(reg.pendingRouter()==address(0),"wrong rotation not proposed");
    }
}
