// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import {BavStorageLedger} from "../contracts/v2/BavStorageAndIdentity.sol";
import {MockUSDC2} from "./BavStorageRuling5High.t.sol";
interface VmM { function prank(address) external; function warp(uint256) external; function expectRevert() external; function expectEmit(bool,bool,bool,bool,address) external; }
contract BavMedium41To64Test {
 VmM vm = VmM(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
 MockUSDC2 usdc; BavStorageLedger ledger;
 address artist = address(0xA11CE); address fan = address(0xFA7);
 address treasury = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
 event NeverDeleteReserveSpent(bytes32 indexed h, address indexed to, uint256 amount);
 function setUp() public {
  usdc = new MockUSDC2(); ledger = new BavStorageLedger(address(usdc), 20000, 90 days);
  vm.prank(treasury); ledger.setAttestor(address(this));
  usdc.mint(artist, 100000000); usdc.mint(fan, 100000000);
  vm.prank(artist); usdc.approve(address(ledger), type(uint256).max);
  vm.prank(fan); usdc.approve(address(ledger), type(uint256).max);
 }
 function testQuoteLockedAndBounds() public {
  bytes32 ch = bytes32(uint256(4101));
  uint256 q0 = ledger.quotePrepayFor(ch, 1000, 1);
  require(q0 == ledger.quotePrepay(1000, 1), "43 unlocked");
  vm.prank(artist); ledger.prepay(ch, 1000, 1);
  require(ledger.quotePrepayFor(ch, 1000, 1) == q0, "43 locked");
  vm.expectRevert(); ledger.quotePrepay(1000, 101);
  vm.expectRevert(); ledger.quotePrepayFor(ch, 1000000000001, 1);
  vm.prank(artist); vm.expectRevert(); ledger.prepay(ch, 1000, 101);
 }
 function testSponsorLatestWins() public {
  bytes32 ch = bytes32(uint256(4401));
  vm.prank(artist); ledger.prepay(ch, 1000, 1);
  require(ledger.sponsorOf(ch) == address(0), "44 no sponsor yet");
  vm.prank(fan); vm.expectRevert(); ledger.prepay(ch, 1000, 1);
 }
 function testReserveSpendEvent() public {
  bytes32 ch = bytes32(uint256(4501));
  vm.prank(fan); ledger.fundNeverDeleteReserve(ch, 5000);
  vm.expectEmit(true, true, false, true, address(ledger));
  emit NeverDeleteReserveSpent(ch, fan, 2000);
  vm.prank(treasury); ledger.spendNeverDeleteReserve(ch, 2000, fan);
  require(ledger.neverDeleteReserve(ch) == 3000, "45 debited");
 }
 function testNeverPrepaidNotEligible() public {
  bytes32 ch = bytes32(uint256(4601));
  require(!ledger.deletionEligible(ch), "46 fresh");
  vm.warp(block.timestamp + 3650 days);
  require(!ledger.deletionEligible(ch), "46 stays");
 }
}
