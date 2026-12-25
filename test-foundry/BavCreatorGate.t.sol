// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "../contracts/v2/BoltedAudioValueRegistryV2.sol";
import "../contracts/v2/BoltedCommissionCampaignsV2.sol";
import "./BavRest.t.sol";
/// CREATOR pinning + account gate + gateway entry + flat $0.02 splits.
/// CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27 (owner+treasury).
interface VmCG { function prank(address) external; function expectRevert(bytes4) external; } contract BavCreatorGateTest { // VmCG above: local cheatcodes like other suites' VmX; bytes4 overload keeps AccountRequired selector assertion
VmCG vm = VmCG(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
MockUSDC2 usdc; BoltedAudioValueRegistryV2 reg; BoltedCommissionCampaignsV2 camp;
address artist=address(0xA1); address fan=address(0xF1); address guest=address(0x61);
address noAcct=address(0x99);
address CREATOR=0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
uint256 track; uint256 track2;
function setUp() public {
usdc=new MockUSDC2();
// no treasury arg: owner/treasury pinned to CREATOR constants.
reg=new BoltedAudioValueRegistryV2(address(usdc),BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
camp=new BoltedCommissionCampaignsV2(address(reg));
vm.prank(CREATOR); reg.setCommissionRouter(address(camp));
address[3] memory who=[artist,fan,guest];
for(uint i=0;i<3;i++){usdc.mint(who[i],100000000);vm.prank(who[i]); reg.createAccount(); vm.prank(who[i]); usdc.approve(address(reg),type(uint256).max); vm.prank(who[i]); usdc.approve(address(camp),type(uint256).max);}
usdc.mint(noAcct,100000000); vm.prank(noAcct); usdc.approve(address(reg),type(uint256).max);
vm.prank(artist); track=reg.createTrack(570000,bytes32(uint256(1)),MediaType.MP3,"https://cdn.example/a.boltenc","https://cdn.example/s.boltenc","https://cdn.example/c.png");
vm.prank(artist); track2=reg.createTrack(570000,bytes32(uint256(2)),MediaType.MP3,"https://cdn.example/a2.boltenc","https://cdn.example/s2.boltenc","https://cdn.example/c2.png");
}
function testOwnerTreasuryPinnedCreator() public {
require(reg.owner()==CREATOR,"owner pinned CREATOR");
require(reg.treasury()==CREATOR,"treasury pinned CREATOR");
}
function testCreatorExemptNoAccount() public {
require(!reg.profiles(CREATOR),"creator has no account");
require(reg.entryStatus(CREATOR)==1&&reg.hasEntryKey(CREATOR)&&reg.canEnter(CREATOR),"creator entry exempt, no profile needed");
usdc.mint(CREATOR,1000000); vm.prank(CREATOR); usdc.approve(address(reg),type(uint256).max);
vm.prank(CREATOR); reg.mintCopy(track,1,580000,bytes32(uint256(11))); uint id=1;
require(reg.canPlay(id,CREATOR),"creator mint without account plays");
}
function testNonCreatorWithoutAccountReverts() public {
vm.prank(noAcct); vm.expectRevert(BoltedAudioValueRegistryV2.AccountRequired.selector); reg.createTrack(570000,bytes32(uint256(3)),MediaType.MP3,"https://cdn.example/a.boltenc","https://cdn.example/s.boltenc","https://cdn.example/c.png");
vm.prank(noAcct); vm.expectRevert(BoltedAudioValueRegistryV2.AccountRequired.selector); reg.mintCopy(track,1,580000,bytes32(uint256(12)));
require(!reg.hasEntryKey(noAcct)&&!reg.canEnter(noAcct),"no account no entry");
}
function testEveryCreationIsGatewayAndAnchoredEntry() public {
require(reg.isGatewayTrack(track)&&reg.isGatewayTrack(track2),"every creation is a gateway track");
vm.prank(CREATOR); reg.setEntryGate(track);
// fan anchors a copy of track2 (NOT the entry track): entry must open,
// hasEntryKey true even though entryKeyToken (entryTrack-only) is 0.
vm.prank(fan); reg.mintCopy(track2,1,580000,bytes32(uint256(21)));
require(reg.anchoredGatewayCount(fan)==1,"anchored gateway counted");
require(reg.entryStatus(fan)==0&&reg.canEnter(fan),"anchored gateway entry opens"); require(reg.entryStatus(artist)==1&&reg.canEnter(artist)&&reg.hasEntryKey(artist),"entry-track creator enters"); require(!reg.profiles(CREATOR)&&reg.entryStatus(CREATOR)==1&&reg.canEnter(CREATOR)&&reg.hasEntryKey(CREATOR),"pinned CREATOR no-profile entry after gate set");
require(reg.hasEntryKey(fan),"hasEntryKey agrees for non-entry gateway holder");
require(reg.entryKeyToken(fan)==0,"entryKeyToken entryTrack-only, hasEntryKey authoritative");
}
function testBuyPinnedTwoCentSplit() public {
vm.prank(artist); reg.mintCopy(track,1,10000,bytes32(uint256(31))); uint id=1;
vm.prank(artist); reg.pinForSale(id,570000);
uint bA=usdc.balanceOf(artist); uint bC=usdc.balanceOf(CREATOR); uint bG=usdc.balanceOf(guest);
vm.prank(guest); reg.buyPinnedAndAnchor(id,590000,bytes32(uint256(32)));
require(bG-usdc.balanceOf(guest)==580000,"buyer pays price+$0.01 treasury; artist leg 0 when seller is artist (ruling pending)");
require(usdc.balanceOf(artist)-bA==570000,"seller price; artist leg 0 when seller is artist (ruling pending)");
require(usdc.balanceOf(CREATOR)-bC==10000,"$0.01 treasury leg to CREATOR");
}
function testSettleSlotBuyFlatTwoCentPerTx() public {
bytes32[] memory hs=new bytes32[](10); for(uint i=0;i<10;i++) hs[i]=bytes32(uint256(6400+i)); vm.prank(artist); reg.bulkMint(track,10,1,100000,hs); vm.prank(artist); reg.pinForSale(1,570000); vm.prank(artist); reg.pinForSale(2,570000); vm.prank(artist); uint cid=camp.createCampaign(track,570000,1000,block.timestamp+7 days);
uint bC=usdc.balanceOf(CREATOR); uint bF=usdc.balanceOf(fan);
// qty 2 in ONE tx: gross 1140000 + flat $0.02 total fees (not per copy).
vm.prank(fan); uint total=camp.buySlotDirect(cid,2,1160000);
require(total==1160000,"settle total gross+flat $0.02");
require(bF-usdc.balanceOf(fan)==1160000,"buyer charged flat-fee total");
require(usdc.balanceOf(CREATOR)-bC==10000,"treasury flat $0.01/tx, not per copy");
}
}
