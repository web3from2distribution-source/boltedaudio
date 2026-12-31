// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2
interface VmEP { function prank(address) external; function expectRevert() external; function warp(uint256) external; }
contract BavExodusPortTest {
    VmEP vm = VmEP(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    address artist = address(0xA1);
    function testPrepayBoundsAndProspectivePricing() public {
        MockUSDC2 usdc = new MockUSDC2();
        BavStorageLedger ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        bytes32 ch = keccak256("port");
        vm.expectRevert(); ledger.quotePrepay(0, 1);
        vm.expectRevert(); ledger.quotePrepay(1e12 + 1, 1);
        vm.expectRevert(); ledger.quotePrepay(1000, 101);
        require(ledger.quotePrepay(30_000_000, 1) == 13_500, "quote");
        usdc.mint(artist, 10_000_000);
        vm.prank(artist); usdc.approve(address(ledger), 10_000_000);
        vm.prank(artist); ledger.prepay(ch, 30_000_000, 1);
        // Fix 5 (2026-12-30): price pinned at 450 — setPricing cannot
        // move it; a different rate is a new deployment decision.
        vm.expectRevert(); ledger.setPricing(900, 90 days);
        require(ledger.quotePrepay(30_000_000, 1) == 13_500, "pinned price");
        uint256 bal = usdc.balanceOf(artist);
        vm.prank(artist); ledger.prepay(ch, 30_000_000, 1);
        require(usdc.balanceOf(artist) == bal - 13_500, "renewal pinned price");
    }
}
