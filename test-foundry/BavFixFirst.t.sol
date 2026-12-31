// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol";
interface VmF { function prank(address) external; function expectRevert() external;
    function warp(uint256) external; function sign(uint256,bytes32) external returns(uint8,bytes32,bytes32);
    function addr(uint256) external returns(address); }
/// Exodus fix-first blockers, 2026-12-24. Local only, no deploy/gas.
contract BavFixFirstTest {
    VmF vm = VmF(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    BavStorageLedger ledger; BavProfileIdentity ident;
    address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
    address treasury=address(0x7); address affiliate=address(0xAF); uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg=new BoltedAudioValueRegistryV2(address(usdc),treasury, address(ledger),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000); ledger.setRegistry(address(reg));
        camp=new BoltedCommissionCampaignsV2(address(reg)); reg.setCommissionRouter(address(camp));
        ident=new BavProfileIdentity();
        address[4] memory who=[artist,fan,guest,affiliate];
        for(uint i=0;i<4;i++){usdc.mint(who[i],100000000);
          vm.prank(who[i]);usdc.approve(address(reg),type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
          vm.prank(who[i]);usdc.approve(address(ledger),type(uint256).max);}
        vm.prank(artist); track=reg.createTrack(570000, bytes32(uint256(0x7A4C)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){
        h=new bytes32[](n);for(uint i=0;i<n;i++)h[i]=bytes32(base+i);}
    // Buyer-signed slot intent (see BavLoopholeFixes signIntent pattern).
    function signIntent(uint pk,address seller,uint qty,uint price,address aff,uint bps,
        uint maxTotal,bytes32[] memory anchors,uint expiry) internal returns(bytes memory){
        bytes32 d=reg.slotIntentDigest(vm.addr(pk),seller,track,qty,price,aff,bps,maxTotal,anchors,expiry);
        bytes32 eth=keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",d));
        (uint8 v,bytes32 r,bytes32 s)=vm.sign(pk,eth);
        return abi.encodePacked(r,s,v);
    }
    // Paid playback/entry survive pause+freeze+delist; commerce stops.
    function testPaidPlaybackRemedy() public {
        reg.setEntryGate(track);
        vm.prank(fan); reg.mintCopy(track,1,580000,bytes32(uint256(101)));
        reg.setPaused(true,bytes32(uint256(1)));
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"paused paid key preserved");
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track,2,580000,bytes32(uint256(102)));
        reg.setPaused(false,bytes32(0)); reg.freezeTrack(track,true,bytes32(uint256(2)));
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"frozen paid key preserved");
        reg.freezeTrack(track,false,bytes32(0));
        vm.prank(artist); reg.delistTrack(track,true);
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"delisted paid key preserved");
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track,2,580000,bytes32(uint256(102)));
    }
    // Storage vesting claims earned amounts, never refunds prepayments.
    function testStorageNonRefundableClaim() public {
        bytes32 ch=bytes32(uint256(777));
        vm.prank(artist); ledger.prepay(ch,1000,1); // $0.01 minimum, 1y
        ledger.setAttestor(address(this)); ledger.markCommitted(ch,bytes32(uint256(5)),1000);
        vm.warp(block.timestamp+182 days);
        uint256 un=ledger.unearnedOf(ch);
        require(un==5_014,"residual1 unearned exact floor-linear");
        uint256 b=usdc.balanceOf(artist);
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch,un);
        require(usdc.balanceOf(artist)==b,"non-refundable prepayment");
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch,1);
        b=usdc.balanceOf(address(this));
        ledger.claimEarned(ch);
        require(usdc.balanceOf(address(this))-b==4_986,"residual1 earned exact floor-linear");
        require(!ledger.sweepAllowed(ch),"never delete still");
    }
    // Governance: two-step owner, timelocked router rotation.
    function testGovernance() public {
        address next=address(0xBEEF);
        vm.prank(fan); vm.expectRevert(); reg.proposeOwner(next);
        reg.proposeOwner(next);
        vm.prank(fan); vm.expectRevert(); reg.acceptOwnership();
        vm.prank(next); reg.acceptOwnership();
        require(reg.owner()==next,"owner accepted");
        BoltedCommissionCampaignsV2 camp2=new BoltedCommissionCampaignsV2(address(reg));
        vm.prank(next); reg.setCommissionRouter(address(camp2)); // proposes, not instant
        require(reg.commissionRouter()==address(camp),"router unchanged during timelock");
        vm.prank(next); vm.expectRevert(); reg.executeRouterRotation();
        vm.warp(block.timestamp+2 days);
        vm.prank(next); reg.executeRouterRotation();
        require(reg.commissionRouter()==address(camp2),"router rotated after delay");
    }
    // Indexes: collection/entry/pinned/settle bounded, exact after moves.
    function testIndexesExact() public {
        vm.prank(artist); reg.bulkMint(track,100,1,1000000,hashes(100,1000));
        vm.prank(fan); reg.bulkMint(track,100,101,58000000,hashes(100,2000));
        (uint[] memory page,,,,uint cursor)=reg.collectionPage(fan,0,100);
        require(page.length==100&&cursor==100,"holder page bounded exact");
        (page,,,,cursor)=reg.collectionPage(fan,cursor,100);
        require(page.length==0&&cursor==100,"page end exact");
        for(uint i=1;i<=3;i++){vm.prank(artist);reg.pinForSale(i,570000);}
        require(reg.pinnedCount(artist,track,570000)==3,"pin bucket count");
        vm.prank(artist); reg.pinForSale(1,450000); // re-pin moves bucket
        require(reg.pinnedCount(artist,track,570000)==2&&reg.pinnedCount(artist,track,450000)==1,"repin bucket exact");
        vm.prank(artist); reg.unpinFromSale(1);
        require(reg.pinnedCount(artist,track,450000)==0,"unpin bucket exact");
        vm.prank(artist); uint id=camp.createCampaign(track,570000,1000,0);
        // Settle needs the buyer's signed intent (expiry+sig): buyer needs a key.
        uint guestPk=0x6161; guest=vm.addr(guestPk);
        usdc.mint(guest,100000000); vm.prank(guest); usdc.approve(address(reg),type(uint256).max); vm.prank(guest); usdc.approve(address(ledger), type(uint256).max);
        uint expiry=block.timestamp+600;
        bytes memory sig=signIntent(guestPk,artist,2,570000,address(0),0,1160000,new bytes32[](0),expiry);
        vm.prank(guest); camp.buySlotDirect(id,2,1160000,expiry,sig);
        require(reg.pinnedCount(artist,track,570000)==0,"settle drains bucket");
        require(reg.balanceOf(guest)==2&&reg.balanceOf(artist)==98,"owner index exact");
    }
    // Self-dealing: no artist-fee waiver, buyer=affiliate blocked.
    function testSelfDealing() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,3000));
        uint b=usdc.balanceOf(artist); uint bt=usdc.balanceOf(treasury);
        vm.prank(artist); reg.sendCopy(1,fan); // artist sender: $0.02, artist leg to treasury
        require(b-usdc.balanceOf(artist)==20000,"artist send no waiver");
        require(usdc.balanceOf(treasury)-bt==20000,"both legs treasury");
        // fan pins, artist buys back: royalty leg to treasury, not waived
        vm.prank(fan); reg.pinForSale(1,570000);
        b=usdc.balanceOf(artist); bt=usdc.balanceOf(treasury);
        vm.prank(artist); reg.buyPinned(1,590000);
        require(b-usdc.balanceOf(artist)==590000,"artist buyback price+2c");
        require(usdc.balanceOf(treasury)-bt==20000,"buyback legs treasury");
        for(uint i=2;i<=3;i++){vm.prank(artist);reg.pinForSale(i,570000);}
        vm.prank(artist); uint id=camp.createCampaign(track,570000,1000,0);
        vm.prank(affiliate); camp.joinCampaign(id,500); vm.prank(affiliate); camp.pinSlot(id);
        vm.prank(affiliate); vm.expectRevert(); camp.buySlotViaAffiliateProfile(id,affiliate,1,1000000);
    }
    // 48C no badge: rename/release are wallet-profile label changes only.
    function testNoBadgeProfileRename() public {
        uint pk=0xBADC0DE; address a=vm.addr(pk);
        bytes32 n1=keccak256("name-one"); bytes32 n2=keccak256("name-two");
        uint expiry=block.timestamp+600;
        (uint8 v,bytes32 r,bytes32 s)=vm.sign(pk,ident.profileDigest(a,n1,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n1,"https://cdn.example/a.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        (v,r,s)=vm.sign(pk,ident.profileDigest(a,n2,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n2,"https://cdn.example/a.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        (bytes32 held,,,)=ident.profiles(a); require(held==n2,"rename label only");
        vm.prank(a); ident.releaseName();
        (held,,,)=ident.profiles(a); require(held==bytes32(0),"release label");
    }
    // Anchor proof is local-only: standing WOTS sig never goes on-chain.
    // Owner anchors pkHash; wrong owner/zero/duplicate revert; wrong
    // pkHash only self-locks and re-anchor heals.
    function testAnchorLocalProofOnly() public {
        vm.prank(fan); reg.registerProfile();
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(4242)));
        vm.prank(artist); reg.sendCopy(1,fan);
        vm.prank(guest); vm.expectRevert(); reg.anchorTokenWots(1,bytes32(uint256(11)));
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(1,bytes32(0));
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(11)));
        require(reg.canPlay(1,fan),"anchored plays");
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(12))); // self-lock heal path
        require(reg.tokenWotsPkHash(1)==bytes32(uint256(12)),"re-anchor heals");
    }
    function testFuzzStorageVesting(uint256 warpRaw) public {
        bytes32 ch=bytes32(uint256(888));
        vm.prank(artist); ledger.prepay(ch,1000,1);
        ledger.setAttestor(address(this)); ledger.markCommitted(ch,bytes32(uint256(6)),1000);
        vm.warp(block.timestamp+(warpRaw%400)*1 days);
        uint256 un=ledger.unearnedOf(ch);
        require(un<=10_000,"unearned bounded");
        if(un>0){uint b=usdc.balanceOf(artist);vm.prank(artist);vm.expectRevert();
            ledger.withdrawUnearned(ch,un);require(usdc.balanceOf(artist)==b,"fuzz no refund");}
    }
}
