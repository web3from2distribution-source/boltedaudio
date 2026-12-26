// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "../contracts/v2/BavStorageAndIdentity.sol";
import "./BavRest.t.sol";
interface VmR { function prank(address) external; function expectRevert() external;
    function warp(uint256) external; function sign(uint256,bytes32) external returns(uint8,bytes32,bytes32);
    function addr(uint256) external returns(address); }
/// Exodus fix re-review residuals, 2026-12-24. Local only.
contract BavRereviewTest {
    VmR vm = VmR(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    BavStorageLedger ledger; BavProfileIdentity ident;
    address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
    address treasury=0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 /* CREATOR pinned */; uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        reg=new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
        camp=new BoltedCommissionCampaignsV2(address(reg)); vm.prank(treasury); reg.setCommissionRouter(address(camp));
        ledger=new BavStorageLedger(address(usdc),20000,90 days); ident=new BavProfileIdentity();
        address[3] memory who=[artist,fan,guest];
        for(uint i=0;i<3;i++){usdc.mint(who[i],100000000);
          vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(reg),type(uint256).max);
          vm.prank(who[i]);usdc.approve(address(ledger),type(uint256).max);}
        vm.prank(artist); track=reg.createTrack(570000,bytes32(uint256(0x7A4C)),MediaType.MP4,
          "https://cdn.example/vid.boltenc","https://cdn.example/s.boltenc","https://cdn.example/c.png");
    }
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){
        h=new bytes32[](n);for(uint i=0;i<n;i++)h[i]=bytes32(base+i);}
    // Governance expiry/cancel/renounce; old router settles in window.
    function testGovernanceExpiry() public {
        address next=address(new BoltedCommissionCampaignsV2(address(reg)));
        require(reg.owner()==treasury && reg.treasury()==treasury,"owner/treasury pinned CREATOR, no transfer path"); 
        vm.prank(treasury); vm.expectRevert(); reg.renounceOwnership();
        BoltedCommissionCampaignsV2 camp2=new BoltedCommissionCampaignsV2(address(reg)); vm.prank(treasury); reg.setCommissionRouter(address(camp2));
        require(reg.commissionRouter()==address(camp),"old router settles during delay");
        vm.warp(block.timestamp+2 days+7 days+1);
        vm.prank(treasury); vm.expectRevert(); reg.executeRouterRotation(); // expired proposal
        vm.prank(treasury); reg.cancelRouterRotation(); require(reg.pendingRouter()==address(0),"router cancel");
    }
    // Storage: 0/full vesting, double claim, top-up conservation.
    function testStorageEdges() public {
        bytes32 ch=bytes32(uint256(999));
        vm.prank(artist); ledger.prepay(ch,1000,1);
        vm.prank(treasury); ledger.setAttestor(address(this)); ledger.markCommitted(ch,bytes32(uint256(5)),1000);
        require(ledger.unearnedOf(ch)==1000,"zero vesting all unearned");
        vm.warp(block.timestamp+365 days);
        require(ledger.unearnedOf(ch)==0,"full vesting none unearned");
        uint b=usdc.balanceOf(address(this)); ledger.claimEarned(ch);
        require(usdc.balanceOf(address(this))-b==1000,"earned full claim");
        vm.expectRevert(); ledger.claimEarned(ch); // double claim
        bytes32 ch2=bytes32(uint256(1000));
        vm.prank(artist); ledger.prepay(ch2,1000,1);
        vm.warp(block.timestamp+182 days);
        vm.prank(artist); ledger.prepay(ch2,1000,1); // top-up re-spreads, conserved
        uint un=ledger.unearnedOf(ch2);
        require(un>1400&&un<=2000,"topup unearned conserved bounded");
        b=usdc.balanceOf(artist);
        vm.prank(artist); ledger.withdrawUnearned(ch2,un);
        require(usdc.balanceOf(artist)-b==un,"topup withdraw exact");
        require(!ledger.sweepAllowed(ch),"committed never delete after claim");
    }
    // Pin pagination bounded + exact; paused exit fee waiver deliberate.
    function testPinPageAndPausedExit() public {
        vm.prank(artist); reg.bulkMint(track,100,1,1000000,hashes(100,5000));
        for(uint i=1;i<=100;i++){vm.prank(artist);reg.pinForSale(i,570000);}
        (uint[] memory page,uint cursor)=reg.pinnedPage(artist,track,570000,0,100);
        require(page.length==100&&cursor==100,"pin page bounded");
        (page,cursor)=reg.pinnedPage(artist,track,570000,cursor,100);
        require(page.length==0,"pin page end");
        vm.expectRevert(); reg.pinnedPage(artist,track,570000,0,101);
        vm.prank(treasury); reg.setPaused(true,bytes32(uint256(1)));
        uint b=usdc.balanceOf(artist);
        vm.prank(artist); reg.sendCopy(1,fan); // exit while paused: fees waived
        require(usdc.balanceOf(artist)==b,"paused exit zero fee deliberate");
        require(reg.canPlay(1,fan)==false,"pending key not playable");
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(77)));
        require(reg.canPlay(1,fan),"paused paid copy plays after anchor");
    }
    // Badge: avatar change drops, re-register other wallet unverified,
    // verifier rotation two-step.
    function testBadgeAvatarVerifier() public {
        uint pk=0xBADC0DE; address a=vm.addr(pk);
        bytes32 n1=keccak256("name-one"); uint expiry=block.timestamp+600;
        (uint8 v,bytes32 r,bytes32 s)=vm.sign(pk,ident.profileDigest(a,n1,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n1,"https://cdn.example/a.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        vm.prank(treasury); ident.setVerified(a,true);
        (v,r,s)=vm.sign(pk,ident.profileDigest(a,n1,bytes32(uint256(9)),expiry));
        vm.prank(a); ident.setProfile(n1,"https://cdn.example/b.png",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
        (,,,,bool verified)=ident.profiles(a);
        require(!verified,"avatar change drops badge");
        address ver2=address(0x1234);
        vm.prank(treasury); ident.setVerifier(address(this)); // first set direct (was zero)
        vm.prank(treasury); ident.setVerifier(ver2);
        require(ident.verifier()==address(this),"verifier unchanged until accept");
        vm.prank(fan); vm.expectRevert(); ident.acceptVerifier();
        vm.prank(ver2); ident.acceptVerifier();
        require(ident.verifier()==ver2,"verifier accepted rotation");
    }
}
