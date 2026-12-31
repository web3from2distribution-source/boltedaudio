// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmR76 { function prank(address) external; function expectRevert() external; }

contract BavRuling76StoragePriceTest {
    VmR76 vm = VmR76(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    address artist = address(0xA1);

    function testStoragePriceIsExactly045PerGigabyteYear() public {
        MockUSDC2 usdc = new MockUSDC2();
        BavStorageLedger ledger = new BavStorageLedger(address(usdc), 450, 90 days);

        require(ledger.quotePrepay(1_000_000_000, 1) == 450_000, "1 GB-year");
        require(ledger.quotePrepay(500_000_000, 1) == 225_000, "half GB-year");
        require(ledger.quotePrepay(1_000_000_000, 2) == 900_000, "2 GB-years");
        require(ledger.quotePrepay(1, 1) == 10_000, "$0.01 annual minimum");
        require(ledger.quotePrepay(1_000_000, 2) == 20_000, "minimum applies per year");

        usdc.mint(artist, 1_000_000);
        vm.prank(artist); usdc.approve(address(ledger), 1_000_000);
        vm.prank(artist); ledger.prepay(keccak256("one-gigabyte"), 1_000_000_000, 1);
        require(usdc.balanceOf(artist) == 550_000, "exact prepay charge");
    }

    function testRoundedMegabyteAndNoRefund() public {
        MockUSDC2 usdc = new MockUSDC2();
        BavStorageLedger ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        require(ledger.quotePrepay(1_000_001, 1) == 10_000, "second MB rounded up, min applies");
        require(ledger.quotePrepay(23_000_001, 1) == 10_800, "24 MB rounded up");

        usdc.mint(artist, 20_000);
        vm.prank(artist); usdc.approve(address(ledger), 20_000);
        bytes32 contentHash = keccak256("nonrefundable");
        vm.prank(artist); ledger.prepay(contentHash, 1, 1);
        uint256 balance = usdc.balanceOf(artist);
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(contentHash);
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(contentHash, 1);
        require(usdc.balanceOf(artist) == balance, "prepay cannot be refunded");
    }
}
