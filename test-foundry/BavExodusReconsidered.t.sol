// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol";
interface Vm4 { function prank(address) external; function expectRevert() external; }
/// Exodus bav-uniform-review reconsidered (2026-12-24): explicit
/// PendingKey/Revoked, creator receipt truth incl. treasury==creator,
/// qty boundaries, zero-price/other-creator, Sync idempotent, no
/// creator/masterkey play bypass, other-wallet line claim rejected.
contract BavExodusReconsideredTest {
    Vm4 vm = Vm4(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger;
    address artist=address(0xA1); address fan=address(0xF1);
    address other=address(0xB2); address treasury=address(0x7); uint256 track;
    function setUp() public {
        usdc=new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg=new BoltedAudioValueRegistryV2(address(usdc),treasury, address(ledger),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000); ledger.setRegistry(address(reg));
        address[3] memory who=[artist,fan,other];
        for(uint i=0;i<3;i++){usdc.mint(who[i],100000000);vm.prank(who[i]);usdc.approve(address(reg),type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);}
        vm.prank(artist); track=reg.createTrack(570000, bytes32(uint256(0x57)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
    }
    function hashes(uint n,uint base) internal pure returns(bytes32[] memory h){h=new bytes32[](n);for(uint i=0;i<n;i++)h[i]=bytes32(base+i);}
    function testKeyStatesPendingRevokedAnchored() public {
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(101)));
        require(reg.keyStateOf(1)==1,"mint anchored state");
        vm.prank(artist); reg.sendCopy(1,fan);
        require(reg.keyStateOf(1)==2,"explicit PendingKey, not ambiguous zero");
        (uint8 r,,)=reg.keyStatus(1,fan); require(r==4&&!reg.canPlay(1,fan),"pending not playable");
        uint[] memory ids=new uint[](1); ids[0]=1;
        vm.prank(fan); reg.anchorBatch(ids,hashes(1,102)); // Sync
        require(reg.keyStateOf(1)==1&&reg.canPlay(1,fan),"sync anchored");
        vm.prank(fan); reg.anchorBatch(ids,hashes(1,102)); // repeat Sync idempotent
        require(reg.canPlay(1,fan)&&reg.tokenWotsPkHash(1)==bytes32(uint256(102)),"repeat sync same");
        vm.prank(fan); reg.revokeAnchor(1);
        require(reg.keyStateOf(1)==3,"explicit Revoked");
        (r,,)=reg.keyStatus(1,fan); require(r==8&&!reg.canPlay(1,fan),"revoked reason distinct");
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(103)));
        require(reg.keyStateOf(1)==1&&reg.canPlay(1,fan),"re-anchor heals");
        require(reg.keyStateOf(999)==0,"no token state none");
    }
    function testNoCreatorOrMasterkeyPlayBypass() public {
        reg.setEntryGate(track);
        require(reg.canEnter(artist),"creator entry bypass (Mr Redd sole bypass)");
        require(!reg.canPlay(1,artist),"creator no copy = no play bypass");
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(201)));
        vm.prank(artist); reg.sendCopy(1,fan); // pending
        require(!reg.canPlay(1,fan)&&!reg.canEnter(fan),"pending masterkey opens nothing");
        require(!reg.canPlay(1,artist),"ex-owner creator cannot play gifted copy");
        require(!reg.canPlay(1,other),"non-holder denied");
    }
    function testOtherWalletLineClaimRejected() public {
        vm.prank(artist); reg.bulkMint(track,10,1,100000,hashes(10,300));
        vm.prank(fan); reg.mintCopy(track,11,580000,bytes32(uint256(999)));
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(11,bytes32(uint256(300))); // artist line
        require(reg.tokenWotsPkHash(11)==bytes32(uint256(999)),"claim rejected atomic");
    }
    function testCreatorEdgesMinPriceOtherCreatorQtyBounds() public {
        vm.prank(other); vm.expectRevert(); reg.createTrack(449999, bytes32(uint256(0xF)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        vm.prank(other); uint free=reg.createTrack(450000, bytes32(uint256(0xF)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 45, false, 1000000);
        (uint a,uint t,uint tot)=reg.quoteMint(other,free,1);
        require(a==0&&t==10000&&tot==10000,"min-price creator $0.01 gross");
        (a,t,tot)=reg.quoteMint(fan,free,1);
        require(a==450000&&tot==460000,"min-price fan $0.46");
        (a,t,tot)=reg.quoteMint(other,track,1); // other creator, not this track's
        require(a==570000&&tot==580000,"other-creator pays price+$0.01");
        uint[4] memory bad=[uint(0),2,9,10001];
        for(uint i=0;i<4;i++){ vm.expectRevert(); reg.quoteMint(artist,track,bad[i]); }
        (a,t,tot)=reg.quoteMint(artist,track,100);
        require(a==0&&t==1000000&&tot==1000000,"creator bulk100 $1+gas");
        (a,t,tot)=reg.quoteMint(fan,track,100);
        require(a==57000000&&tot==58000000,"fan bulk100 exact");
    }
    function testTreasuryEqualsCreatorReceiptTruth() public {
        BavStorageLedger ledger2=new BavStorageLedger(address(usdc),450,90 days);
        BoltedAudioValueRegistryV2 r2=new BoltedAudioValueRegistryV2(address(usdc),artist, address(ledger2),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
        ledger2.setRegistry(address(r2)); ledger2.setEarnedPayee(artist);
        vm.prank(artist); usdc.approve(address(r2),type(uint256).max);
        vm.prank(artist); usdc.approve(address(ledger2),type(uint256).max);
        vm.prank(artist); uint tr=r2.createTrack(570000, bytes32(uint256(0x57)), MediaType.MP4, "https://cdn.example/vid.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), "https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png", 57, false, 1000000);
        uint before=usdc.balanceOf(artist);
        vm.prank(artist); r2.mintCopy(tr,1,10000,bytes32(uint256(401)));
        require(usdc.balanceOf(artist)==before,"treasury==creator: no leg moved, none reported paid");
        require(r2.canPlay(1,artist),"copy anchored playable");
    }
    function testExact57BalanceDeltas() public {
        uint a0=usdc.balanceOf(artist); uint f0=usdc.balanceOf(fan); uint t0=usdc.balanceOf(treasury);
        vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(501)));
        require(a0-usdc.balanceOf(artist)==10000&&usdc.balanceOf(treasury)-t0==10000,"artist1 delta $0.01");
        vm.prank(fan); reg.mintCopy(track,2,580000,bytes32(uint256(502)));
        require(f0-usdc.balanceOf(fan)==580000,"fan1 delta $0.58");
        require(usdc.balanceOf(artist)==a0-10000+570000,"artist received price leg");
    }
}
