// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol";
interface VmR { function prank(address) external; function expectRevert() external;
    function warp(uint256) external; }
/// Rulings 10A/11A (Mr. Redd, 2026-12-25). Local only, no deploy/gas.
/// 10A: owned playback never revoked (no incident lever anywhere);
/// storage vests linearly, committed media never deleted.
/// 11A sponsor-gas policy is Worker-side (cloudflare/worker.mjs tests);
/// on-chain, fees stay USDC-exact and separate from gas by construction.
contract BavRulings1011Test {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg;
    BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address guest = address(0x61); address treasury = address(0x7);
    uint256 track;
    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000), 450000); ledger.setRegistry(address(reg));
        BoltedCommissionCampaignsV2 camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        address[3] memory who = [artist, fan, guest];
        for (uint i = 0; i < 3; i++) { usdc.mint(who[i], 100000000);
          vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
          vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max); }
        vm.prank(artist); track = reg.createTrack(570000, bytes32(uint256(0x7A4C)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    // 10A: pause + freeze + delist ALL at once still cannot revoke an
    // owned+anchored copy's playback or entry; only new commerce stops.
    function testOwnedPlaybackNeverRevoked() public {
        reg.setEntryGate(track);
        vm.prank(fan); reg.mintCopy(track, 1, 580000, bytes32(uint256(101)));
        require(reg.canPlay(1, fan) && reg.canEnter(fan), "baseline plays");
        reg.setPaused(true, bytes32(uint256(1)));
        reg.freezeTrack(track, true, bytes32(uint256(2)));
        vm.prank(artist); reg.delistTrack(track, true);
        require(reg.canPlay(1, fan) && reg.canPlayReason(1, fan) == 0,
          "10A owned playback survives pause+freeze+delist");
        require(reg.canEnter(fan), "10A paid entry survives all three");
        vm.prank(guest); vm.expectRevert();
        reg.mintCopy(track, 2, 580000, bytes32(uint256(102))); // commerce stops
    }
    // 10A storage: vesting conserved through expiry; ExportOnly after
    // grace, committed media still never sweepable/deletable.
    function testStorageVestingThroughExpiry() public {
        bytes32 ch = bytes32(uint256(0xBEEF));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        ledger.setAttestor(address(this));
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        require(!ledger.sweepAllowed(ch), "committed never sweep");
        vm.warp(block.timestamp + 365 days + 91 days); // past paid+grace
        require(ledger.refreshState(ch) == BavStorageLedger.State.ExportOnly,
          "expiry is ExportOnly, not deletion");
        require(!ledger.sweepAllowed(ch), "10A never delete after expiry");
        require(ledger.unearnedOf(ch) == 0, "fully vested at expiry");
        uint256 b = usdc.balanceOf(address(this));
        ledger.claimEarned(ch);
        require(usdc.balanceOf(address(this)) - b == 10_000, "earned claimed in full");
        vm.expectRevert(); ledger.claimEarned(ch); // no double claim
    }
}
