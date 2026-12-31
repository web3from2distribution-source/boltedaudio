// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol";

/// Ruling 49A exact receipt breakdown: FeeBreakdown legs are amounts
/// ACTUALLY moved (self-legs 0, artist-leg redirect counts as
/// treasury, affiliate commission its own leg), legs sum to total,
/// total == payer balance delta. MintReceipt gross/back/net exact.
interface Vm49 {
    function prank(address) external;
    function addr(uint256) external returns (address);
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    struct Log { bytes32[] topics; bytes data; address emitter; }
}
contract BavRuling49ReceiptTest {
    Vm49 vm = Vm49(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    BoltedCommissionCampaignsV2 camp;
    address artist = address(0xA1); address fan = address(0xF1);
    address treasury = address(0x7); address affiliate = address(0xAF);
    uint256 track;
    bytes32 constant FB = keccak256(
        "FeeBreakdown(address,bytes32,uint256,uint256,uint256,uint256,uint256)");
    bytes32 constant MR = keccak256(
        "MintReceipt(address,uint256,uint256,uint256,uint256,uint256,bytes32)");

    function setUp() public {
        usdc = new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg = new BoltedAudioValueRegistryV2(address(usdc), treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000), 450000); ledger.setRegistry(address(reg));
        camp = new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        address[4] memory who = [artist, fan, treasury, affiliate];
        for (uint i = 0; i < 4; i++) {
            usdc.mint(who[i], 100_000_000);
            vm.prank(who[i]); usdc.approve(address(reg), type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
        }
        vm.prank(artist);
        track = reg.createTrack(570000, bytes32(uint256(0x49)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint n, uint base) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](n); for (uint i = 0; i < n; i++) h[i] = bytes32(base + i);
    }
    /// Last FeeBreakdown legs (artist,seller,affiliate,treasury,total).
    function lastBreakdown() internal returns (uint256,uint256,uint256,uint256,uint256) {
        Vm49.Log[] memory logs = vm.getRecordedLogs();
        for (uint i = logs.length; i > 0; i--) {
            if (logs[i-1].topics[0] == FB)
                return abi.decode(logs[i-1].data,
                    (uint256,uint256,uint256,uint256,uint256));
        }
        revert("no FeeBreakdown");
    }
    function lastMintReceipt() internal returns (uint256,uint256,uint256) {
        Vm49.Log[] memory logs = vm.getRecordedLogs();
        for (uint i = logs.length; i > 0; i--) {
            if (logs[i-1].topics[0] == MR) {
                (uint256 qty, uint256 gross, uint256 back, uint256 net, ) =
                    abi.decode(logs[i-1].data,
                        (uint256,uint256,uint256,uint256,bytes32));
                qty; return (gross, back, net);
            }
        }
        revert("no MintReceipt");
    }

    function testTreasuryEqualsCreatorMintReceiptExact() public {
        BavStorageLedger ledger2 = new BavStorageLedger(address(usdc), 450, 90 days);
        BoltedAudioValueRegistryV2 r2 = new BoltedAudioValueRegistryV2(
            address(usdc), artist, address(ledger2),
            BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000), 450000);
        ledger2.setRegistry(address(r2)); ledger2.setEarnedPayee(artist);
        vm.prank(artist); usdc.approve(address(r2), type(uint256).max);
        vm.prank(artist); usdc.approve(address(ledger2), type(uint256).max);
        vm.prank(artist);
        uint tr = r2.createTrack(570000, bytes32(uint256(0x50)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
        uint before = usdc.balanceOf(artist);
        vm.recordLogs();
        vm.prank(artist); r2.mintCopy(tr, 1, 10000, bytes32(uint256(4901)));
        require(usdc.balanceOf(artist) == before, "no leg moved");
        (uint gross, uint back, uint net) = lastMintReceipt();
        require(gross == 10000 && back == 10000 && net == 0,
            "49A gross/back/net treasury==creator");
        vm.recordLogs();
        vm.prank(artist); r2.pinForSale(1, 570000);
        (uint a, uint s, uint aff, uint t, uint tot) = lastBreakdown();
        require(a == 0 && s == 0 && aff == 0 && t == 0 && tot == 0,
            "49A pin self-treasury breakdown zero, not overstated");
    }

    function testArtistSendRedirectCountsAsTreasury() public {
        vm.prank(artist); reg.mintCopy(track, 1, 10000, bytes32(uint256(4902)));
        uint bA = usdc.balanceOf(artist); uint bT = usdc.balanceOf(treasury);
        vm.recordLogs();
        vm.prank(artist); reg.sendCopy(1, fan);
        (uint a, uint s, uint aff, uint t, uint tot) = lastBreakdown();
        require(a == 0 && s == 0 && aff == 0 && t == 20000 && tot == 20000,
            "49A artist leg redirected to treasury in breakdown");
        require(bA - usdc.balanceOf(artist) == tot, "total == payer delta");
        require(usdc.balanceOf(treasury) - bT == 20000, "treasury received both legs");
    }

    function testBuyPinnedExactBothDirections() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100000, hashes(10, 4910));
        vm.prank(artist); reg.pinForSale(1, 570000);
        uint bF = usdc.balanceOf(fan);
        vm.recordLogs();
        vm.prank(fan); reg.buyPinned(1, 580000);
        (uint a, uint s, uint aff, uint t, uint tot) = lastBreakdown();
        require(a == 0 && s == 570000 && aff == 0 && t == 10000 && tot == 580000,
            "49A seller==artist buy breakdown");
        require(bF - usdc.balanceOf(fan) == tot, "total == payer delta");
        // fan re-pins, artist buys own work back: artist leg -> treasury
        vm.prank(fan); reg.pinForSale(1, 570000);
        uint bA = usdc.balanceOf(artist); uint bT = usdc.balanceOf(treasury);
        vm.recordLogs();
        vm.prank(artist); reg.buyPinned(1, 590000);
        (a, s, aff, t, tot) = lastBreakdown();
        require(a == 0 && s == 570000 && aff == 0 && t == 20000 && tot == 590000,
            "49A buyer==artist breakdown");
        require(bA - usdc.balanceOf(artist) == tot, "total == payer delta 2");
        require(usdc.balanceOf(treasury) - bT == 20000, "treasury both legs");
    }

    function testSlotCommissionLegInBreakdown() public {
        vm.prank(artist); reg.bulkMint(track, 10, 1, 100000, hashes(10, 4920));
        vm.prank(artist); reg.pinForSale(1, 570000);
        vm.prank(artist); reg.pinForSale(2, 570000);
        vm.prank(artist); uint id = camp.createCampaign(track, 570000, 1000, 0);
        vm.prank(affiliate); camp.joinCampaign(id, 500);
        vm.prank(affiliate); camp.pinSlot(id);
        uint fanPk = 0xF1F1; address buyer = vm.addr(fanPk);
        usdc.mint(buyer, 100_000_000);
        vm.prank(buyer); usdc.approve(address(reg), type(uint256).max); vm.prank(buyer); usdc.approve(address(ledger), type(uint256).max);
        uint expiry = block.timestamp + 600;
        bytes32 digest = reg.slotIntentDigest(buyer, artist, track, 2, 570000,
            affiliate, 1000, 2000000, new bytes32[](0), expiry);
        bytes32 eth = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 ss) = vm.sign(fanPk, eth);
        bytes memory sig = abi.encodePacked(r, ss, v);
        uint bB = usdc.balanceOf(buyer);
        vm.recordLogs();
        vm.prank(buyer);
        camp.buySlotViaAffiliateProfile(id, affiliate, 2, 2000000, expiry, sig);
        (uint a, uint s, uint aff, uint t, uint tot) = lastBreakdown();
        require(a == 0 && s == 1026000 && aff == 114000 && t == 20000
            && tot == 1160000, "49A slot legs incl affiliate sum to total");
        require(bB - usdc.balanceOf(buyer) == tot, "total == payer delta");
    }
}
