// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmResidual {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
}

/// Blacklist-capable USDC double: transfer to a blacklisted address
/// reverts (like real USDC), transferFrom from one reverts too.
contract BlacklistUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public blacklisted;
    function setBlacklist(address a, bool b) external { blacklisted[a] = b; }
    function mint(address t, uint256 a) external { balanceOf[t] += a; }
    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a; return true;
    }
    function transfer(address t, uint256 a) external returns (bool) {
        require(!blacklisted[msg.sender] && !blacklisted[t], "blacklist");
        require(balanceOf[msg.sender] >= a, "mock");
        balanceOf[msg.sender] -= a; balanceOf[t] += a; return true;
    }
    function transferFrom(address f, address t, uint256 a) external returns (bool) {
        require(!blacklisted[f] && !blacklisted[t], "blacklist");
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a, "mock");
        allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a;
        return true;
    }
}

/// Residuals 1-4 (Mr. Redd 2026-12-30, fix before deploy):
/// 1 origin-fixed floor-linear vesting (repeated settles never
///   accelerate); 2 pull-pattern unearned refund on takeover;
/// 3 registry/ledger quote parity MB-ceil/$0.01-min;
/// 4 registry storage charges escrow committed in BavStorageLedger.
contract BavResidualsTest {
    VmResidual vm = VmResidual(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist = address(0xA1); address fan = address(0xF1);
    address treasury = address(0x7); address other = address(0xB1);
    string constant COVER =
        "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury,
            address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000),
            450_000);
        ledger.setRegistry(address(reg));
        ledger.setEarnedPayee(treasury);
        address[4] memory who = [artist, fan, other, treasury];
        for (uint256 i = 0; i < 4; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max);
            vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
    }
    function _create(address who, uint256 seed, uint256 storageBytes)
        internal returns (uint256) {
        vm.prank(who);
        return reg.createTrack(570_000, bytes32(seed), MediaType.MP3,
            "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc",
            bytes32(uint256(0x5A17)), COVER, 57, false, storageBytes);
    }

    // Residual 1: settle every day for a year; cumulative claimed is
    // always exactly floor(10000 * elapsed / 365d), never ahead.
    function testVestingExactRepeatedSettles() public {
        bytes32 h = bytes32(uint256(0xE1));
        vm.prank(artist); ledger.prepay(h, 1_000_000, 1); // 10_000
        uint256 claimedTotal = 0;
        for (uint256 d = 1; d <= 365; d += 1) {
            vm.warp(block.timestamp + 86_400); // +1 day each settle
            uint256 expected = (10_000 * d) / 365;
            require(ledger.unearnedOf(h) == 10_000 - expected,
                "unearned exact each day");
            uint256 before = usdc.balanceOf(treasury);
            try ledger.claimEarned(h) {
                claimedTotal += usdc.balanceOf(treasury) - before;
            } catch {}
            require(claimedTotal == expected, "claimed exact floor-linear");
            // Same-timestamp repeat settle creates nothing.
            uint256 b2 = usdc.balanceOf(treasury);
            try ledger.claimEarned(h) {
                require(usdc.balanceOf(treasury) == b2, "repeat settle no-op");
            } catch {}
        }
        require(claimedTotal == 10_000, "fully vested exact at end");
        require(ledger.unearnedOf(h) == 0, "none unearned at end");
    }

    // Residual 1 multi-tranche: early renewal tranche is future-start
    // and earns zero until its start; first tranche exact.
    function testVestingMultiTrancheFutureRenewal() public {
        bytes32 h = bytes32(uint256(0xE2));
        vm.prank(artist); ledger.prepay(h, 1_000_000, 1);
        vm.prank(artist); ledger.prepay(h, 1_000_000, 1); // renewal yr2
        require(ledger.trancheCount(h) == 2, "two tranches");
        vm.warp(block.timestamp + 182 days);
        require(ledger.unearnedOf(h) == 5_014 + 10_000,
            "partial + future tranche unearned exact");
        uint256 before = usdc.balanceOf(treasury);
        ledger.claimEarned(h);
        require(usdc.balanceOf(treasury) - before == 4_986,
            "only first tranche earned exact");
    }

    // Residual 2: blacklisted prior payer cannot block takeover;
    // credit waits, withdrawal fails blacklisted, succeeds after.
    function testPullRefundBlacklistedPriorPayer() public {
        BlacklistUSDC busdc = new BlacklistUSDC();
        BavStorageLedger led = new BavStorageLedger(address(busdc), 450, 90 days);
        busdc.mint(artist, 1_000_000); busdc.mint(other, 1_000_000);
        vm.prank(artist); busdc.approve(address(led), type(uint256).max);
        vm.prank(other); busdc.approve(address(led), type(uint256).max);
        bytes32 h = bytes32(uint256(0xE3));
        vm.prank(artist); led.prepay(h, 1_000_000, 1);
        vm.warp(block.timestamp + 8 days);
        busdc.setBlacklist(artist, true);
        vm.prank(other); led.prepay(h, 1_000_000, 1); // takeover succeeds
        require(led.pendingUnearnedRefund(artist) == 9_781, "credit exact");
        vm.prank(artist); vm.expectRevert();
        led.withdrawUnearnedRefund(); // blacklisted: fails, credit kept
        require(led.pendingUnearnedRefund(artist) == 9_781, "credit preserved");
        // Unrelated caller cannot take it.
        vm.prank(fan); vm.expectRevert(); led.withdrawUnearnedRefund();
        busdc.setBlacklist(artist, false);
        uint256 before = busdc.balanceOf(artist);
        vm.prank(artist); led.withdrawUnearnedRefund();
        require(busdc.balanceOf(artist) == before + 9_781, "withdraw exact");
        vm.prank(artist); vm.expectRevert(); led.withdrawUnearnedRefund();
        // Committed storage: no refund credit, refundUnused reverts.
        require(led.pendingUnearnedRefund(other) == 0, "no committed credit");
        vm.expectRevert(); led.refundUnused(h);
        vm.expectRevert(); led.withdrawUnearned(h, 1);
    }

    // Residual 3: parity vectors + bounded fuzz.
    function testQuoteParityVectors() public view {
        uint256[10] memory v = [uint256(1), 999_999, 1_000_000, 1_000_001,
            22_000_000, 22_000_001, 23_000_001, 500_000_000,
            1_000_000_001, 1_000_000_000_000];
        uint256[10] memory q = [uint256(10_000), 10_000, 10_000, 10_000,
            10_000, 10_350, 10_800, 225_000, 450_450, 450_000_000];
        for (uint256 i = 0; i < 10; i++) {
            require(reg.quoteStorage(v[i]) == q[i], "registry quote vector");
            require(ledger.quotePrepay(v[i], 1) == q[i], "ledger quote vector");
        }
    }
    function testFuzzQuoteParity(uint256 b) public view {
        b = 1 + (b % 1_000_000_000_000);
        require(reg.quoteStorage(b) == ledger.quotePrepay(b, 1), "parity fuzz");
    }

    // Residual 4: genesis charge escrows committed; states/grace;
    // earned vests to treasury; sweep never allowed.
    function testEscrowGenesisCommittedGraceVesting() public {
        uint256 t0 = block.timestamp;
        uint256 ledgerBefore = usdc.balanceOf(address(ledger));
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        uint256 id = _create(artist, 0xE4, 1_000_000);
        require(usdc.balanceOf(address(ledger)) == ledgerBefore + 10_000,
            "escrowed in ledger");
        require(usdc.balanceOf(treasury) == treasuryBefore,
            "treasury nothing instant");
        require(reg.storageLedger() == address(ledger), "ledger bound");
        require(reg.storagePaidOf(id) == 10_000, "paid recorded");
        // Find escrow entry via deterministic id formula.
        bytes32 escrowId = keccak256(abi.encode("BAV-STORAGE-ESCROW-v1",
            address(reg), id, bytes32("GENESIS"), uint256(0), uint256(1_000_000)));
        (address payer, uint256 bytesStored, uint256 balance, uint256 paidUntil,
            uint256 graceUntil,, bool committed, BavStorageLedger.State state,,,) =
            ledger.entries(escrowId);
        require(payer == artist && bytesStored == 1_000_000
            && balance == 10_000 && committed, "escrow entry fields");
        require(paidUntil == t0 + 365 days, "paidUntil 1yr");
        require(graceUntil == paidUntil + 90 days, "grace 90d");
        require(state == BavStorageLedger.State.Active, "active");
        require(!ledger.sweepAllowed(escrowId), "never delete");
        // Unauthorized prepayFor + escrowId reuse revert.
        vm.prank(fan); vm.expectRevert();
        ledger.prepayFor(bytes32(uint256(0xE5)), fan, 1_000_000, 1);
        vm.prank(address(reg)); vm.expectRevert();
        ledger.prepayFor(escrowId, artist, 1_000_000, 1);
        // Grace then ExportOnly; still never sweepable.
        vm.warp(paidUntil + 1);
        require(ledger.refreshState(escrowId) == BavStorageLedger.State.Grace,
            "grace state");
        vm.warp(graceUntil + 1);
        require(ledger.refreshState(escrowId)
            == BavStorageLedger.State.ExportOnly, "export-only state");
        require(!ledger.sweepAllowed(escrowId), "never delete after grace");
        // Earned vested fully to treasury (earnedPayee).
        uint256 tb = usdc.balanceOf(treasury);
        ledger.claimEarned(escrowId);
        require(usdc.balanceOf(treasury) == tb + 10_000, "earned to treasury");
    }

    // Residual 4: creator == treasury still pays (no free self-leg).
    function testEscrowCreatorIsTreasuryPays() public {
        uint256 before = usdc.balanceOf(treasury);
        uint256 ledgerBefore = usdc.balanceOf(address(ledger));
        _create(treasury, 0xE6, 1_000_000);
        require(usdc.balanceOf(treasury) == before - 10_000,
            "creator==treasury pays escrow");
        require(usdc.balanceOf(address(ledger)) == ledgerBefore + 10_000,
            "ledger received");
    }

    // Residual 4: storage needs LEDGER allowance; registry-only
    // allowance is not enough, ledger allowance succeeds.
    function testEscrowNeedsLedgerAllowance() public {
        address noLedger = address(0xE7);
        usdc.mint(noLedger, 1_000_000);
        vm.prank(noLedger); usdc.approve(address(reg), type(uint256).max);
        vm.prank(noLedger); vm.expectRevert();
        reg.createTrack(570_000, bytes32(uint256(0xE7)), MediaType.MP3,
            "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc",
            bytes32(uint256(0x5A17)), COVER, 57, false, 1_000_000);
        vm.prank(noLedger); usdc.approve(address(ledger), 10_000);
        vm.prank(noLedger);
        uint256 id = reg.createTrack(570_000, bytes32(uint256(0xE7)),
            MediaType.MP3, "https://cdn.example/a.boltenc",
            "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)),
            COVER, 57, false, 1_000_000);
        require(id != 0 && reg.storagePaidOf(id) == 10_000,
            "ledger allowance succeeds");
    }

    // Residual 4 squat: stranger prepays the predictable escrowId;
    // registry charge still succeeds, squatter pull-credited.
    function testEscrowIdSquatCannotBlock() public {
        bytes32 escrowId = keccak256(abi.encode("BAV-STORAGE-ESCROW-v1",
            address(reg), uint256(1), bytes32("GENESIS"), uint256(0),
            uint256(1_000_000)));
        vm.prank(fan); ledger.prepay(escrowId, 1_000_000, 1); // squat
        vm.warp(block.timestamp + 8 days);
        uint256 id = _create(artist, 0xE8, 1_000_000);
        require(id == 1, "genesis not blocked by squat");
        require(ledger.pendingUnearnedRefund(fan) == 9_781,
            "squatter unearned pull-credited exact");
        (address payer,, uint256 balance,,,, bool committed,,,,) =
            ledger.entries(escrowId);
        require(payer == artist && committed, "escrow committed to artist");
        require(balance == 10_000 + 219, "balance = escrow + retained earned");
        // One-year cap: rotated registry cannot pull multi-year.
        vm.prank(address(reg)); vm.expectRevert();
        ledger.prepayFor(bytes32(uint256(0xE9)), artist, 1_000_000, 2);
    }

    // claimEarnedBatch sweeps small entries in one transfer.
    function testClaimEarnedBatch() public {
        bytes32 h1 = bytes32(uint256(0xEA));
        bytes32 h2 = bytes32(uint256(0xEB));
        vm.prank(artist); ledger.prepay(h1, 1_000_000, 1);
        vm.prank(artist); ledger.prepay(h2, 1_000_000, 1);
        vm.warp(block.timestamp + 365 days);
        bytes32[] memory hs = new bytes32[](2);
        hs[0] = h1; hs[1] = h2;
        uint256 before = usdc.balanceOf(treasury);
        uint256 total = ledger.claimEarnedBatch(hs);
        require(total == 20_000, "batch total exact");
        require(usdc.balanceOf(treasury) == before + 20_000, "batch paid");
        vm.expectRevert(); ledger.claimEarnedBatch(hs); // nothing left
    }

    // Residual 4 wiring: instant in window; rotation timelocked after.
    function testRegistryWiringWindowAndRotation() public {
        BavStorageLedger led = new BavStorageLedger(address(usdc), 450, 90 days);
        led.setRegistry(address(reg)); // instant in window
        require(led.registry() == address(reg), "instant wiring");
        vm.warp(block.timestamp + 8 days);
        led.setRegistry(other); // proposal only now
        require(led.registry() == address(reg), "no instant rotation");
        require(led.pendingRegistry() == other, "rotation proposed");
        vm.expectRevert(); led.executeRegistryRotation(); // eta not reached
        led.cancelRegistryProposal();
        require(led.pendingRegistry() == address(0), "cancel rotation");
        led.setRegistry(other);
        vm.warp(block.timestamp + 2 days);
        led.executeRegistryRotation();
        require(led.registry() == other, "rotation executed after timelock");
    }
}
