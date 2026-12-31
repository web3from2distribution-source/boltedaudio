// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BavStorageLedger.sol";
import "../contracts/v2/BavProfileIdentity.sol";
import "./BavRest.t.sol";
interface Vm44 { function prank(address) external; function expectRevert() external;
    function warp(uint256) external; function addr(uint256) external returns(address);
    function sign(uint256,bytes32) external returns(uint8,bytes32,bytes32); }
contract BavRulings44To48Test {
    Vm44 vm = Vm44(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BavStorageLedger ledger; BavProfileIdentity ident;
    address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
    string cover="https://cdn.example/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png";
    function setUp() public {
        usdc=new MockUSDC2();
        ledger = new BavStorageLedger(address(usdc), 450, 90 days);
        reg=new BoltedAudioValueRegistryV2(address(usdc),address(0x7), address(ledger),
          BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000); ledger.setRegistry(address(reg));
        ident=new BavProfileIdentity();
        address[3] memory who=[artist,fan,guest];
        for(uint i=0;i<3;i++){usdc.mint(who[i],100000000);
          vm.prank(who[i]);usdc.approve(address(reg),type(uint256).max); vm.prank(who[i]); usdc.approve(address(ledger), type(uint256).max);
          vm.prank(who[i]);usdc.approve(address(ledger),type(uint256).max);}
    }
    function test44ExpiredUnverifiedClaimReclaimableVerifiedPermanent() public {
        bytes32 ch=bytes32(uint256(0x44));
        vm.prank(guest); ledger.prepay(ch,36500,1); // tiny squat claim
        vm.prank(artist); vm.expectRevert(); ledger.prepay(ch,1000,1);
        vm.warp(block.timestamp+7 days+1);
        uint before=usdc.balanceOf(guest);
        vm.prank(artist); ledger.prepay(ch,1000,1);
        require(usdc.balanceOf(guest)==before,"residual2: no push on takeover");
        require(ledger.pendingUnearnedRefund(guest)==9_809,"residual2: unearned credited exact");
        uint payeeBefore=usdc.balanceOf(address(this));
        ledger.claimEarned(ch);
        uint earned=usdc.balanceOf(address(this))-payeeBefore; require(earned==191,"residual1: earned exact floor-linear");
        vm.prank(guest); ledger.withdrawUnearnedRefund();
        require(usdc.balanceOf(guest)==before+9_809,"residual2: pull withdraw exact");
        ledger.setAttestor(guest); // past 7d wiring window: proposal (fix 2)
        vm.warp(block.timestamp+2 days); ledger.executeAttestorRotation();
        vm.prank(guest); ledger.markCommitted(ch,bytes32(uint256(0xAA)),1000);
        require(ledger.claimExpiresAt(ch)==0,"verified claim permanent");
        vm.warp(block.timestamp+365 days);
        vm.prank(fan); vm.expectRevert(); ledger.prepay(ch,1000,1);
    }
    function test45SampleMandatory46NoPriceCap() public {
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(450000, bytes32(uint256(1)), MediaType.MP3, "https://cdn.example/a.boltenc", "", bytes32(uint256(0x5A17)), cover, 45, false, 1000000);
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(449999, bytes32(uint256(2)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), cover, 45, false, 1000000);
        vm.prank(artist);
        uint id=reg.createTrack(1000000000000, bytes32(uint256(3)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), cover, 57, false, 1000000);
        require(id==1,"no price cap above 45c floor");
    }
    function test47RegenerateAnchorAndAnyNftEntry() public {
        vm.prank(artist); uint t1=reg.createTrack(570000, bytes32(uint256(11)), MediaType.MP3, "https://cdn.example/a.boltenc", "https://cdn.example/s.boltenc", bytes32(uint256(0x5A17)), cover, 57, false, 1000000);
        vm.prank(artist); uint t2=reg.createTrack(570000, bytes32(uint256(12)), MediaType.MP3, "https://cdn.example/b.boltenc", "https://cdn.example/s2.boltenc", bytes32(uint256(0x5A17)), cover, 57, false, 1000000);
        reg.setEntryGate(t1);
        vm.prank(fan); reg.mintCopy(t2,1,10000000,bytes32(uint256(777))); // other work, not entry track
        require(reg.canEnter(fan)&&reg.entryKeyToken(fan)==1,"any BAV NFT enters");
        // Regenerated key file: revoke old line, anchor fresh line.
        vm.prank(fan); reg.revokeAnchor(1);
        require(!reg.canEnter(fan),"revoked closes");
        vm.prank(fan); reg.anchorTokenWots(1,bytes32(uint256(778)));
        require(reg.canEnter(fan)&&reg.canPlay(1,fan),"regenerated line heals");
        vm.prank(fan); vm.expectRevert(); reg.anchorTokenWots(1,bytes32(uint256(777)));
    }
    function test48DuplicateWalletProfileNoBadge() public {
        bytes32 name=keccak256("same-name"); uint expiry=block.timestamp+600;
        uint[2] memory pks=[uint(0x1111),uint(0x2222)];
        for(uint i=0;i<2;i++){address a=vm.addr(pks[i]);
          (uint8 v,bytes32 r,bytes32 s)=vm.sign(pks[i],ident.profileDigest(a,name,bytes32(uint256(9)),expiry));
          vm.prank(a); ident.setProfile(name,"",bytes32(uint256(9)),expiry,abi.encodePacked(r,s,v));
          (bytes32 held,,,)=ident.profiles(a); require(held==name,"duplicate wallet profile");}
    }
}
