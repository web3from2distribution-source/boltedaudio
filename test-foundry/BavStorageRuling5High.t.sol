// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BavStorageAndIdentity.sol";
import "./BavRest.t.sol";
interface VmH { function prank(address) external; function expectRevert() external; function warp(uint256) external; }
/// Ruling5 HIGH fixes. Local only, no deploy/gas. pricePerByteYear=20000 so
/// quotePrepay(bytes,1)==bytes in these tests.
contract BavStorageRuling5HighTest {
    VmH vm = VmH(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BavStorageLedger ledger;
    address artist = address(0xA1); address squatter = address(0x59);
    address treasury = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27; // CREATOR pinned owner
    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 20000, 90 days);
        vm.prank(treasury); ledger.setAttestor(address(this));
        usdc.mint(artist, 1000000); usdc.mint(squatter, 1000000);
        vm.prank(artist); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(squatter); usdc.approve(address(ledger), type(uint256).max);
    }
    function testCommitTimingExactYearWithinWindow() public {
        bytes32 ch = bytes32(uint256(901));
        vm.prank(artist); ledger.prepay(ch, 1000, 1); // exact 1yr
        vm.warp(block.timestamp + 29 days); // previously uncommittable after 1 second
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        require(ledger.mintReady(ch), "mintReady in window");
        require(ledger.mintReadyFor(ch, artist), "mintReadyFor payer");
        require(!ledger.mintReadyFor(ch, squatter), "squatter entry must not mint for artist");
    }
    function testStaleCommitMintExpiryAndRecommit() public {
        bytes32 ch = bytes32(uint256(902));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(); ledger.markCommitted(ch, bytes32(uint256(5)), 1000); // stale commit
        vm.prank(artist); ledger.prepay(ch, 1000, 1); // fresh reservation + fresh year
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        require(ledger.mintReady(ch), "mintReady after fresh commit");
        vm.warp(block.timestamp + 31 days);
        require(!ledger.mintReady(ch), "stale mintReady must expire");
        vm.expectRevert(); ledger.markCommitted(ch, bytes32(uint256(6)), 1000); // manifest swap on re-commit
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000); // same work, fresh locked year prepaid
        require(ledger.mintReady(ch), "mintReady after re-commit");
    }
    function testPayerSquatTakeoverAndAttestorRelease() public {
        bytes32 ch = bytes32(uint256(903));
        vm.prank(squatter); ledger.prepay(ch, 1, 1); // wrong tiny size squat
        vm.prank(artist); vm.expectRevert(); ledger.prepay(ch, 1000, 1);
        vm.warp(block.timestamp + 31 days); // reservation expires
        vm.prank(artist); ledger.prepay(ch, 1000, 1); // takeover, squatter unearned refunded
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        require(ledger.mintReadyFor(ch, artist), "artist entry after takeover");
        bytes32 ch2 = bytes32(uint256(904));
        vm.prank(squatter); ledger.prepay(ch2, 1000, 1);
        uint256 b = usdc.balanceOf(squatter);
        ledger.releaseUncommitted(ch2); // attestor release, funds to old payer only
        require(usdc.balanceOf(squatter) == b + 1000, "release refunds old payer");
        vm.prank(artist); ledger.prepay(ch2, 1000, 1);
    }
    function testNoFullRefundAndNoHashReuse() public {
        bytes32 ch = bytes32(uint256(905));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.warp(block.timestamp + 182 days);
        uint256 b = usdc.balanceOf(artist);
        vm.prank(artist); ledger.refundUnused(ch);
        uint256 refunded = usdc.balanceOf(artist) - b;
        require(refunded >= 490 && refunded <= 510, "refund is unearned only, never full");
        bytes32 ch2 = bytes32(uint256(906));
        vm.prank(artist); ledger.prepay(ch2, 1000, 1);
        ledger.markCommitted(ch2, bytes32(uint256(5)), 1000);
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch2);
        vm.warp(block.timestamp + 400 days);
        require(!ledger.sweepAllowed(ch2) && ledger.everCommitted(ch2), "committed hash tombstone");
        vm.prank(squatter); ledger.prepay(ch2, 1000, 1); require(ledger.sponsorOf(ch2)==squatter,"ruling11 sponsor, no payer takeover");
        require(!ledger.mintReady(ch2), "mintReady never revives after paidUntil");
    }
    function testFeeAvoidanceWithdrawAndBytes() public {
        bytes32 ch = bytes32(uint256(907));
        vm.prank(artist); ledger.prepay(ch, 1000, 2);
        vm.expectRevert(); ledger.markCommitted(ch, bytes32(uint256(5)), 1); // understated size
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        vm.prank(artist); ledger.withdrawUnearned(ch, 1000); // excess above locked year
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch, 1); // locked year
    }
    function testAttestorClaimPaysOwnerAndOwnerCannotCommit() public {
        bytes32 ch = bytes32(uint256(908));
        vm.prank(artist); ledger.prepay(ch, 1000, 1);
        vm.prank(treasury); vm.expectRevert(); ledger.markCommitted(ch, bytes32(uint256(5)), 1000);
        ledger.markCommitted(ch, bytes32(uint256(5)), 1000); // attestor
        vm.warp(block.timestamp + 365 days);
        uint256 ownerBefore = usdc.balanceOf(treasury);
        uint256 attestorBefore = usdc.balanceOf(address(this));
        ledger.claimEarned(ch); // attestor triggers
        require(usdc.balanceOf(treasury) == ownerBefore + 1000, "earned pays owner");
        require(usdc.balanceOf(address(this)) == attestorBefore, "attestor cannot claim to itself");
    }
}
