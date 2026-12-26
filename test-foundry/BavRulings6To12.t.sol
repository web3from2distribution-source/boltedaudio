// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRest.t.sol";
contract BavRulings6To12Test is BavRestTest {
 BavStorageLedger led; BoltedAudioValueRegistryV2 reg2; uint256 tr; bytes32 ch=bytes32(uint256(999));
 function deployReal() internal {
  led=new BavStorageLedger(address(usdc),20000,90 days);
  vm.prank(treasury); led.setAttestor(address(this));
  reg2=new BoltedAudioValueRegistryV2(address(usdc),address(led),BoltedAudioValueRegistryV2.FeeSchedule(10000,10000,10000,10000,10000),450000);
  
  vm.prank(artist); usdc.approve(address(reg2),type(uint256).max);
  vm.prank(fan); usdc.approve(address(reg2),type(uint256).max);
  vm.prank(artist); usdc.approve(address(led),type(uint256).max);
  vm.prank(fan); usdc.approve(address(led),type(uint256).max);
  vm.prank(artist); reg2.createAccount(); vm.prank(fan); reg2.createAccount();
  vm.prank(artist); tr=reg2.createTrack(450000,ch,MediaType.MP3,"https://cdn.example/a.boltenc","https://cdn.example/s.boltenc","https://cdn.example/c.png"); }
 function ready() internal { vm.prank(artist); led.prepay(ch,1000,1); led.markCommitted(ch,bytes32(uint256(5)),1000); }
 function test6AAllMintPathsInclCreator() public { deployReal();
  vm.prank(artist); vm.expectRevert(); reg2.mintCopy(tr,1,10000,bytes32(uint256(1)));
  vm.prank(fan); vm.expectRevert(); reg2.mintCopy(tr,1,1000000,bytes32(uint256(2)));
  vm.prank(fan); vm.expectRevert(); reg2.bulkMint(tr,2,1,1000000,hashes(2,10));
  vm.prank(artist); led.prepay(ch,1000,1);
  vm.prank(artist); vm.expectRevert(); reg2.mintCopy(tr,1,10000,bytes32(uint256(1)));
  led.markCommitted(ch,bytes32(uint256(5)),1000); require(led.mintReady(ch),"ready");
  vm.prank(artist); reg2.mintCopy(tr,1,10000,bytes32(uint256(1)));
  vm.prank(fan); reg2.mintCopy(tr,2,1000000,bytes32(uint256(2)));
  vm.prank(fan); reg2.bulkMint(tr,10,3,5000000,hashes(10,10)); }
 function test7To10GraceEveryLapsePaidPlayReserveCover() public { deployReal(); ready();
  vm.prank(artist); reg2.mintCopy(tr,1,10000,bytes32(uint256(777))); require(reg2.canPlay(1,artist),"play");
  (uint256 amt,bool ear)=led.sendCoverPresentation(); require(amt==20000&&ear,"9 cover presentation");
  vm.prank(fan); led.fundSendCover(ch); require(led.neverDeleteReserve(ch)==20000,"7 reserve");
  vm.warp(block.timestamp+400 days); require(led.refreshState(ch)==BavStorageLedger.State.Grace,"8B grace lapse1");
  vm.warp(block.timestamp+200 days); require(!led.mintReady(ch),"exportonly");
  require(reg2.canPlay(1,artist),"10 paid play survives vesting lapse");
  require(!led.deletionEligible(ch)&&!led.sweepAllowed(ch),"7A never delete");
  vm.prank(artist); vm.expectRevert(); reg2.mintCopy(tr,2,10000,bytes32(uint256(2)));
  vm.prank(fan); led.prepay(ch,1000,1); require(led.sponsorOf(ch)==fan,"11 sponsor"); require(led.refreshState(ch)==BavStorageLedger.State.Active,"sponsor revives storage; mint window closed");
  vm.warp(block.timestamp+400 days); require(led.refreshState(ch)==BavStorageLedger.State.Grace,"8B grace lapse2");
  vm.warp(block.timestamp+200 days); require(!led.mintReady(ch),"exportonly2"); require(reg2.canPlay(1,artist),"play2"); }
 function test11To12SponsorHashFailProspectivePrice() public { deployReal();
  uint256 q=led.quotePrepay(1000,1); ready();
  require(led.mintReadyVersioned(ch,1)&&!led.mintReadyVersioned(ch,2)&&!led.mintReady(bytes32(0)),"11 hash fail closed");
  vm.prank(treasury); led.setPricing(40000,90 days);
  vm.warp(block.timestamp+400 days); uint256 b=usdc.balanceOf(fan); vm.prank(fan); led.prepay(ch,1000,1);
  require(b-usdc.balanceOf(fan)==q,"12 prospective: existing locked"); require(led.sponsorOf(ch)==fan,"sponsor");
  bytes32 ch2=bytes32(uint256(1000)); b=usdc.balanceOf(artist); vm.prank(artist); led.prepay(ch2,1000,1);
  require(b-usdc.balanceOf(artist)==2*q,"12 new entry new price"); }
}
