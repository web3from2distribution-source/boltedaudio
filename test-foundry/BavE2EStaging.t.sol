// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol";
interface VmE { function prank(address) external; function expectRevert() external; }
/// Local staging only: simulated upload commit (contentHash/URIs) ->
/// register -> exact-price mint/play/sample/pin/buy/gift/Sync/entry.
/// No chain, wallet, server, or gas is touched.
contract BavE2EStagingTest {
    VmE vm = VmE(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
    address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
    address treasury=0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 /* CREATOR pinned */;
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){
        h=new bytes32[](n); for(uint i=0;i<n;i++) h[i]=bytes32(base+i);
    }
    function testE2EUploadRegisterMintPlaySamplePinBuyGiftSyncEntry() public {
        usdc=new MockUSDC2();
        reg=new BoltedAudioValueRegistryV2(address(usdc), address(new MockMintReadyLedger()),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
        camp=new BoltedCommissionCampaignsV2(address(reg)); vm.prank(treasury); reg.setCommissionRouter(address(camp));
        address[3] memory who=[artist,fan,guest];
        for(uint i=0;i<3;i++){usdc.mint(who[i],100000000);vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(reg),type(uint256).max);}
        // Simulated committed upload: deterministic ciphertext container is
        // represented by its plaintext hash + .boltenc URIs at registration.
        vm.prank(artist);
        uint track=reg.createTrack(570000,keccak256("57min-workpiece-plaintext"),MediaType.MP4,
          "https://cdn.example/master.boltenc","https://cdn.example/sample.boltenc","https://cdn.example/cover.png");
        require(track==1,"registered track 1");
        vm.prank(treasury); reg.setEntryGate(track);
        require(reg.canEnter(artist)&&!reg.canEnter(fan),"creator bypass, non-holder denied");
        uint b=usdc.balanceOf(artist);
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(101)));
        require(b-usdc.balanceOf(artist)==10000&&reg.canPlay(1,artist),"artist1 $0.01 and plays");
        vm.prank(fan); require(reg.hearSample(track)==0,"fan sample first paid");
        vm.prank(fan); require(reg.hearSample(track)==2,"fan sample repeat free code");
        b=usdc.balanceOf(fan);
        vm.prank(fan); reg.mintCopy(track,2,580000,bytes32(uint256(102)));
        require(b-usdc.balanceOf(fan)==580000&&reg.canPlay(2,fan)&&reg.canEnter(fan),"fan1 $0.58, plays, enters");
        // Exact bulk identity on same $0.57 work.
        b=usdc.balanceOf(artist);
        vm.prank(artist); reg.bulkMint(track,10,3,100000,hashes(10,200));
        require(b-usdc.balanceOf(artist)==100000,"artist10 $0.10");
        b=usdc.balanceOf(guest);
        vm.prank(guest); reg.bulkMint(track,10,13,5800000,hashes(10,300));
        require(b-usdc.balanceOf(guest)==5800000&&reg.canPlay(13,guest),"guest10 5.80 first token13");
        // Downstream ownership: artist bulk 3-12, guest bulk 13-22; pin3 and gifts4/5 stay artist-owned until transferred. Pin/buy exact token, anchored immediately.
        vm.prank(artist); reg.pinForSale(3,570000);
        b=usdc.balanceOf(guest);
        vm.prank(guest); reg.buyPinnedAndAnchor(3,590000,bytes32(uint256(401)));
        require(b-usdc.balanceOf(guest)==590000&&reg.canPlay(3,guest),"ruling1 pin buy price+0.02 split 50/50 seller=artist");
        // Gift with unknown recipient pattern: explicit pending-key, then
        // recipient Sync (anchorBatch) re-anchors and entry opens.
        address invitee=address(0x99); usdc.mint(invitee,1000000);
        vm.prank(invitee); usdc.approve(address(reg),type(uint256).max);
        vm.prank(invitee); reg.registerProfile();
        require(!reg.canEnter(invitee),"invitee non-holder denied");
        vm.prank(artist); reg.sendCopy(4,invitee);
        (uint8 reason,,bytes32 anchor)=reg.keyStatus(4,invitee);
        require(reason==4&&anchor==bytes32(0)&&!reg.canPlay(4,invitee)&&!reg.canEnter(invitee),"pending-key explicit");
        uint[] memory ids=new uint[](1); ids[0]=4;
        vm.prank(invitee); reg.anchorBatch(ids,hashes(1,402));
        require(reg.canPlay(4,invitee)&&reg.canEnter(invitee),"Sync re-anchor opens play+entry");
        // Known-pattern gift anchors atomically, no pending state.
        vm.prank(artist); reg.sendCopyAndAnchor(5,guest,bytes32(uint256(403)));
        require(reg.canPlay(5,guest),"anchored gift immediate");
        // Collection page is the one-file WOTS list source.
        (uint[] memory page,,bytes32[] memory anchors,uint8[] memory reasons,) =
          reg.collectionPage(guest,0,100);
        require(page.length==12&&anchors.length==12&&reasons.length==12,"guest collection lines");
        for(uint i=0;i<reasons.length;i++) require(reasons[i]==0,"all guest keys ready");
    }
}
