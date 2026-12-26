// dummy
// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;
import "./BavRest.t.sol";
contract BavGaps47Test is BavRestTest {
    address constant CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
    bytes32 ch = keccak256("gaps-ch");
    function _ledger() internal returns (BavStorageLedger led) {
        led = new BavStorageLedger(address(usdc), 450, 90 days);
    }
    function _fund(address who, BavStorageLedger led) internal {
        vm.prank(who); usdc.approve(address(led), type(uint256).max);
    }
    // 47: squatter prepay cannot satisfy artist mint; release clears locked price/grace/sponsor
    function testSquatterCannotSatisfyArtistMint() public {
        BavStorageLedger led = _ledger();
        BoltedAudioValueRegistryV2 reg2 = new BoltedAudioValueRegistryV2(address(usdc), address(led), BoltedAudioValueRegistryV2.FeeSchedule(10_000,10_000,10_000,10_000,10_000),450_000);
        _fund(artist, led); _fund(fan, led); vm.prank(artist); reg2.createAccount();
        vm.prank(artist);
        uint256 tid = reg2.createTrack(1000000, ch, MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", "https://x/c.png");
        vm.prank(fan); led.prepay(ch, 1000000, 1);
        vm.prank(treasury); led.setAttestor(address(this));
        led.markCommitted(ch, keccak256("m"), 1000000);
        require(led.mintReady(ch), "unbound ready");
        require(led.mintReadyFor(ch, fan, 1), "squatter bound");
        require(!led.mintReadyFor(ch, artist, 1), "not artist bound");
        require(!led.mintReadyFor(ch, fan, 2), "version");
        vm.prank(artist); usdc.approve(address(reg2), type(uint256).max);
        vm.prank(artist); vm.expectRevert();
        reg2.mintCopy(tid, 1, 2000000, keccak256("w"));
        bytes32 ch2 = keccak256("artist-hash");
        vm.prank(artist);
        uint256 tid2 = reg2.createTrack(1000000, ch2, MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", "https://x/c.png");
        vm.prank(artist); led.prepay(ch2, 1000000, 1);
        led.markCommitted(ch2, keccak256("m2"), 1000000);
        require(led.mintReadyFor(ch2, artist, 1), "artist bound");
        vm.prank(artist); reg2.mintCopy(tid2, 1, 2000000, keccak256("w"));
        bytes32 ch3 = keccak256("release-hash");
        vm.prank(fan); led.prepay(ch3, 1000000, 1);
        require(led.lockedPricePerByteYear(ch3) != 0, "locked price set");
        vm.warp(block.timestamp + 500 days);
        led.releaseUncommitted(ch3);
        require(led.lockedPricePerByteYear(ch3) == 0, "locked price cleared");
        require(led.lockedGraceSeconds(ch3) == 0, "locked grace cleared");
        require(led.sponsorOf(ch3) == address(0), "sponsor cleared");
    }
    // sponsor withdraws own unearned; payer cannot take sponsor share
    function testSponsorWithdrawUnearned() public {
        BavStorageLedger led = _ledger();
        _fund(artist, led); _fund(fan, led);
        vm.prank(artist); led.prepay(ch, 1000000, 1);
        vm.prank(CREATOR); led.setAttestor(address(this)); led.markCommitted(ch, keccak256("m"), 1000000);
        vm.warp(block.timestamp + 400 days);
        uint256 amt = led.quotePrepay(1000000, 1);
        vm.prank(fan); led.prepay(ch, 1000000, 1);
        require(led.sponsorOf(ch) == fan, "sponsor");
        require(led.sponsorUnearned(ch) == amt, "sponsor unearned");
        vm.prank(artist); vm.expectRevert();
        led.withdrawUnearned(ch, amt);
        uint256 bal0 = usdc.balanceOf(fan);
        vm.prank(fan); led.withdrawUnearned(ch, amt / 2);
        require(usdc.balanceOf(fan) == bal0 + amt / 2, "sponsor paid");
        require(led.sponsorUnearned(ch) == amt - amt / 2, "sponsor remaining");
        vm.prank(artist); vm.expectRevert();
        led.withdrawUnearned(ch, 1);
        vm.prank(fan); led.withdrawUnearned(ch, amt - amt / 2);
        require(led.sponsorOf(ch) == address(0), "sponsor cleared after withdraw");
        require(led.sponsorUnearned(ch) == 0, "sponsor zero");
    }
    // grace locked per entry: owner grace change does not move active entry
    function testGraceLockedPerEntry() public {
        BavStorageLedger led = _ledger();
        _fund(artist, led);
        vm.prank(artist); led.prepay(ch, 1000000, 1);
        require(led.lockedGraceSeconds(ch) == 90 days, "locked 90d");
        vm.prank(CREATOR); led.setPricing(450, 1 days);
        vm.prank(artist); led.prepay(ch, 1000000, 1);
        require(led.lockedGraceSeconds(ch) == 90 days, "still locked 90d");
        require(!led.deletionEligible(ch), "not deletion eligible");
    }
    // 58: cover https/ipfs only, reject data/quote/backslash
    function testCoverURIValidation() public {
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(1000000, keccak256("a"), MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", "data:image/png;base64,AAAA");
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(1000000, keccak256("b"), MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", 'https://x/c".png');
        vm.prank(artist); vm.expectRevert();
        reg.createTrack(1000000, keccak256("c"), MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", "https://x/c\\.png");
        vm.prank(artist);
        reg.createTrack(1000000, keccak256("d"), MediaType.MP3, "https://x/s.boltenc", "https://x/m.boltenc", "ipfs://cid/c.png");
    }
    // 63: profile creation during pause (free, no funds; recovery must not brick)
    function testProfileDuringPause() public {
        vm.prank(CREATOR); reg.setPaused(true, keccak256("r"));
        address fresh = address(0xBEEF);
        vm.prank(fresh); reg.registerProfile();
        bool exists = reg.profiles(fresh);
        require(exists, "profile during pause");
        vm.prank(CREATOR); reg.setPaused(false, keccak256("r"));
    }
    // reserve: nonReentrant + balance-delta (fee/reentrant token cannot inflate reserve)
    function testReserveReentrancyAndBalanceDelta() public {
        BadToken bad = new BadToken();
        BavStorageLedger led = new BavStorageLedger(address(bad), 450, 90 days);
        bad.setLedger(led);
        bad.mint(artist, 1000000);
        vm.prank(artist); bad.approve(address(led), type(uint256).max);
        bad.setMode(1);
        vm.prank(artist); vm.expectRevert();
        led.fundSendCover(ch);
        require(led.neverDeleteReserve(ch) == 0, "reentrant reserve zero");
        bad.setMode(2);
        vm.prank(artist); vm.expectRevert();
        led.fundNeverDeleteReserve(ch, 100000);
        require(led.neverDeleteReserve(ch) == 0, "fee reserve zero");
        bad.setMode(0);
        vm.prank(artist); led.fundNeverDeleteReserve(ch, 100000);
        require(led.neverDeleteReserve(ch) == 100000, "honest reserve");
    }
}
contract BadToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    BavStorageLedger public ledger;
    uint256 public mode;
    function setLedger(BavStorageLedger l) external { ledger = l; }
    function setMode(uint256 m) external { mode = m; }
    function mint(address to, uint256 amt) external { balanceOf[to] += amt; }
    function approve(address sp, uint256 amt) external returns (bool) { allowance[msg.sender][sp] = amt; return true; }
    function transfer(address to, uint256 amt) external returns (bool) { balanceOf[msg.sender] -= amt; balanceOf[to] += amt; return true; }
    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
        if (mode == 1) ledger.fundSendCover(keccak256("x"));
        uint256 delivered = mode == 2 ? amt / 2 : amt;
        balanceOf[from] -= amt;
        balanceOf[to] += delivered;
        return true;
    }
}
