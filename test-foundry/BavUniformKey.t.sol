// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol";
interface Vm3 { function prank(address) external; function expectRevert() external;
    function addr(uint256) external returns(address);
    function sign(uint256,bytes32) external returns(uint8,bytes32,bytes32); }
contract BavUniformKeyTest {
    Vm3 vm = Vm3(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger; BoltedCommissionCampaignsV2 camp;
    address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
    address treasury=address(0x7); address affiliate=address(0xAF); uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg=new BoltedAudioValueRegistryV2(address(usdc),treasury, address(ledger),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000); ledger.setRegistry(address(reg));
        camp=new BoltedCommissionCampaignsV2(address(reg)); reg.setCommissionRouter(address(camp));
        address[4] memory who=[artist,fan,guest,affiliate];
        for(uint i=0;i<4;i++){usdc.mint(who[i],100000000);vm.prank(who[i]);usdc.approve(address(reg),type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);}
        vm.prank(artist); track=reg.createTrack(570000, bytes32(uint256(0x7A4C)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){h=new bytes32[](n);for(uint i=0;i<n;i++)h[i]=bytes32(base+i);}
    // Buyer-signed slot intent (see BavLoopholeFixes signIntent pattern).
    function signIntent(uint pk,address seller,uint qty,uint price,address aff,uint bps,
        uint maxTotal,bytes32[] memory anchors,uint expiry) internal returns(bytes memory){
        bytes32 d=reg.slotIntentDigest(vm.addr(pk),seller,track,qty,price,aff,bps,maxTotal,anchors,expiry);
        bytes32 eth=keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",d));
        (uint8 v,bytes32 r,bytes32 s)=vm.sign(pk,eth);
        return abi.encodePacked(r,s,v);
    }
    function testAnchoredGiftImmediateKeyAndEntry() public {
        reg.setEntryGate(track);
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(1001)));
        vm.prank(artist); reg.sendCopyAndAnchor(1,fan,bytes32(uint256(1002)));
        // Gift anchor is only a proposal: PendingKey until recipient anchors.
        require(!reg.canPlay(1,fan)&&!reg.canEnter(fan),"gift key pending until recipient anchors");
        require(reg.proposedAnchor(1)==bytes32(uint256(1002))&&reg.tokenWotsPkHash(1)==bytes32(0),
            "proposed line not standing");
        (uint8 reason,uint256 tid,bytes32 anchor)=reg.keyStatus(1,fan);
        require(reason==4&&tid==track&&anchor==bytes32(0),"pending key status");
        require(reg.anchorUsedBy(bytes32(uint256(1001)))==0&&reg.anchorTombstoned(bytes32(uint256(1001))),
            "seller line tombstoned, never reusable");
        // Recipient consent: anchoring the proposed line in their own tx.
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(1002)));
        require(reg.canPlay(1,fan)&&reg.canEnter(fan),"recipient-anchored gift key opens");
        (reason,tid,anchor)=reg.keyStatus(1,fan);
        require(reason==0&&tid==track&&anchor==bytes32(uint256(1002)),"key status");
        require(reg.proposedAnchor(1)==bytes32(0),"proposal consumed");
    }
    function testAnchoredBatchAndCollectionPage() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,2000));
        uint[] memory ids=new uint[](3); ids[0]=1;ids[1]=2;ids[2]=3;
        vm.prank(artist); reg.sendBatchAndAnchor(ids,fan,hashes(3,2100));
        // Batch gift anchors are proposals: PendingKey per copy until the
        // recipient anchors their own lines.
        for(uint i=1;i<=3;i++) require(!reg.canPlay(i,fan)
            &&reg.proposedAnchor(i)==bytes32(2100+i-1)&&reg.tokenWotsPkHash(i)==bytes32(0),
            "batch gift pending");
        vm.prank(fan); reg.anchorBatch(ids,hashes(3,2100));
        for(uint i=1;i<=3;i++) require(reg.canPlay(i,fan),"batch key opens on recipient anchor");
        (uint[] memory page,uint[] memory tracks,bytes32[] memory anchors,uint8[] memory reasons,uint cursor)=
          reg.collectionPage(fan,0,2);
        require(page.length==2&&tracks[0]==track&&anchors[1]==bytes32(uint256(2101))&&reasons[0]==0,"page1");
        (page,,anchors,,cursor)=reg.collectionPage(fan,cursor,2);
        require(page.length==1&&page[0]==3&&anchors[0]==bytes32(uint256(2102)),"page2");
        vm.expectRevert(); reg.collectionPage(fan,0,0);
        vm.expectRevert(); reg.collectionPage(fan,0,101);
    }
    function testAnchoredCampaignDirectAndAffiliate() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,3000));
        for(uint i=1;i<=4;i++){vm.prank(artist);reg.pinForSale(i,570000);}
        vm.prank(artist); uint id=camp.createCampaign(track,570000,1000,0);
        // Campaign buys settle only on a buyer-signed intent (expiry+sig
        // binding qty/price/affiliate/bps/maxTotal/anchors): buyers need keys.
        uint fanPk=0xF1F1; fan=vm.addr(fanPk);
        usdc.mint(fan,100000000); vm.prank(fan); usdc.approve(address(reg),type(uint256).max); vm.prank(fan); usdc.approve(address(ledger), type(uint256).max);
        uint expiry=block.timestamp+600;
        bytes memory sig=signIntent(fanPk,artist,2,570000,address(0),0,1160000,hashes(2,3100),expiry);
        vm.prank(fan); camp.buySlotDirectAndAnchor(id,2,1160000,hashes(2,3100),expiry,sig);
        require(reg.canPlay(1,fan)&&reg.canPlay(2,fan),"direct slot keys immediate");
        vm.prank(affiliate); camp.joinCampaign(id,500);
        vm.prank(affiliate); camp.pinSlot(id);
        uint guestPk=0x6161; guest=vm.addr(guestPk);
        usdc.mint(guest,100000000); vm.prank(guest); usdc.approve(address(reg),type(uint256).max); vm.prank(guest); usdc.approve(address(ledger), type(uint256).max);
        sig=signIntent(guestPk,artist,2,570000,affiliate,1000,1160000,hashes(2,3200),expiry);
        vm.prank(guest); camp.buySlotViaAffiliateProfileAndAnchor(id,affiliate,2,1160000,hashes(2,3200),expiry,sig);
        require(reg.canPlay(3,guest)&&reg.canPlay(4,guest),"affiliate slot keys immediate");
    }
    function testAnchoredMoveRejectsZeroDuplicateWrongLengthAtomically() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,4000));
        vm.prank(artist); vm.expectRevert(); reg.sendCopyAndAnchor(1,fan,bytes32(0));
        vm.prank(artist); vm.expectRevert(); reg.sendCopyAndAnchor(1,fan,bytes32(uint256(4001))); // own other token line
        require(reg.ownerOf(1)==artist&&reg.canPlay(1,artist),"atomic unchanged");
        uint[] memory ids=new uint[](2);ids[0]=1;ids[1]=2;
        bytes32[] memory dup=new bytes32[](2);dup[0]=bytes32(uint256(4100));dup[1]=dup[0];
        vm.prank(artist); vm.expectRevert(); reg.sendBatchAndAnchor(ids,fan,dup);
        require(reg.ownerOf(1)==artist&&reg.ownerOf(2)==artist,"batch atomic");
        vm.prank(artist); vm.expectRevert(); reg.sendBatchAndAnchor(ids,fan,hashes(1,4200));
    }
    function testPendingKeyExplicitAndSyncAnchorRecovery() public {
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(5001)));
        vm.prank(artist); reg.sendCopy(1,fan); // recipient pattern unknown yet
        (uint8 reason,,bytes32 anchor)=reg.keyStatus(1,fan);
        require(reason==4&&anchor==bytes32(0)&&!reg.canPlay(1,fan),"pending key explicit");
        vm.prank(fan); reg.anchorBatch(_one(1),hashes(1,5002)); // Sync auto-anchor tx
        require(reg.canPlay(1,fan),"sync anchored");
        (reason,,)=reg.keyStatus(999,fan); require(reason==7,"missing token reason");
        (uint[] memory page,,,,uint cursor)=reg.collectionPage(address(0),999,100);
        require(page.length==0&&cursor==0,"empty collection page cursor clamps to holder length");
    }
    function _one(uint id) internal pure returns(uint[] memory a){a=new uint[](1);a[0]=id;}
    function testAnchorBatchDuplicatePkAtomic() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,6000));
        uint[] memory ids=new uint[](2);ids[0]=1;ids[1]=2;
        bytes32[] memory dup=new bytes32[](2);dup[0]=bytes32(uint256(6100));dup[1]=dup[0];
        vm.prank(artist); vm.expectRevert(); reg.anchorBatch(ids,dup);
        require(reg.tokenWotsPkHash(1)==bytes32(uint256(6000)),"anchor unchanged atomic");
    }
    function testFuzzCollectionPage(uint256 seed) public {
        uint qty=10+(seed%91); // bulk bounds
        vm.prank(artist); reg.bulkMint(track,qty,1,qty*10000,hashes(qty,7000));
        uint cursor=0; uint seen=0;
        while(true){(uint[] memory page,,,uint8[] memory reasons,uint next)=reg.collectionPage(artist,cursor,7);
          if(page.length==0) break; seen+=page.length;
          for(uint i=0;i<page.length;i++) require(reasons[i]==0,"all keys ready");
          require(next>cursor,"cursor advances"); cursor=next;}
        require(seen==qty,"collection complete exactly once");
    }
    function testFuzzAnchoredGift(uint256 seed) public {
        bytes32 mine=bytes32(keccak256(abi.encode("mine",seed)));
        bytes32 theirs=bytes32(keccak256(abi.encode("theirs",seed)));
        vm.prank(artist); reg.mintCopy(track,1,10000,mine);
        vm.prank(artist); reg.sendCopyAndAnchor(1,fan,theirs);
        // Proposed only: PendingKey, nothing standing, seller line tombstoned.
        require(!reg.canPlay(1,fan)&&reg.proposedAnchor(1)==theirs
            &&reg.tokenWotsPkHash(1)==bytes32(0)&&reg.anchorTombstoned(mine),"fuzz gift pending");
        vm.prank(fan); reg.anchorTokenWots(1,theirs);
        require(reg.canPlay(1,fan)&&reg.tokenWotsPkHash(1)==theirs,"fuzz gift key");
    }
}
