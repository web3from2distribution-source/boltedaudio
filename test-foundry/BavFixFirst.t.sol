// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageAndIdentity.sol";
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
    address treasury=0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 /* CREATOR pinned */; address affiliate=address(0xAF); uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        reg=new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
        camp=new BoltedCommissionCampaignsV2(address(reg)); vm.prank(treasury); reg.setCommissionRouter(address(camp));
        ledger=new BavStorageLedger(address(usdc),20000,90 days); ident=new BavProfileIdentity();
        address[4] memory who=[artist,fan,guest,affiliate];
        for(uint i=0;i<4;i++){usdc.mint(who[i],100000000);
          vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(reg),type(uint256).max);
          vm.prank(who[i]);usdc.approve(address(ledger),type(uint256).max);}
        vm.prank(artist); track=reg.createTrack(570000,bytes32(uint256(0x7A4C)),MediaType.MP4,
          "https://cdn.example/vid.boltenc","https://cdn.example/s.boltenc","https://cdn.example/c.png");
    }
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){
        h=new bytes32[](n);for(uint i=0;i<n;i++)h[i]=bytes32(base+i);}
    // Mr Redd ruling 2A collectible standard: paid owned play NEVER revoked; pause/freeze/delist = new commerce + sample only.
    function testPaidPlaybackRemedy() public {
        vm.prank(treasury); reg.setEntryGate(track);
        vm.prank(fan); reg.mintCopy(track,1,580000,bytes32(uint256(101)));
        vm.prank(treasury); reg.setPaused(true,bytes32(uint256(1)));
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"ruling2A pause paid play never revoked"); vm.prank(guest); vm.expectRevert(); reg.hearSample(track);
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track,2,580000,bytes32(uint256(102)));
        vm.prank(treasury); reg.setPaused(false,bytes32(0)); vm.prank(treasury); reg.freezeTrack(track,true,bytes32(uint256(2)));
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"ruling2A freeze paid play never revoked"); vm.prank(guest); vm.expectRevert(); reg.hearSample(track);
        vm.prank(treasury); reg.freezeTrack(track,false,bytes32(0));
        vm.prank(artist); reg.delistTrack(track,true);
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"ruling2A delist paid play never revoked"); vm.prank(guest); vm.expectRevert(); reg.hearSample(track);
        vm.prank(guest); vm.expectRevert(); reg.mintCopy(track,2,580000,bytes32(uint256(102)));
    }
    // Mr Redd ruling 3A: storage vesting, unearned withdrawable, committed never-delete, refund pre-commit only.
    function testStorageWithdrawClaim() public {
        bytes32 ch=bytes32(uint256(777));
        vm.prank(artist); ledger.prepay(ch,1000,1); // 1000 base units, 1y
        vm.prank(treasury); ledger.setAttestor(address(this)); ledger.markCommitted(ch,bytes32(uint256(5)),1000); require(ledger.mintReady(ch),"ruling5 mintReady in window");
        vm.warp(block.timestamp+182 days);
        uint256 un=ledger.unearnedOf(ch);
        require(un>490&&un<510,"half unearned");
        require(!ledger.mintReady(ch),"ruling5 HIGH stale mintReady expired at 182d"); uint256 b=usdc.balanceOf(artist); vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch,un); // grace-abuse clawback in locked year reverts
        vm.warp(block.timestamp+183 days); // locked year fully earned
        require(usdc.balanceOf(artist)==b,"ruling5 first prepaid year locked, no clawback");
        vm.prank(artist); vm.expectRevert(); ledger.withdrawUnearned(ch,1);
        b=usdc.balanceOf(treasury);
        ledger.claimEarned(ch);
        require(usdc.balanceOf(treasury)-b==1000,"ruling5 HIGH earned pays owner not attestor");
        require(!ledger.sweepAllowed(ch),"ruling3A committed never-delete"); vm.prank(artist); vm.expectRevert(); ledger.refundUnused(ch); bytes32 ch2=bytes32(uint256(778)); vm.prank(artist); ledger.prepay(ch2,500,1); uint256 b2=usdc.balanceOf(artist); vm.prank(artist); ledger.refundUnused(ch2); require(usdc.balanceOf(artist)-b2==500,"ruling3A refund pre-commit only"); vm.prank(treasury); ledger.setPricing(9,90 days); require(ledger.quotePrepay(1_000_000_000,1)==450_000,"ruling4 $0.45/GB/year exact micro"); require(ledger.quotePrepay(10_000_000,1)==4_500,"ruling4 10MB/year 4500 micro"); uint256 un2=ledger.unearnedOf(ch); vm.prank(artist); ledger.prepay(ch,1000,1); require(ledger.unearnedOf(ch)>un2,"ruling4 top-up continuous vesting addition");
    }
    // Governance: two-step owner, timelocked router rotation.
    function testGovernance() public {
        // Mr. Redd ruling: owner/treasury pinned to CREATOR, no transfer path exists.
        require(reg.owner()==treasury && reg.treasury()==treasury,"pinned");
        vm.prank(fan); vm.expectRevert(); reg.setPaused(true,bytes32(uint256(1)));
        vm.prank(treasury); vm.expectRevert(); reg.renounceOwnership();
        address router2=address(new BoltedCommissionCampaignsV2(address(reg)));
        vm.prank(treasury); reg.setCommissionRouter(router2);
        vm.prank(treasury); vm.expectRevert(); reg.executeRouterRotation();
        vm.warp(block.timestamp+2 days); vm.prank(treasury); reg.executeRouterRotation();
        require(reg.commissionRouter()==router2,"router after timelock");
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
        vm.prank(guest); camp.buySlotDirect(id,2,1160000);
        require(reg.pinnedCount(artist,track,570000)==0,"settle drains bucket");
        require(reg.ownerTokenCount(guest)==2&&reg.ownerTokenCount(artist)==98,"owner index exact");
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
    // Badge drops on rename/metadata/release, kept on avatar-only same name+meta.
    function testBadgeRename() public {
        uint pk=0xBADC0DE; address a=vm.addr(pk);
        bytes32 n1=keccak256("name-one"); bytes32 n2=keccak256("name-two");
        uint expiry=block.timestamp+600;
        (uint8 v,bytes32 r,bytes32 s)=vm.sign(pk,ident.profileDigest(a,n1,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n1,"https://cdn.example/a.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        vm.prank(treasury); ident.setVerified(a,true);
        (v,r,s)=vm.sign(pk,ident.profileDigest(a,n2,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n2,"https://cdn.example/a.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        (,,,,bool verified)=ident.profiles(a);
        require(!verified,"badge dropped on rename");
        vm.prank(treasury); ident.setVerified(a,true);
        vm.prank(a); ident.releaseName();
        (,,,,verified)=ident.profiles(a);
        require(!verified,"badge dropped on release");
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
        vm.prank(treasury); ledger.setAttestor(address(this)); ledger.markCommitted(ch,bytes32(uint256(6)),1000);
        vm.warp(block.timestamp+(warpRaw%400)*1 days);
        uint256 un=ledger.unearnedOf(ch);
        require(un<=1000,"unearned bounded");
        if(un>0){uint b=usdc.balanceOf(artist);vm.prank(artist);vm.expectRevert();ledger.withdrawUnearned(ch,un); // ruling5 locked first year at any warp<365d
            require(usdc.balanceOf(artist)==b,"fuzz ruling5 no clawback");}
    }
}
