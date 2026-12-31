// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmR {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
    function addr(uint256) external returns (address);
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
}

/// Rulings 19A-22A (17A/18A are app/worker, JS-tested).
contract BavRulings17To22Test {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    BavStorageLedger ledger;
    address artist = address(0xA1); address treasury = address(0x7);
    address guest = address(0x61); address payee = address(0x9A);
    uint256 fanPk = 0xB0B; address fan; uint256 track;
    uint256 attestorPk = 0xA77; address attestor;

    function setUp() public {
        fan = vm.addr(fanPk); attestor = vm.addr(attestorPk);
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000, 10_000, 10_000, 10_000, 10_000), 450_000); ledger.setRegistry(address(reg));
        camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        address[3] memory who = [artist, fan, guest];
        for (uint256 i = 0; i < 3; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
            vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist); track = reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP4, "https://cdn.example/v.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function signIntent(uint256 qty, uint256 maxTotal, uint256 expiry) internal returns (bytes memory) {
        bytes32 d = reg.slotIntentDigest(fan, artist, track, qty, 570_000, address(0), 0,
            maxTotal, new bytes32[](0), expiry);
        bytes32 eth = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", d));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(fanPk, eth);
        return abi.encodePacked(r, s, v);
    }

    // 19A: no seller consent -> router settle reverts even with buyer intent;
    // campaign creation records consent; qty bound decrements; revoke stops.
    function test19SellerConsentRequiredBoundedRevocable() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 1000));
        for (uint256 i = 1; i <= 10; i++) { vm.prank(artist); reg.pinForSale(i, 570_000); }
        uint256 expiry = block.timestamp + 1 days;
        bytes memory sig = signIntent(1, 580_000, expiry);
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(fan, artist, track, 1, 570_000, address(0), 0, 580_000, expiry, sig);
        vm.prank(artist); uint256 id = camp.createCampaign(track, 570_000, 0, 0);
        (, , uint32 left) = reg.slotConsentOf(artist, track, 570_000);
        require(left == 10, "consent qty = pinned inventory");
        vm.prank(fan); camp.buySlotDirect(id, 1, 580_000, expiry, sig);
        (, , left) = reg.slotConsentOf(artist, track, 570_000);
        require(left == 9, "consent decrements per settlement");
        vm.prank(artist); reg.revokeSlotConsent(track, 570_000);
        bytes memory sig2 = signIntent(1, 580_000, expiry);
        vm.prank(fan); vm.expectRevert(); camp.buySlotDirect(id, 1, 580_000, expiry, sig2);
    }

    // 20A: renewal tranche does not dilute first; claim pays fixed payee
    // even when attestor calls; unearned exact.
    function test20StorageTrancheVestingFixedPayee() public {
        bytes32 ch = bytes32(uint256(0x57));
        ledger.setEarnedPayee(payee);
        ledger.setAttestor(guest);
        vm.prank(artist); ledger.prepay(ch, 365, 1); // 365 units, 1yr
        vm.warp(block.timestamp + 182 days);
        vm.prank(artist); ledger.prepay(ch, 365, 1); // renewal tranche
        require(ledger.trancheCount(ch) == 2, "two tranches");
        uint256 un = ledger.unearnedOf(ch);
        // First tranche has about half unearned; the renewal is a fresh $0.01 minimum.
        require(un > 14_800 && un < 15_200, "renewal is separately vested");
        uint256 bP = usdc.balanceOf(payee); uint256 bG = usdc.balanceOf(guest);
        vm.prank(guest); ledger.claimEarned(ch); // attestor calls
        require(usdc.balanceOf(payee) > bP, "earned pays fixed payee");
        require(usdc.balanceOf(guest) == bG, "caller cannot steal earned");
        uint256 un2 = ledger.unearnedOf(ch);
        uint256 bA = usdc.balanceOf(artist);
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch, un2);
        require(usdc.balanceOf(artist) == bA && ledger.unearnedOf(ch) == un2,
            "unearned amount is non-refundable");
    }

    // 21A uniqueness/rights; 34B NO admin takedown (track stays up);
    // 35B explicit label only, commerce/play unaffected.
    function test21UniquenessRightsNoTakedown() public {
        vm.prank(guest); vm.expectRevert();
        reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP4, "https://x/v.boltenc", "https://x/s.boltenc", bytes32(uint256(0x5A17)), "https://x.example/cover/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.png", 57, false, 1000000);
        require(reg.trackByContent(bytes32(uint256(1))) == track, "content index");
        reg.setBindingAttestor(attestor);
        bytes32 ch = bytes32(uint256(2)); bytes32 rh = bytes32(uint256(0x1216));
        uint256 expiry = block.timestamp + 1 days;
        bytes32 digest = keccak256(abi.encode("BAV-RIGHTS-v2", artist, ch, rh, uint256(570_000), 57,
            MediaType.MP3, keccak256(bytes("https://x/v.boltenc")),
            keccak256(bytes("https://x/s.boltenc")), bytes32(uint256(0x5A17)), keccak256(bytes("https://x.example/cover/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.png")), false, uint256(1000000),
            block.chainid, address(reg), expiry));
        bytes32 eth = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(attestorPk, eth);
        vm.prank(artist); uint256 t2 = reg.createTrackRightsAttested(570_000, ch, rh, MediaType.MP3, "https://x/v.boltenc", "https://x/s.boltenc", bytes32(uint256(0x5A17)), "https://x.example/cover/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.png", 57, false, 1000000, expiry, abi.encodePacked(r, s, v));
        require(t2 != 0, "rights-attested created");
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(7001)));
        // 34B: no takedown selector exists for owner to call.
        (bool okDown, ) = address(reg).call(abi.encodeWithSignature(
            "takedownTrack(uint256,bool,bytes32)", track, true, bytes32(uint256(0xDC))));
        require(!okDown, "34B takedown selector absent");
        require(reg.canPlay(1, artist), "owned play (10A)");
        // 35B explicit label: artist-only, no gate on mint/sample/play.
        vm.prank(fan); vm.expectRevert(); reg.setExplicit(track, true);
        vm.prank(artist); reg.setExplicit(track, true);
        require(reg.explicitOf(track), "explicit label set");
        vm.prank(fan); reg.hearSample(track);
        vm.prank(artist); reg.sendCopy(1, fan);
        vm.prank(fan); reg.mintCopy(track, 2, 1_000_000, bytes32(uint256(7002)));
    }

    // 22A: artist delist cannot manufacture waiver; non-artist waived;
    // relist cooldown 7 days.
    function test22WaiverAndRelistCooldown() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 3000));
        vm.prank(artist); reg.sendCopy(1, fan);
        vm.prank(artist); reg.delistTrack(track, true);
        uint256 bA = usdc.balanceOf(artist);
        vm.prank(artist); reg.sendCopy(2, guest);
        require(bA - usdc.balanceOf(artist) == 20_000, "artist delist send still pays");
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(3101)));
        vm.prank(fan); reg.sendCopy(1, guest);
        require(usdc.balanceOf(fan) == bF, "non-artist exit waived when delisted");
        vm.prank(artist); vm.expectRevert(); reg.delistTrack(track, false);
        vm.warp(block.timestamp + 7 days);
        vm.prank(artist); reg.delistTrack(track, false);
    }
}
