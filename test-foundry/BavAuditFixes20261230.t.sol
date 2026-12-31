// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmAudit {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
}

/// Six audit fixes 2026-12-30: takeover refund, wiring deadline,
/// explicit-at-birth, genesis sample hash, pinned storage price +
/// genesis/cover charged, expiring/cancellable governance + freeze cap.
contract BavAuditFixesTest {
    VmAudit vm = VmAudit(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    BavProfileIdentity ident;
    address artist = address(0xA1); address fan = address(0xF1);
    address treasury = address(0x7); address other = address(0xB1);
    string constant COVER =
        "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";
    string constant COVER2 =
        "https://cdn.example/cover/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.png";

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000); ledger.setRegistry(address(reg));
        ident = new BavProfileIdentity();
        address[3] memory who = [artist, fan, other];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
            vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
    }
    function _create(bool explicit) internal returns (uint256) {
        vm.prank(artist);
        return reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP3,
            "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc",
            bytes32(uint256(0x5A17)), COVER, 57, explicit, 1_000_000);
    }

    function testExplicitAndSampleHashAndGenesisStorageAtBirth() public {
        uint256 before = usdc.balanceOf(artist);
        uint256 id = _create(true);
        require(reg.explicitOf(id), "explicit at birth");
        require(reg.partExplicitOf(id, 0), "part explicit at birth");
        require(reg.sampleHashOf(id) == bytes32(uint256(0x5A17)), "sample hash bound");
        require(usdc.balanceOf(artist) == before - 10_000, "genesis storage escrow 1MB min");
        require(usdc.balanceOf(address(ledger)) == 10_000, "genesis escrowed in ledger");
        require(reg.storageBytesOf(id) == 1_000_000, "genesis bytes recorded");
        vm.prank(artist); vm.expectRevert(); // zero sample hash reverts
        reg.createTrack(570_000, bytes32(uint256(2)), MediaType.MP3,
            "https://cdn.example/b.boltenc", "https://cdn.example/s.boltenc",
            bytes32(0), COVER, 57, false, 1_000_000);
        // add explicit part labels work; replace clean keeps work label
        vm.prank(artist);
        reg.addPart(id, bytes32(uint256(3)), MediaType.MP3,
            "https://cdn.example/c.boltenc", 10, 670_000, 1_000_000, true);
        require(reg.partExplicitOf(id, 1), "added part explicit");
        vm.prank(artist);
        reg.replacePart(id, 1, bytes32(uint256(4)), MediaType.MP3,
            "https://cdn.example/d.boltenc", 10, 670_000, 1_000_000, false);
        require(!reg.partExplicitOf(id, 1) && reg.explicitOf(id),
            "work label on-only after clean replace");
        // cover change charged
        before = usdc.balanceOf(artist);
        vm.prank(artist); reg.setCover(id, COVER2, 1_000_000);
        require(usdc.balanceOf(artist) == before - 10_000, "cover storage escrow 1MB min");
    }

    function testWiringDeadlineFirstSetTimelocked() public {
        reg.setBindingAttestor(address(0xA77)); // inside window: instant
        require(reg.bindingAttestor() == address(0xA77), "instant in window");
        BoltedAudioValueRegistryV2 reg2 = new BoltedAudioValueRegistryV2(
            address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000), 450_000);
        vm.warp(block.timestamp + 8 days);
        reg2.setBindingAttestor(address(0xA78)); // after window: proposal only
        require(reg2.bindingAttestor() == address(0), "no instant after deadline");
        require(reg2.pendingBindingAttestor() == address(0xA78), "timelocked proposal");
        reg2.cancelBindingAttestorProposal();
        require(reg2.pendingBindingAttestor() == address(0), "cancel works");
        ledger.setAttestor(address(0xA79)); // ledger also past deadline
        require(ledger.attestor() == address(0), "ledger no instant after deadline");
    }

    function testTakeoverRefundsUnearned() public {
        bytes32 h = bytes32(uint256(0xC1A1));
        vm.prank(artist); ledger.prepay(h, 1_000_000, 1); // 10000 min
        uint256 artistBefore = usdc.balanceOf(artist);
        vm.warp(block.timestamp + 8 days); // claim expired, ~2% earned
        vm.prank(other); ledger.prepay(h, 1_000_000, 1);
        // Residual 2 pull: no push during takeover; exact credit.
        require(usdc.balanceOf(artist) == artistBefore, "no push refund");
        require(ledger.pendingUnearnedRefund(artist) == 9_781, "unearned credited exact");
        (address payer,,,,,,,,,, uint256 claimable) = ledger.entries(h);
        require(payer == other, "takeover payer");
        require(claimable == 219, "only earned retained claimable exact");
        vm.prank(artist); ledger.withdrawUnearnedRefund();
        require(usdc.balanceOf(artist) == artistBefore + 9_781, "pull withdraw exact");
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearnedRefund();
    }

    function testStoragePricePinned() public {
        vm.expectRevert(); new BavStorageLedger(address(usdc), 451, 90 days);
        vm.expectRevert(); ledger.setPricing(451, 90 days);
        require(ledger.pricePerMbYear() == 450, "price pinned 450");
    }

    function testGovernanceExpiryCancelAndFreezeCap() public {
        uint256 id = _create(false);
        reg.freezeTrack(id, true, bytes32(uint256(9)));
        require(reg.trackFrozen(id), "frozen");
        vm.warp(block.timestamp + 31 days);
        require(!reg.trackFrozen(id), "freeze auto-expires at cap");
        vm.prank(fan); reg.mintCopy(id, 1, 580_000, bytes32(uint256(101)));
        // owner proposals expire + cancel on all three contracts
        reg.proposeOwner(other); reg.cancelOwnerProposal();
        require(reg.pendingOwner() == address(0), "registry cancel");
        ledger.proposeOwner(other);
        vm.warp(block.timestamp + 8 days);
        vm.prank(other); vm.expectRevert(); ledger.acceptOwnership();
        ledger.cancelOwnerProposal();
        ident.proposeOwner(other); ident.cancelOwnerProposal();
        vm.prank(other); vm.expectRevert(); ident.acceptOwnership();
    }
}
