// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
// Adversarial tests, no forge-std. Compile-checked with solc in this
// package; execution requires Foundry (forge test) — see logs/compile.txt.
// Do NOT call these passed until forge output exists.
interface Vm { function prank(address) external; function expectRevert() external;
    function warp(uint256) external; }
contract MockUSDC2 {
    mapping(address=>uint256) public balanceOf;
    mapping(address=>mapping(address=>uint256)) public allowance;
    function mint(address t,uint256 a) external { balanceOf[t]+=a; }
    function approve(address s,uint256 a) external returns(bool){ allowance[msg.sender][s]=a; return true; }
    function transfer(address t,uint256 a) external returns(bool){
        require(balanceOf[msg.sender]>=a,"mock"); balanceOf[msg.sender]-=a; balanceOf[t]+=a; return true; }
    function transferFrom(address f,address t,uint256 a) external returns(bool){
        require(balanceOf[f]>=a && allowance[f][msg.sender]>=a,"mock");
        allowance[f][msg.sender]-=a; balanceOf[f]-=a; balanceOf[t]+=a; return true; }
}
contract BavRestTest {
    Vm vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    BavStorageLedger ledger;
    address artist=address(0xA1); address fan=address(0xF1); address treasury=address(0x7);
    address affiliate=address(0xAF); uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg=new BoltedAudioValueRegistryV2(address(usdc),treasury, address(ledger),
            BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000),450_000); ledger.setRegistry(address(reg));
        camp=new BoltedCommissionCampaignsV2(address(reg));
        reg.setCommissionRouter(address(camp));
        usdc.mint(artist,100_000_000); usdc.mint(fan,100_000_000);
        vm.prank(artist); usdc.approve(address(reg),type(uint256).max); vm.prank(artist); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(fan); usdc.approve(address(reg),type(uint256).max); vm.prank(fan); usdc.approve(address(ledger), type(uint256).max);
        vm.prank(artist); usdc.approve(address(ledger),type(uint256).max);
        vm.prank(artist); track=reg.createTrack(450_000, bytes32(uint256(1)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
    }
    function hashes(uint256 n,uint256 base) internal pure returns(bytes32[] memory h){
        h=new bytes32[](n); for(uint256 i=0;i<n;i++) h[i]=bytes32(base+i); }
    // 1 creator single: gross 10_000, back 0, net 10_000
    function testCreatorSingleGrossNet() public {
        uint256 b=usdc.balanceOf(artist);
        vm.prank(artist); reg.mintCopy(track,1,10_000,bytes32(uint256(11)));
        require(b-usdc.balanceOf(artist)==10_000,"creator net -$0.01");
    }
    // 2 bulk identity both sides
    function testBulkIdentity() public {
        (uint256 a,uint256 t,uint256 tot)=reg.quoteMint(artist,track,100);
        require(a==0&&t==1_000_000&&tot==1_000_000,"artist bulk $1");
        (a,t,tot)=reg.quoteMint(fan,track,100);
        require(a==45_000_000&&tot==46_000_000,"fan bulk $46");
        vm.prank(fan); reg.bulkMint(track,100,1,46_000_000,hashes(100,1000));
    }
    // 3 quote receipt: split substitution / stale / price change revert
    function testQuoteReceiptBinding() public {
        (QuoteReceipt memory q,bytes32 h)=reg.quoteMintReceipt(fan,track,1,block.timestamp+600);
        QuoteReceipt memory bad=QuoteReceipt(q.registry,q.chainId,q.minter,q.trackId,q.qty,q.pricePerCopy,0,q.total,q.total,q.feeVersion,q.expectedFirstTokenId,q.expiry); // same total, split substituted (memory struct copy must be fieldwise)
        vm.prank(fan); vm.expectRevert(); reg.mintWithQuote(bad,h,hashes(1,21));
        vm.prank(fan); reg.mintWithQuote(q,h,hashes(1,21));
        (QuoteReceipt memory q2,bytes32 h2)=reg.quoteMintReceipt(fan,track,1,block.timestamp+600);
        vm.prank(artist); reg.setPrice(track,460_000);
        vm.prank(fan); vm.expectRevert(); reg.mintWithQuote(q2,h2,hashes(1,22));
    }
    // 6/8 no-signature + expected id + duplicate line explicit
    function testNoSigExpectedIdDuplicate() public {
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track,1,1_000_000,bytes32(0));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track,99,1_000_000,bytes32(uint256(31)));
        vm.prank(fan); reg.mintCopy(track,1,1_000_000,bytes32(uint256(31)));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track,2,1_000_000,bytes32(uint256(31)));
    }
    // 6 sample codes explicit
    function testSampleCodes() public {
        vm.prank(artist); require(reg.hearSample(track)==1,"artist free code");
        vm.prank(fan); require(reg.hearSample(track)==0,"paid first");
        vm.prank(fan); require(reg.hearSample(track)==2,"already heard code");
    }
    // 19 URI/hash/media/cover truth, direct-call bypass fails
    function testTrackTruth() public {
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/plain.mp3", "", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(0), MediaType.MP4, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(uint256(3)), MediaType.None, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        vm.prank(artist); vm.expectRevert(); reg.createTrack(1, bytes32(uint256(4)), MediaType.WAV, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "", 45, false, 1000000);
    }
    // 24 pin floor + campaign seller/inventory + unified expiry
    function testPinFloorCampaignExpiry() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100_000,hashes(10,2000));
        vm.prank(artist); vm.expectRevert(); reg.pinForSale(1,0);
        vm.prank(artist); vm.expectRevert(); reg.pinForSale(1,449_999);
        vm.prank(artist); reg.pinForSale(1,450_000);
        vm.prank(fan); vm.expectRevert(); camp.createCampaign(track,450_000,1000,0); // no inventory
        vm.prank(artist); uint256 id=camp.createCampaign(track,450_000,1000,block.timestamp+100);
        vm.warp(block.timestamp+101);
        vm.prank(fan); vm.expectRevert(); camp.buySlotDirect(id,1,1_000_000); // direct honours expiry
        vm.prank(fan); vm.expectRevert(); camp.joinCampaign(id,500);
    }
    // 25 paused exit transfer + unpin + anchor allowed, mint blocked
    function testPausedExit() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100_000,hashes(10,3000));
        vm.prank(artist); reg.pinForSale(1,450_000);
        reg.setPaused(true,bytes32(uint256(9)));
        vm.prank(artist); reg.unpinFromSale(1);
        uint256 b=usdc.balanceOf(artist);
        vm.prank(artist); reg.sendCopy(1,fan); // exit, fee waived
        require(usdc.balanceOf(artist)==b,"paused exit waived");
        require(reg.canPlayReason(1,fan)==4,"paused does not revoke paid key; pending anchor only");
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(77)));
        vm.prank(fan); vm.expectRevert(); reg.mintCopy(track,11,1_000_000,bytes32(uint256(78)));
    }
    // 5 storage grace / never-delete / no refunds
    function testStorageNeverDelete() public {
        bytes32 ch=bytes32(uint256(123));
        vm.prank(artist); ledger.prepay(ch,1000,1);
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch);
        ledger.setAttestor(address(this));
        ledger.markCommitted(ch,bytes32(uint256(5)),1000);
        require(!ledger.sweepAllowed(ch),"committed never sweep");
        vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch);
        uint256 paidUntil=block.timestamp+365 days;
        require(ledger.graceSeconds()==90 days && ledger.STORAGE_GRACE_SECONDS()==7776000,"grace 90d locked");
        vm.warp(paidUntil+90 days);
        require(ledger.refreshState(ch)==BavStorageLedger.State.Grace,"grace last second");
        vm.warp(paidUntil+90 days+1);
        require(ledger.refreshState(ch)==BavStorageLedger.State.ExportOnly,"export only, not deleted");
        require(!ledger.sweepAllowed(ch),"still never delete");
    }
    // 9/10 transfer zeroes, batch re-anchor, revoke old line
    function testAnchorLifecycle() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100_000,hashes(10,4000));
        vm.prank(artist); reg.sendBatch(_ids(),fan);
        require(reg.tokenWotsPkHash(1)==bytes32(0),"zeroed");
        vm.prank(fan); reg.anchorBatch(_ids(),hashes(10,5000));
        require(reg.canPlay(1,fan),"reanchored");
        vm.prank(fan); reg.revokeAnchor(1);
        require(reg.canPlayReason(1,fan)==8,"revoked reason distinct from pending 4");
    }
    function _ids() internal pure returns(uint256[] memory ids){
        ids=new uint256[](10); for(uint256 i=0;i<10;i++) ids[i]=i+1; }

    // Exact $0.57 workpiece cases: artist1 $0.01, fan1 $0.58, artist10 $0.10, fan10 $5.80
    function testExact57QuoteCases() public {
        vm.prank(artist); uint256 t57=reg.createTrack(570_000, bytes32(uint256(57)), MediaType.MP4, "https://cdn.example/v.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
        (uint256 a,uint256 t,uint256 tot)=reg.quoteMint(artist,t57,1);
        require(a==0&&t==10_000&&tot==10_000,"artist1 $0.01");
        (a,t,tot)=reg.quoteMint(fan,t57,1);
        require(a==570_000&&t==10_000&&tot==580_000,"fan1 $0.58");
        (a,t,tot)=reg.quoteMint(artist,t57,10);
        require(a==0&&t==100_000&&tot==100_000,"artist10 $0.10");
        (a,t,tot)=reg.quoteMint(fan,t57,10);
        require(a==5_700_000&&t==100_000&&tot==5_800_000,"fan10 $5.80");
        uint256 b=usdc.balanceOf(artist);
        vm.prank(artist); reg.mintCopy(t57,1,10_000,bytes32(uint256(5701)));
        require(b-usdc.balanceOf(artist)==10_000,"artist1 gross=net $0.01");
    }
}
