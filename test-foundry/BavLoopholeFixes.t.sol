// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol"; // MockUSDC2

interface VmL {
    function prank(address) external;
    function expectRevert() external;
    function warp(uint256) external;
    function addr(uint256) external returns (address);
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
}

/// Loophole-scan High fixes (contracts lane): size margin, batch fee
/// (per-copy here originally; SUPERSEDED by ruling 24B flat — see
/// BavRulings24_29_31.t.sol), delist waiver, router buyer intent,
/// gift-anchor consent, anchor
/// tombstone. Size gate: registry runtime must keep >500B EIP-170 margin
/// (also check `forge build --sizes` before any deploy pack is cut).
contract BavLoopholeFixesTest {
    VmL vm = VmL(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger; BoltedCommissionCampaignsV2 camp;
    address artist = address(0xA1); address treasury = address(0x7);
    address affiliate = address(0xAF); address guest = address(0x61);
    uint256 fanPk = 0xB0B; address fan; uint256 track;

    function setUp() public {
        fan = vm.addr(fanPk);
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000, 10_000, 10_000, 10_000, 10_000), 450_000); ledger.setRegistry(address(reg));
        camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        address[4] memory who = [artist, fan, guest, affiliate];
        for (uint256 i = 0; i < 4; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist); track = reg.createTrack(570_000, bytes32(uint256(1)), MediaType.MP4, "https://cdn.example/v.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint256 n, uint256 base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint256 i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    function ids(uint256 n, uint256 base) internal pure returns (uint256[] memory a) {
        a = new uint256[](n); for (uint256 i = 0; i < n; i++) a[i] = base + i;
    }
    function signIntent(uint256 pk, address seller, uint256 qty, uint256 price,
        address aff, uint256 bps, uint256 maxTotal, bytes32[] memory anchors, uint256 expiry)
        internal returns (bytes memory)
    {
        bytes32 d = reg.slotIntentDigest(vm.addr(pk), seller, track, qty, price, aff, bps,
            maxTotal, anchors, expiry);
        bytes32 eth = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", d));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, eth);
        return abi.encodePacked(r, s, v);
    }

    function testSizeGateMarginOver500() public view {
        require(address(reg).code.length <= 24_576 - 500, "registry margin >500B");
    }

    function testBatchSendFeeFlatRuling24B() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 1000));
        uint256 bA = usdc.balanceOf(artist); uint256 bT = usdc.balanceOf(treasury);
        vm.prank(artist); reg.sendBatch(ids(10, 1), fan);
        // Ruling 24B flat: 10 copies = ONE $0.02 send fee total;
        // artist leg routes to treasury (sender=artist)
        require(bA - usdc.balanceOf(artist) == 20_000, "batch 10 flat 1x fee");
        require(usdc.balanceOf(treasury) - bT == 20_000, "treasury got both legs once");
        // non-artist sender: split legs once, not per copy
        for (uint256 i = 1; i <= 3; i++) { vm.prank(fan); reg.anchorTokenWots(i, bytes32(2000 + i)); }
        bA = usdc.balanceOf(artist); bT = usdc.balanceOf(treasury);
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendBatch(ids(3, 1), guest);
        require(bF - usdc.balanceOf(fan) == 20_000, "fan batch 3 flat $0.02");
        require(usdc.balanceOf(artist) - bA == 10_000, "artist leg once");
        require(usdc.balanceOf(treasury) - bT == 10_000, "treasury leg once");
    }

    function testDelistCannotManufactureArtistWaiverAndRelistCooldown() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 3000));
        vm.prank(artist); reg.sendCopy(1, fan); // fan holds a copy pre-delist
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(3101)));
        vm.prank(artist); reg.delistTrack(track, true);
        // artist's own exit is NOT waived by their own delist
        uint256 bA = usdc.balanceOf(artist);
        vm.prank(artist); reg.sendCopy(2, guest);
        require(bA - usdc.balanceOf(artist) == 20_000, "artist pays normal split while delisted");
        // non-artist holder exit stays waived; owned playback preserved
        require(reg.canPlay(1, fan), "delisted owned playback preserved");
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(fan); reg.sendCopy(1, guest);
        require(usdc.balanceOf(fan) == bF, "holder delisted exit waived");
        // no instant relist after harvesting the waiver window
        vm.prank(artist); vm.expectRevert(); reg.delistTrack(track, false);
        vm.warp(block.timestamp + 7 days);
        vm.prank(artist); reg.delistTrack(track, false);
        // owner pause/freeze waiver still covers the artist (not self-made)
        reg.setPaused(true, bytes32(uint256(9)));
        bA = usdc.balanceOf(artist);
        vm.prank(artist); reg.sendCopy(3, guest);
        require(usdc.balanceOf(artist) == bA, "paused exit waived for artist too");
    }

    function testGiftAnchorPendingUntilRecipientConsents() public {
        reg.setEntryGate(track);
        vm.prank(artist); reg.mintCopy(track, 1, 10_000, bytes32(uint256(4001)));
        vm.prank(artist); reg.sendCopyAndAnchor(1, fan, bytes32(uint256(4002)));
        require(reg.ownerOf(1) == fan, "gift moved");
        require(!reg.canPlay(1, fan) && reg.canPlayReason(1, fan) == 4, "sender line not standing");
        require(!reg.canEnter(fan), "gift key does not open until recipient anchors");
        require(reg.proposedAnchor(1) == bytes32(uint256(4002)), "proposal recorded");
        require(reg.tokenWotsPkHash(1) == bytes32(0), "no standing anchor yet");
        // recipient consent = anchoring in their own tx (proposed or own line)
        vm.prank(fan); reg.anchorTokenWots(1, bytes32(uint256(4002)));
        require(reg.canPlay(1, fan) && reg.canEnter(fan), "recipient-anchored key opens");
        require(reg.proposedAnchor(1) == bytes32(0), "proposal consumed");
        // batch gift: same pending rule per copy
        vm.prank(artist); reg.bulkMint(track, 10, 2, 100_000, hashes(10, 4100));
        vm.prank(artist); reg.sendBatchAndAnchor(ids(3, 2), guest, hashes(3, 4200));
        for (uint256 i = 2; i <= 4; i++)
            require(!reg.canPlay(i, guest) && reg.proposedAnchor(i) == bytes32(4200 + i - 2),
                "batch gift pending");
        vm.prank(guest); reg.anchorBatch(ids(3, 2), hashes(3, 4200));
        require(reg.canPlay(2, guest), "batch recipient consent opens");
        // sender cannot propose a standing/tombstoned line
        vm.prank(artist); vm.expectRevert();
        reg.sendCopyAndAnchor(5, fan, bytes32(uint256(4002))); // now standing for fan
        vm.prank(artist); vm.expectRevert();
        reg.sendCopyAndAnchor(5, fan, bytes32(uint256(4001))); // tombstoned on transfer
    }

    function testAnchorTombstoneNoReuseAfterRevokeTransferReanchor() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 5000));
        // revoke -> same line dead for re-anchor and for mint
        vm.prank(artist); reg.revokeAnchor(1);
        require(reg.anchorTombstoned(bytes32(uint256(5000))), "revoked tombstoned");
        vm.prank(artist); vm.expectRevert(); reg.anchorTokenWots(1, bytes32(uint256(5000)));
        vm.prank(fan); vm.expectRevert();
        reg.mintCopy(track, 11, 580_000, bytes32(uint256(5000)));
        vm.prank(artist); reg.anchorTokenWots(1, bytes32(uint256(5101))); // fresh line heals
        require(reg.canPlay(1, artist), "fresh line plays");
        // transfer -> seller line dead; recipient cannot resurrect it
        vm.prank(artist); reg.sendCopy(2, fan);
        require(reg.anchorTombstoned(bytes32(uint256(5001))), "transferred tombstoned");
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(2, bytes32(uint256(5001)));
        // re-anchor -> replaced line dead on any other token
        vm.prank(artist); reg.anchorTokenWots(3, bytes32(uint256(5103)));
        require(reg.anchorTombstoned(bytes32(uint256(5002))), "replaced tombstoned");
        vm.prank(artist); vm.expectRevert(); reg.anchorTokenWots(4, bytes32(uint256(5002)));
        // standing line still cannot be shared (one line, one token)
        vm.prank(artist); vm.expectRevert(); reg.anchorTokenWots(4, bytes32(uint256(5103)));
    }

    function _campaign() internal returns (uint256 id) {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100_000, hashes(10, 6000));
        for (uint256 i = 1; i <= 4; i++) { vm.prank(artist); reg.pinForSale(i, 570_000); }
        vm.prank(artist); id = camp.createCampaign(track, 570_000, 1000, 0);
    }

    function testRouterCannotForcePurchaseWithoutBuyerIntent() public {
        uint256 id = _campaign();
        uint256 expiry = block.timestamp + 600;
        // rogue router / no intent / garbage sig: victim allowance untouched
        uint256 bF = usdc.balanceOf(fan);
        vm.prank(address(camp)); vm.expectRevert();
        reg.settleSlotBuy(fan, artist, track, 1, 570_000, address(0), 0, 580_000,
            expiry, new bytes(65));
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirect(id, 1, 580_000, expiry, new bytes(65));
        // deprecated pre-intent selector always reverts
        vm.prank(fan); vm.expectRevert(); camp.buySlotDirect(id, 1, 580_000);
        require(usdc.balanceOf(fan) == bF && reg.ownerOf(1) == artist, "no forced purchase");
        // signed intent settles exactly that purchase, anchors bound in
        bytes32[] memory anchors = hashes(2, 6100);
        bytes memory sig = signIntent(fanPk, artist, 2, 570_000, address(0), 0,
            1_160_000, anchors, expiry);
        vm.prank(fan); uint256 total =
            camp.buySlotDirectAndAnchor(id, 2, 1_160_000, anchors, expiry, sig);
        require(total == 1_160_000 && reg.canPlay(1, fan) && reg.canPlay(2, fan),
            "intent purchase settles, buyer anchors standing");
        // replay: same sig cannot settle again (nonce consumed)
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirectAndAnchor(id, 2, 1_160_000, anchors, expiry, sig);
    }

    function testBuyerIntentBindsTermsMaxTotalAnchorsExpiry() public {
        uint256 id = _campaign();
        uint256 expiry = block.timestamp + 600;
        bytes32[] memory none = new bytes32[](0);
        // signed for qty1/maxTotal 580k; router inflating either fails
        bytes memory sig = signIntent(fanPk, artist, 1, 570_000, address(0), 0,
            580_000, none, expiry);
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirect(id, 2, 1_160_000, expiry, sig); // qty inflated
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirect(id, 1, 999_999_999, expiry, sig); // maxTotal inflated
        // anchors substituted after signing fails
        bytes memory sigA = signIntent(fanPk, artist, 1, 570_000, address(0), 0,
            580_000, hashes(1, 6200), expiry);
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirectAndAnchor(id, 1, 580_000, hashes(1, 6299), expiry, sigA);
        // expired intent fails even though terms match
        bytes memory sigE = signIntent(fanPk, artist, 1, 570_000, address(0), 0,
            580_000, none, block.timestamp + 10);
        vm.warp(block.timestamp + 11);
        vm.prank(fan); vm.expectRevert();
        camp.buySlotDirect(id, 1, 580_000, block.timestamp - 1, sigE);
        // exact signed terms still settle after the failed attempts
        uint256 exp2 = block.timestamp + 600;
        bytes memory sig2 = signIntent(fanPk, artist, 1, 570_000, address(0), 0,
            580_000, none, exp2);
        vm.prank(fan); camp.buySlotDirect(id, 1, 580_000, exp2, sig2);
        require(reg.ownerOf(1) == fan, "exact intent settles");
    }

    function testAffiliateRateChangeInvalidatesSignedIntent() public {
        uint256 id = _campaign();
        vm.prank(affiliate); camp.joinCampaign(id, 0);
        vm.prank(affiliate); camp.pinSlot(id);
        uint256 expiry = block.timestamp + 600;
        bytes memory sig = signIntent(fanPk, artist, 1, 570_000, affiliate, 1000,
            580_000, new bytes32[](0), expiry);
        vm.prank(artist); camp.setRate(id, 900); // terms moved after signing
        vm.prank(fan); vm.expectRevert();
        camp.buySlotViaAffiliateProfile(id, affiliate, 1, 580_000, expiry, sig);
        // re-sign at the live rate settles
        bytes memory sig2 = signIntent(fanPk, artist, 1, 570_000, affiliate, 900,
            580_000, new bytes32[](0), expiry);
        vm.prank(fan); camp.buySlotViaAffiliateProfile(id, affiliate, 1, 580_000, expiry, sig2);
        require(reg.ownerOf(1) == fan, "re-signed live terms settle");
    }
}
