// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BavStorageAndIdentity.sol";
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
        ledger.setPricing(900, 90 days);
        vm.warp(block.timestamp + 2 days + 1);
        ledger.executePricing();
        require(ledger.quotePrepay(30_000_000, 1) == 27_000, "new price");
        require(ledger.quotePrepayFor(ch, 30_000_000, 1) == 27_000, "prospective renewal quote");
        uint256 bal = usdc.balanceOf(artist);
        vm.prank(artist); ledger.prepay(ch, 30_000_000, 1);
        require(usdc.balanceOf(artist) == bal - 27_000, "renewal uses current price");
    }
}
