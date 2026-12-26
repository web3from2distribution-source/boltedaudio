// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmR { function prank(address) external; function expectRevert() external; }

/// Exodus residuals: entryKeyToken/entryStatus are O(1) indexed views,
/// correct through mint (incl. before gate set), gift, anchor, revoke,
/// re-anchor, anchored buy and send-away, with a large holder library.
contract BavExodusResidualsTest {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg;
    address artist = address(0xA1); address fan = address(0xF1);
    address guest = address(0x61); address treasury = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27; // CREATOR pinned
    uint256 entryTrack; uint256 otherTrack;

    function setUp() public {
        usdc = new MockUSDC2();
        reg = new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000);
        address[3] memory who = [artist, fan, guest];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            if (who[i] != guest) { vm.prank(who[i]); reg.createAccount(); } vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); // guest starts profile-less for entryStatus 3, registers in test
        }
        vm.prank(artist);
        entryTrack = reg.createTrack(570_000, bytes32(uint256(0xE1)), MediaType.MP4,
            "https://cdn.example/e.boltenc", "https://cdn.example/es.boltenc",
            "https://cdn.example/ec.png");
        vm.prank(artist);
        otherTrack = reg.createTrack(570_000, bytes32(uint256(0xE2)), MediaType.MP3,
            "https://cdn.example/o.boltenc", "https://cdn.example/os.boltenc",
            "https://cdn.example/oc.png");
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }

    function testEntryIndexPreGateMintAndTransitions() public {
        // Fan holds a large anchored other-track library (every creation is a gateway) plus entry copies minted
        // BEFORE the gate is set: index must already be correct.
        vm.prank(fan); reg.bulkMint(otherTrack, 100, 1, 58_000_000, hashes(100, 10_000));
        vm.prank(fan); reg.bulkMint(entryTrack, 10, 101, 5_800_000, hashes(10, 20_000));
        vm.prank(0x118Fc9f45223FF1D2a0D4631E141938b2160BB27); reg.setEntryGate(entryTrack);
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan), "pre-gate holder enters");
        uint256 key = reg.entryKeyToken(fan);
        require(key >= 101 && key <= 110 && reg.tokenTrack(key) == entryTrack
            && reg.tokenWotsPkHash(key) != bytes32(0), "representative anchored entry token");
        require(reg.entryStatus(guest) == 3, "no profile");
        vm.prank(guest); reg.registerProfile();
        require(reg.entryStatus(guest) == 4 && reg.entryKeyToken(guest) == 0, "non-holder");

        // Revoke nine of ten: still holder via the tenth.
        for (uint256 id = 101; id <= 109; id++) {
            vm.prank(fan); reg.revokeAnchor(id);
            require(reg.entryStatus(fan) == 0, "one anchored key remains");
        }
        require(reg.entryKeyToken(fan) == 110, "last anchored key is representative");
        // Revoke the last entry copy: entryKeyToken clears, but every creation is a gateway, so fan's anchored other-track library still enters.
        vm.prank(fan); reg.revokeAnchor(110);
        require(reg.entryStatus(fan) == 0 && reg.canEnter(fan)
            && reg.entryKeyToken(fan) == 0, "anchored other track still enters");
        // Re-anchor one heals.
        vm.prank(fan); reg.anchorTokenWots(105, bytes32(uint256(30_105)));
        require(reg.entryStatus(fan) == 0 && reg.entryKeyToken(fan) == 105, "re-anchor heals");
        // Re-anchor same line again: no double-count corruption.
        vm.prank(fan); reg.anchorTokenWots(105, bytes32(uint256(30_105)));
        vm.prank(fan); reg.revokeAnchor(105);
        require(reg.entryStatus(fan) == 0 && reg.entryKeyToken(fan) == 0, "same-line re-anchor did not double count; other track enters");

        // Gift an unanchored entry copy: fan still 0 via anchored other track, guest 5 until anchor.
        vm.prank(fan); reg.sendCopy(101, guest);
        require(reg.entryStatus(fan) == 0 && reg.entryStatus(guest) == 5, "fan via other track, gift pending for guest");
        vm.prank(guest); reg.anchorTokenWots(101, bytes32(uint256(30_101)));
        require(reg.entryStatus(guest) == 0 && reg.entryKeyToken(guest) == 101, "guest anchored");
        // Anchored send-away: guest drops to non-holder (no other entry copy).
        vm.prank(guest); reg.sendCopy(101, fan);
        require(reg.entryStatus(guest) == 4 && reg.entryKeyToken(guest) == 0, "sent away = non-holder");
        require(reg.entryStatus(fan) == 0 && reg.entryKeyToken(fan) == 0, "received back unanchored; other track enters");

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
        BoltedAudioValueRegistryV2 reg = new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),fees,450000);
        BoltedAudioValueRegistryV2 other = new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),fees,450000);
        BoltedCommissionCampaignsV2 wrong = new BoltedCommissionCampaignsV2(address(other));
        vm.prank(0x118Fc9f45223FF1D2a0D4631E141938b2160BB27); vm.expectRevert(); reg.setCommissionRouter(address(wrong)); // treasury is CREATOR-pinned owner
        vm.prank(0x118Fc9f45223FF1D2a0D4631E141938b2160BB27); vm.expectRevert(); reg.setCommissionRouter(address(usdc)); // non-router contract
        BoltedCommissionCampaignsV2 right = new BoltedCommissionCampaignsV2(address(reg));
        vm.prank(0x118Fc9f45223FF1D2a0D4631E141938b2160BB27); reg.setCommissionRouter(address(right));
        require(reg.commissionRouter()==address(right),"bound router set");
        // rotation proposal also checked
        vm.prank(0x118Fc9f45223FF1D2a0D4631E141938b2160BB27); vm.expectRevert(); reg.setCommissionRouter(address(wrong)); // treasury is CREATOR-pinned owner
        require(reg.pendingRouter()==address(0),"wrong rotation not proposed");
    }
}
