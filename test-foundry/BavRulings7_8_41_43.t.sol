// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmP {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
}

/// Rulings 7-8 reserve auto-pay, 42A governance timelocks.
/// (41C/43A are app/policy, JS-tested in bav-policy-rulings.)
contract BavRulings7_8_41_43Test {
    VmP vm = VmP(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address treasury = address(0x7);
    address keeper = address(0x6E); bytes32 ch = bytes32(uint256(0x57));

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000, 10_000, 10_000, 10_000, 10_000), 450_000); ledger.setRegistry(address(reg));
        usdc.mint(artist, 10_000_000);
        vm.prank(artist); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(artist); ledger.prepay(ch, 1000, 1); // 1000 units, 1 year
    }

    // 7-8: auto-pay only when due, only with payer opt-in, exact quote,
    // never breaching the 0.50 USDC reserve floor; funds stay in wallet
    // until due (no custody).
    function test78AutoRenewDueOptInReserveFloor() public {
        // Not opted in + not due: keeper cannot pull.
        vm.prank(keeper); vm.expectRevert(); ledger.autoRenew(ch, 1);
        vm.prank(artist); ledger.setAutoRenew(true);
        // Opted in but not due yet: still cannot pull early.
        vm.prank(keeper); vm.expectRevert(); ledger.autoRenew(ch, 1);
        uint256 balBefore = usdc.balanceOf(artist);
        vm.warp(block.timestamp + 366 days); // yearly storage due
        // Keeper cannot pull 100 years against the allowance at once.
        vm.prank(keeper); vm.expectRevert(); ledger.autoRenew(ch, 100);
        vm.prank(keeper); ledger.autoRenew(ch, 1);
        require(usdc.balanceOf(artist) == balBefore - 10_000, "exact quote pulled at due");
        (, , , uint256 paidUntil, , , , , , , ) = ledger.entries(ch);
        require(paidUntil > block.timestamp + 364 days, "renewed a year");
        // Reserve floor: drain artist to exactly floor+quote -> revert.
        vm.warp(paidUntil + 1);
        uint256 bal = usdc.balanceOf(artist);
        vm.prank(artist); usdc.transfer(treasury, bal - 510_000);
        // balance 510_000, quote 10_000 -> post-pay 500_000 = floor, not above
        vm.prank(keeper); vm.expectRevert(); ledger.autoRenew(ch, 1);
        // Top up 1 unit above -> auto-pay succeeds, floor preserved.
        usdc.mint(artist, 1);
        vm.prank(keeper); ledger.autoRenew(ch, 1);
        require(usdc.balanceOf(artist) == 500_001, "reserve floor preserved");
        // Opt-out stops it even when due.
        vm.prank(artist); ledger.setAutoRenew(false);
        (, , , paidUntil, , , , , , , ) = ledger.entries(ch);
        vm.warp(paidUntil + 1);
        usdc.mint(artist, 10_000_000);
        vm.prank(keeper); vm.expectRevert(); ledger.autoRenew(ch, 1);
    }

    // 42A: rotations timelocked after deploy wiring (registry attestor,
    // ledger attestor/payee/pricing); execute before eta reverts.
    function test42GovernanceRotationsTimelocked() public {
        reg.setBindingAttestor(address(0xB1)); // deploy wiring
        reg.setBindingAttestor(address(0xB2)); // rotation proposal
        require(reg.bindingAttestor() == address(0xB1), "not instant");
        vm.expectRevert(); reg.executeBindingAttestorRotation();
        vm.warp(block.timestamp + 2 days);
        reg.executeBindingAttestorRotation();
        require(reg.bindingAttestor() == address(0xB2), "rotated after delay");

        ledger.setAttestor(address(0xC1));
        ledger.setAttestor(address(0xC2));
        require(ledger.attestor() == address(0xC1), "ledger attestor not instant");
        vm.expectRevert(); ledger.executeAttestorRotation();
        ledger.setEarnedPayee(address(0xD1)); // deploy wiring
        ledger.setEarnedPayee(address(0xD2)); // rotation
        require(ledger.earnedPayee() == address(0xD1), "payee not instant");
        vm.expectRevert(); ledger.setPricing(2, 30 days); // grace locked 90d
        vm.expectRevert(); ledger.setPricing(451, 90 days); // price pinned 450 (fix 5)
        ledger.setPricing(450, 90 days);
        require(ledger.pricePerMbYear() == 450, "pricing not instant");
        vm.expectRevert(); ledger.executePricing();
        vm.warp(block.timestamp + 2 days);
        ledger.executeAttestorRotation();
        ledger.executeEarnedPayeeRotation();
        ledger.executePricing();
        require(ledger.attestor() == address(0xC2), "attestor rotated");
        require(ledger.earnedPayee() == address(0xD2), "payee rotated");
        require(ledger.pricePerMbYear() == 450 && ledger.graceSeconds() == 90 days,
            "pricing executed after delay");
    }
}
