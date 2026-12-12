const { expect } = require("chai");
const { ethers, network } = require("hardhat");

const USDC_ADDR = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359";
const PRICE = 500_000n; // $0.50 listed price
const ARTIST_CENT = 10_000n;
const TREASURY_CENT = 10_000n;
const MAX_TOTAL = 100_000_000_000n; // generous maxTotal guard for legacy-path tests
const DUMMY_PK = ethers.keccak256(ethers.toUtf8Bytes("dummy-pattern"));
const dummyHashes = (n) => Array.from({ length: n }, (_, i) =>
  ethers.keccak256(ethers.solidityPacked(["string", "uint256"], ["dummy-pattern", i])));

async function setup() {
  const [owner, artist, seller, affiliate, buyer, buyer2, treasury] =
    await ethers.getSigners();
  const MockArtifact = require("../artifacts/contracts/MockUSDC.sol/MockUSDC.json");
  await network.provider.send("hardhat_setCode", [
    USDC_ADDR,
    MockArtifact.deployedBytecode,
  ]);
  const usdc = await ethers.getContractAt("MockUSDC", USDC_ADDR);
  const Registry = await ethers.getContractFactory("BoltedAudioValueRegistry");
  const reg = await Registry.deploy(treasury.address);
  const Campaigns = await ethers.getContractFactory("BoltedCommissionCampaigns");
  const camp = await Campaigns.deploy(await reg.getAddress());
  await reg.connect(owner).setCommissionRouter(await camp.getAddress());
  const big = 100_000_000_000n;
  for (const a of [owner, artist, seller, affiliate, buyer, buyer2]) {
    await usdc.mint(a.address, big);
    // Buyer approves the REGISTRY (settlement), never the campaigns router.
    await usdc.connect(a).approve(await reg.getAddress(), big);
  }
  return { owner, artist, seller, affiliate, buyer, buyer2, treasury, usdc, reg, camp };
}

async function createTrack(reg, artist, price = 250_000n) {
  const args = [
    0,
    ethers.keccak256(ethers.toUtf8Bytes("master-audio")),
    "Range",
    "https://example.com/cover.png",
    "https://example.com/sample.mp3",
    "https://example.com/master.mp3",
    price,
  ];
  const trackId = await reg.connect(artist).createTrack.staticCall(...args);
  await reg.connect(artist).createTrack(...args);
  return trackId;
}

/** Seller mints `count` copies (batch if >=10) and pins each at PRICE.
 *  Returns tokenIds — one product slot: seller + track + price. */
async function pinSlot(reg, seller, trackId, count, price = PRICE) {
  const first = await reg.nextTokenId();
  if (count === 1) {
    await reg.connect(seller).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
  } else if (count < 10) {
    for (let i = 0; i < count; i++) await reg.connect(seller).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
  } else {
    await reg.connect(seller).buyBatch(trackId, count, dummyHashes(count), first);
  }
  const ids = [];
  for (let i = 0n; i < BigInt(count); i++) {
    const id = first + i;
    await reg.connect(seller).pinForSale(id, price);
    ids.push(id);
  }
  return ids;
}

async function balances(usdc, addrs) {
  const out = {};
  for (const [k, a] of Object.entries(addrs)) out[k] = await usdc.balanceOf(a);
  return out;
}

describe("BoltedCommissionCampaigns — commission campaigns + product slots", function () {
  let owner, artist, seller, affiliate, buyer, buyer2, treasury, usdc, reg, camp;
  let trackId;

  beforeEach(async function () {
    ({ owner, artist, seller, affiliate, buyer, buyer2, treasury, usdc, reg, camp } =
      await setup());
    trackId = await createTrack(reg, artist);
  });

  describe("registry hook wiring", function () {
    it("router is set-once; second wiring reverts", async function () {
      await expect(
        reg.connect(owner).setCommissionRouter(buyer.address)
      ).to.be.revertedWithCustomError(reg, "CommissionRouterAlreadySet");
    });

    it("buyPinnedViaCampaign reverts for anyone but the router", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await expect(
        reg.connect(buyer).buyPinnedViaCampaign(id, buyer.address, affiliate.address, 1n, MAX_TOTAL)
      ).to.be.revertedWithCustomError(reg, "NotCommissionRouter");
    });

    it("plain buyPinned still settles with no commission", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      const before = await balances(usdc, {
        seller: seller.address, artist: artist.address,
        treasury: treasury.address, buyer: buyer.address,
      });
      await reg.connect(buyer).buyPinned(id, MAX_TOTAL);
      expect(await reg.ownerOf(id)).to.equal(buyer.address);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + PRICE);
      expect(await usdc.balanceOf(artist.address)).to.equal(before.artist + ARTIST_CENT);
      expect(await usdc.balanceOf(treasury.address)).to.equal(before.treasury + TREASURY_CENT);
      expect(await usdc.balanceOf(buyer.address)).to.equal(
        before.buyer - PRICE - ARTIST_CENT - TREASURY_CENT
      );
    });
  });

  describe("campaign lifecycle", function () {
    it("any seller creates a campaign; rate capped at 50%", async function () {
      await expect(camp.connect(seller).createCampaign(trackId, 1000, 0))
        .to.emit(camp, "CampaignCreated")
        .withArgs(1n, seller.address, trackId, 1000, 0);
      await expect(camp.connect(seller).createCampaign(trackId, 5001, 0))
        .to.be.revertedWithCustomError(camp, "InvalidRate");
      await expect(camp.connect(seller).createCampaign(trackId, 0, 0))
        .to.be.revertedWithCustomError(camp, "InvalidRate");
      await expect(camp.connect(seller).createCampaign(999n, 1000, 0))
        .to.be.revertedWithCustomError(camp, "TrackNotFound");
    });

    it("seller cannot affiliate own campaign; affiliate joins/leaves", async function () {
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await expect(camp.connect(seller).joinCampaign(1n, 0))
        .to.be.revertedWithCustomError(camp, "SellerCannotAffiliate");
      await expect(camp.connect(affiliate).joinCampaign(1n, 0))
        .to.emit(camp, "AffiliateJoined").withArgs(1n, affiliate.address, 0);
      await expect(camp.connect(affiliate).joinCampaign(1n, 0))
        .to.be.revertedWithCustomError(camp, "AlreadyAffiliate");
      await camp.connect(affiliate).leaveCampaign(1n);
      expect(await camp.isAffiliate(1n, affiliate.address)).to.equal(false);
    });

    it("only seller manages rate/active/expiry", async function () {
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await expect(camp.connect(buyer).updateCampaignRate(1n, 2000))
        .to.be.revertedWithCustomError(camp, "NotCampaignSeller");
      await expect(camp.connect(buyer).setCampaignActive(1n, false))
        .to.be.revertedWithCustomError(camp, "NotCampaignSeller");
      await camp.connect(seller).updateCampaignRate(1n, 2000);
      expect((await camp.campaigns(1n)).bps).to.equal(2000n);
    });
  });

  describe("single-copy campaign sale", function () {
    it("commission out of seller proceeds; buyer total unchanged; atomic", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(seller).createCampaign(trackId, 1000, 0); // 10%
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);

      const q = await camp.quoteCampaignBuy(1n, id, affiliate.address);
      expect(q.price).to.equal(PRICE);
      expect(q.commission).to.equal(50_000n); // 10% of $0.50
      expect(q.sellerNet).to.equal(450_000n);
      expect(q.artistAmount).to.equal(ARTIST_CENT);
      expect(q.treasuryAmount).to.equal(TREASURY_CENT);
      expect(q.total).to.equal(PRICE + ARTIST_CENT + TREASURY_CENT);

      const before = await balances(usdc, {
        seller: seller.address, affiliate: affiliate.address,
        artist: artist.address, treasury: treasury.address, buyer: buyer.address,
      });
      await expect(camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL))
        .to.emit(camp, "CommissionBreakdown")
        .withArgs(1n, id, affiliate.address, buyer.address, seller.address,
          PRICE, 50_000n, 450_000n, ARTIST_CENT, TREASURY_CENT, q.total);
      expect(await reg.ownerOf(id)).to.equal(buyer.address);
      expect((await reg.listings(id)).active).to.equal(false);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 450_000n);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 50_000n);
      expect(await usdc.balanceOf(artist.address)).to.equal(before.artist + ARTIST_CENT);
      expect(await usdc.balanceOf(treasury.address)).to.equal(before.treasury + TREASURY_CENT);
      // Buyer pays exactly what a plain buyPinned costs — no markup.
      expect(await usdc.balanceOf(buyer.address)).to.equal(before.buyer - q.total);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);
      const c = await camp.campaigns(1n);
      expect(c.sales).to.equal(1n);
      expect(c.volume).to.equal(PRICE);
      expect(c.commissionPaid).to.equal(50_000n);
    });

    it("artist-as-seller: fee is $0.01 only, commission still from proceeds", async function () {
      const [id] = await pinSlot(reg, artist, trackId, 1);
      await camp.connect(artist).createCampaign(trackId, 2000, 0); // 20%
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const q = await camp.quoteCampaignBuy(1n, id, affiliate.address);
      expect(q.artistAmount).to.equal(0n);
      expect(q.treasuryAmount).to.equal(TREASURY_CENT);
      expect(q.commission).to.equal(100_000n);
      expect(q.total).to.equal(PRICE + TREASURY_CENT);
      const before = await balances(usdc, {
        artist: artist.address, affiliate: affiliate.address, buyer: buyer.address,
      });
      await camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL);
      expect(await usdc.balanceOf(artist.address)).to.equal(before.artist + 400_000n);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 100_000n);
      expect(await usdc.balanceOf(buyer.address)).to.equal(before.buyer - q.total);
    });

    it("self-referral blocked; unjoined affiliate blocked", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await expect(camp.connect(affiliate).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "SelfReferral");
      await expect(camp.connect(buyer).buyViaAffiliateProfile(1n, id, buyer2.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "NotAffiliate");
    });

    it("campaign for another seller/track does not settle this listing", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(artist).createCampaign(trackId, 1000, 0); // artist's campaign
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await expect(camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "ListingMismatch");
      expect((await reg.listings(id)).active).to.equal(true);
    });

    it("deactivation and expiry stop future commissions; rate change is forward-only", async function () {
      const ids = await pinSlot(reg, seller, trackId, 3);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);

      await camp.connect(seller).updateCampaignRate(1n, 2000); // 20% going forward
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[1], affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(150_000n);

      await camp.connect(seller).setCampaignActive(1n, false);
      await expect(camp.connect(buyer).buyViaAffiliateProfile(1n, ids[2], affiliate.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "CampaignInactive");
      // Plain sale still works after deactivation.
      await reg.connect(buyer).buyPinned(ids[2], MAX_TOTAL);
      expect(await reg.ownerOf(ids[2])).to.equal(buyer.address);
    });

    it("expired campaign cannot be joined or bought through", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      const now = (await ethers.provider.getBlock("latest")).timestamp;
      await camp.connect(seller).createCampaign(trackId, 1000, now + 100);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await network.provider.send("evm_increaseTime", [200]);
      await network.provider.send("evm_mine", []);
      await expect(camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "CampaignExpired");
      await expect(camp.connect(buyer2).joinCampaign(1n, 0))
        .to.be.revertedWithCustomError(camp, "CampaignExpired");
    });

    it("sale clears anchored WOTS pattern, same as plain buyPinned", async function () {
      const pkHash = ethers.keccak256(ethers.toUtf8Bytes("pattern"));
      await reg.connect(seller)["buyCopy(uint256,bytes32,uint256)"](trackId, pkHash, await reg.nextTokenId());
      await reg.connect(seller).pinForSale(1n, PRICE);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buyViaAffiliateProfile(1n, 1n, affiliate.address, MAX_TOTAL);
      expect(await reg.tokenWotsPkHash(1n)).to.equal(ethers.ZeroHash);
      expect(await reg.ownerOf(1n)).to.equal(buyer.address);
    });
  });

  describe("product slots — multiple copies, quantity checkout", function () {
    it("buy 5 of a 30x slot: per-copy fees, partial depletion, atomic", async function () {
      const ids = await pinSlot(reg, seller, trackId, 30);
      const buyIds = ids.slice(0, 5);
      const q = await camp.quoteSlotBuy(0n, buyIds, ethers.ZeroAddress);
      expect(q.quantity).to.equal(5n);
      expect(q.unitPrice).to.equal(PRICE);
      expect(q.priceTotal).to.equal(5n * PRICE);
      expect(q.commissionTotal).to.equal(0n);
      expect(q.sellerNetTotal).to.equal(5n * PRICE);
      expect(q.artistFeeTotal).to.equal(5n * ARTIST_CENT);
      expect(q.treasuryFeeTotal).to.equal(5n * TREASURY_CENT);
      expect(q.total).to.equal(5n * (PRICE + ARTIST_CENT + TREASURY_CENT));

      const before = await balances(usdc, {
        seller: seller.address, artist: artist.address,
        treasury: treasury.address, buyer: buyer.address,
      });
      await expect(camp.connect(buyer).buySlotCopies(buyIds, MAX_TOTAL))
        .to.emit(camp, "SlotPurchase")
        .withArgs(buyer.address, seller.address, 0n, ethers.ZeroAddress, trackId, 5n, PRICE,
          5n * PRICE, 0n, 5n * PRICE, 5n * ARTIST_CENT, 5n * TREASURY_CENT, q.total);
      for (const id of buyIds) {
        expect(await reg.ownerOf(id)).to.equal(buyer.address);
        expect((await reg.listings(id)).active).to.equal(false);
      }
      // 25 copies remain pinned in the slot.
      let remaining = 0;
      for (const id of ids) if ((await reg.listings(id)).active) remaining++;
      expect(remaining).to.equal(25);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 5n * PRICE);
      expect(await usdc.balanceOf(artist.address)).to.equal(before.artist + 5n * ARTIST_CENT);
      expect(await usdc.balanceOf(treasury.address)).to.equal(before.treasury + 5n * TREASURY_CENT);
      expect(await usdc.balanceOf(buyer.address)).to.equal(before.buyer - q.total);
    });

    it("campaign commission applies per copy on a multi-copy slot buy", async function () {
      const ids = await pinSlot(reg, seller, trackId, 30);
      await camp.connect(seller).createCampaign(trackId, 1000, 0); // 10%
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const buyIds = ids.slice(0, 4);
      const q = await camp.quoteSlotBuy(1n, buyIds, affiliate.address);
      expect(q.commissionTotal).to.equal(4n * 50_000n);
      expect(q.sellerNetTotal).to.equal(4n * 450_000n);
      expect(q.total).to.equal(4n * (PRICE + ARTIST_CENT + TREASURY_CENT));

      const before = await balances(usdc, {
        seller: seller.address, affiliate: affiliate.address, buyer: buyer.address,
      });
      await camp.connect(buyer).buySlotViaAffiliateProfile(1n, buyIds, affiliate.address, MAX_TOTAL);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 200_000n);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 4n * 450_000n);
      expect(await usdc.balanceOf(buyer.address)).to.equal(before.buyer - q.total);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(200_000n);
      const c = await camp.campaigns(1n);
      expect(c.sales).to.equal(4n);
      expect(c.volume).to.equal(4n * PRICE);
      expect(c.commissionPaid).to.equal(200_000n);
      let remaining = 0;
      for (const id of ids) if ((await reg.listings(id)).active) remaining++;
      expect(remaining).to.equal(26);
    });

    it("slot empties at zero: buying the last copies leaves nothing pinned", async function () {
      const ids = await pinSlot(reg, seller, trackId, 3);
      await camp.connect(buyer).buySlotCopies(ids, MAX_TOTAL);
      for (const id of ids) {
        expect(await reg.ownerOf(id)).to.equal(buyer.address);
        expect((await reg.listings(id)).active).to.equal(false);
      }
      // Re-buying a depleted slot reverts; nothing settles.
      await expect(camp.connect(buyer2).buySlotCopies(ids, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "NotPinned");
    });

    it("mixed slot terms revert atomically (price/seller/track mismatch)", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      const [other] = await pinSlot(reg, seller, trackId, 1, 600_000n);
      await expect(
        camp.connect(buyer).buySlotCopies([ids[0], other], MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "ListingMismatch");
      expect((await reg.listings(ids[0])).active).to.equal(true);
      expect(await reg.ownerOf(ids[0])).to.equal(seller.address);
    });

    it("duplicate token in one checkout reverts atomically", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await expect(
        camp.connect(buyer).buySlotCopies([id, id], MAX_TOTAL)
      ).to.be.reverted;
      expect((await reg.listings(id)).active).to.equal(true);
      expect(await reg.ownerOf(id)).to.equal(seller.address);
    });

    it("quantity bounds: 0 and >100 revert", async function () {
      await expect(camp.connect(buyer).buySlotCopies([], MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "InvalidQuantity");
      const many = Array.from({ length: 101 }, (_, i) => BigInt(i + 1));
      await expect(camp.connect(buyer).buySlotCopies(many, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "InvalidQuantity");
    });

    it("seller cannot buy own slot; affiliate cannot self-refer in slot", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await expect(camp.connect(seller).buySlotCopies(ids, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "ListingMismatch");
      await expect(camp.connect(affiliate).buySlotViaAffiliateProfile(1n, ids, affiliate.address, MAX_TOTAL))
        .to.be.revertedWithCustomError(camp, "SelfReferral");
    });

    it("campaigns contract never holds USDC or NFTs", async function () {
      const ids = await pinSlot(reg, seller, trackId, 10);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(0, 3), affiliate.address, MAX_TOTAL);
      expect(await usdc.balanceOf(await camp.getAddress())).to.equal(0n);
      expect(await reg.balanceOf(await camp.getAddress())).to.equal(0n);
    });
  });

  describe("affiliate profile pins — deliberate on-chain attribution", function () {
    async function campaignWithPin(count = 10) {
      const ids = await pinSlot(reg, seller, trackId, count);
      await camp.connect(seller).createCampaign(trackId, 1000, 0); // 10%
      await camp.connect(affiliate).joinCampaign(1n, 0);
      return ids;
    }

    it("affiliate pins campaign slot to profile; unpin anytime; re-pin works", async function () {
      await campaignWithPin();
      await expect(camp.connect(affiliate).pinCampaignToProfile(1n))
        .to.emit(camp, "AffiliatePinnedToProfile")
        .withArgs(1n, affiliate.address, trackId, seller.address, 1000);
      let pin = await camp.affiliatePins(1n, affiliate.address);
      expect(pin.active).to.equal(true);
      expect(pin.pinnedAt).to.be.gt(0n);
      await expect(camp.connect(affiliate).pinCampaignToProfile(1n))
        .to.be.revertedWithCustomError(camp, "AlreadyPinnedToProfile");
      await expect(camp.connect(affiliate).unpinCampaignFromProfile(1n))
        .to.emit(camp, "AffiliateUnpinnedFromProfile")
        .withArgs(1n, affiliate.address);
      pin = await camp.affiliatePins(1n, affiliate.address);
      expect(pin.active).to.equal(false);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      expect((await camp.affiliatePins(1n, affiliate.address)).active).to.equal(true);
    });

    it("only joined affiliates can pin; seller and strangers cannot", async function () {
      await pinSlot(reg, seller, trackId, 1);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await expect(camp.connect(affiliate).pinCampaignToProfile(1n))
        .to.be.revertedWithCustomError(camp, "NotAffiliate");
      await expect(camp.connect(seller).pinCampaignToProfile(1n))
        .to.be.revertedWithCustomError(camp, "NotAffiliate");
      await expect(camp.connect(buyer).unpinCampaignFromProfile(1n))
        .to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
    });

    it("purchase via affiliate profile slot pays commission automatically", async function () {
      const ids = await campaignWithPin(10);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const before = await balances(usdc, {
        seller: seller.address, affiliate: affiliate.address, buyer: buyer.address,
      });
      await expect(
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(0, 3), affiliate.address, MAX_TOTAL)
      ).to.emit(camp, "SlotPurchase")
        .withArgs(buyer.address, seller.address, 1n, affiliate.address, trackId, 3n, PRICE,
          3n * PRICE, 3n * 50_000n, 3n * 450_000n, 3n * ARTIST_CENT, 3n * TREASURY_CENT,
          3n * (PRICE + ARTIST_CENT + TREASURY_CENT));
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 150_000n);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 3n * 450_000n);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(150_000n);
      // Single-copy profile purchase works too.
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[3], affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(200_000n);
      expect(await reg.ownerOf(ids[3])).to.equal(buyer.address);
    });

    it("purchase direct from seller pays no commission", async function () {
      const ids = await campaignWithPin(10);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const before = await balances(usdc, {
        seller: seller.address, affiliate: affiliate.address,
      });
      // Direct slot checkout (no campaign) and plain buyPinned: seller
      // keeps full price, pinned affiliate earns nothing.
      await camp.connect(buyer).buySlotCopies(ids.slice(0, 2), MAX_TOTAL);
      await reg.connect(buyer).buyPinned(ids[2], MAX_TOTAL);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 3n * PRICE);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(0n);
    });

    it("unpinned affiliate earns nothing: profile checkout reverts after unpin", async function () {
      const ids = await campaignWithPin(10);
      // Never pinned: profile checkout reverts.
      await expect(
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(0, 1), affiliate.address, MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);
      // Unpin: later profile sales revert and earn nothing more.
      await camp.connect(affiliate).unpinCampaignFromProfile(1n);
      await expect(
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(1, 3), affiliate.address, MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);
      expect((await reg.listings(ids[1])).active).to.equal(true);
    });

    it("leaving the campaign clears the profile pin", async function () {
      const ids = await campaignWithPin(10);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await expect(camp.connect(affiliate).leaveCampaign(1n))
        .to.emit(camp, "AffiliateUnpinnedFromProfile")
        .withArgs(1n, affiliate.address);
      expect((await camp.affiliatePins(1n, affiliate.address)).active).to.equal(false);
      await expect(
        camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address, MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "NotAffiliate");
    });
  });

  describe("2026-12-11 fix pass — router safety, minBps, pin-required, maxTotal", function () {
    it("commissionRouter getter + CommissionRouterSet event on wiring", async function () {
      expect(await reg.commissionRouter()).to.equal(await camp.getAddress());
      const Registry = await ethers.getContractFactory("BoltedAudioValueRegistry");
      const reg2 = await Registry.deploy(treasury.address);
      const Campaigns = await ethers.getContractFactory("BoltedCommissionCampaigns");
      const camp2 = await Campaigns.deploy(await reg2.getAddress());
      expect(await reg2.commissionRouter()).to.equal(ethers.ZeroAddress);
      await expect(reg2.connect(owner).setCommissionRouter(await camp2.getAddress()))
        .to.emit(reg2, "CommissionRouterSet")
        .withArgs(await camp2.getAddress());
      expect(await reg2.commissionRouter()).to.equal(await camp2.getAddress());
    });

    it("setCommissionRouter reverts for EOA, wrong-registry campaigns, and non-router contracts", async function () {
      const Registry = await ethers.getContractFactory("BoltedAudioValueRegistry");
      const Campaigns = await ethers.getContractFactory("BoltedCommissionCampaigns");
      const reg2 = await Registry.deploy(treasury.address);
      // EOA: no code.
      await expect(reg2.connect(owner).setCommissionRouter(buyer.address))
        .to.be.revertedWithCustomError(reg2, "InvalidCommissionRouter");
      await expect(reg2.connect(owner).setCommissionRouter(ethers.ZeroAddress))
        .to.be.revertedWithCustomError(reg2, "InvalidCommissionRouter");
      // Campaigns wired to a DIFFERENT registry (the setup one).
      await expect(reg2.connect(owner).setCommissionRouter(await camp.getAddress()))
        .to.be.revertedWithCustomError(reg2, "InvalidCommissionRouter");
      // A contract with no registry() (MockUSDC at the USDC address).
      await expect(reg2.connect(owner).setCommissionRouter(USDC_ADDR))
        .to.be.revertedWithCustomError(reg2, "InvalidCommissionRouter");
      expect(await reg2.commissionRouter()).to.equal(ethers.ZeroAddress);
      // Correct wiring still works after the failed attempts, then set-once.
      const camp2 = await Campaigns.deploy(await reg2.getAddress());
      await reg2.connect(owner).setCommissionRouter(await camp2.getAddress());
      await expect(reg2.connect(owner).setCommissionRouter(await camp2.getAddress()))
        .to.be.revertedWithCustomError(reg2, "CommissionRouterAlreadySet");
      // Non-owner cannot wire.
      const reg3 = await Registry.deploy(treasury.address);
      await expect(reg3.connect(buyer).setCommissionRouter(await camp2.getAddress()))
        .to.be.revertedWithCustomError(reg3, "OwnableUnauthorizedAccount");
    });

    it("affiliate minBps: rate cut below floor reverts; affiliate updates floor; sale settles", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      await camp.connect(seller).createCampaign(trackId, 1000, 0); // 10%
      await expect(camp.connect(affiliate).joinCampaign(1n, 5001))
        .to.be.revertedWithCustomError(camp, "InvalidRate");
      await expect(camp.connect(affiliate).joinCampaign(1n, 1000))
        .to.emit(camp, "AffiliateJoined").withArgs(1n, affiliate.address, 1000);
      expect(await camp.affiliateMinBps(1n, affiliate.address)).to.equal(1000n);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      // Seller cuts the rate below the affiliate's floor.
      await camp.connect(seller).updateCampaignRate(1n, 500);
      await expect(
        camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address, MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "RateBelowAffiliateMin");
      await expect(camp.quoteCampaignBuy(1n, ids[0], affiliate.address))
        .to.be.revertedWithCustomError(camp, "RateBelowAffiliateMin");
      expect((await reg.listings(ids[0])).active).to.equal(true);
      // Only the affiliate can change their own floor; cap is 50%.
      await expect(camp.connect(buyer).updateAffiliateMinBps(1n, 500))
        .to.be.revertedWithCustomError(camp, "NotAffiliate");
      await expect(camp.connect(affiliate).updateAffiliateMinBps(1n, 5001))
        .to.be.revertedWithCustomError(camp, "InvalidRate");
      await expect(camp.connect(affiliate).updateAffiliateMinBps(1n, 500))
        .to.emit(camp, "AffiliateMinBpsUpdated")
        .withArgs(1n, affiliate.address, 500);
      // At the floor exactly, the sale settles at the new rate (5%).
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(25_000n);
      // Leaving clears the floor.
      await camp.connect(affiliate).leaveCampaign(1n);
      expect(await camp.affiliateMinBps(1n, affiliate.address)).to.equal(0n);
    });

    it("commission requires an active profile pin: no caller-named path exists", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      // The old caller-named-affiliate entry point is gone from the ABI.
      expect(camp.interface.hasFunction("buyViaCampaign(uint256,uint256,address)"))
        .to.equal(false);
      // Joined but not pinned: profile buy and quote both revert.
      await expect(
        camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL)
      ).to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      await expect(camp.quoteCampaignBuy(1n, id, affiliate.address))
        .to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      await expect(camp.quoteSlotBuy(1n, [id], affiliate.address))
        .to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(0n);
      // Pin, and the same purchase pays commission.
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buyViaAffiliateProfile(1n, id, affiliate.address, MAX_TOTAL);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);
    });

    it("direct buySlotCopies pays no commission even with a live pinned campaign", async function () {
      const ids = await pinSlot(reg, seller, trackId, 3);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const sellerBefore = await usdc.balanceOf(seller.address);
      const affiliateBefore = await usdc.balanceOf(affiliate.address);
      await camp.connect(buyer).buySlotCopies(ids, MAX_TOTAL);
      expect(await usdc.balanceOf(seller.address)).to.equal(sellerBefore + 3n * PRICE);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(affiliateBefore);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(0n);
      const c = await camp.campaigns(1n);
      expect(c.sales).to.equal(0n);
      expect(c.commissionPaid).to.equal(0n);
    });

    it("maxTotal guard on profile single, profile slot, and direct slot buys", async function () {
      const ids = await pinSlot(reg, seller, trackId, 10);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const perCopy = PRICE + ARTIST_CENT + TREASURY_CENT; // 520_000
      // Single via profile: below-total and 0 revert, exact settles.
      await expect(camp.connect(buyer).buyViaAffiliateProfile(
        1n, ids[0], affiliate.address, perCopy - 1n))
        .to.be.revertedWithCustomError(camp, "TotalExceedsMax");
      await expect(camp.connect(buyer).buyViaAffiliateProfile(
        1n, ids[0], affiliate.address, 0n))
        .to.be.revertedWithCustomError(camp, "TotalExceedsMax");
      await camp.connect(buyer).buyViaAffiliateProfile(
        1n, ids[0], affiliate.address, perCopy);
      // Slot via profile: guard is on the WHOLE slot total.
      await expect(camp.connect(buyer).buySlotViaAffiliateProfile(
        1n, ids.slice(1, 4), affiliate.address, 3n * perCopy - 1n))
        .to.be.revertedWithCustomError(camp, "TotalExceedsMax");
      await camp.connect(buyer).buySlotViaAffiliateProfile(
        1n, ids.slice(1, 4), affiliate.address, 3n * perCopy);
      // Direct slot: same whole-total guard.
      await expect(camp.connect(buyer).buySlotCopies(
        ids.slice(4, 6), 2n * perCopy - 1n))
        .to.be.revertedWithCustomError(camp, "TotalExceedsMax");
      await camp.connect(buyer).buySlotCopies(ids.slice(4, 6), 2n * perCopy);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(4n * 50_000n);
    });

    it("maxTotal guard: slot repriced higher between quote and execution reverts", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      const q = await camp.quoteSlotBuy(0n, ids, ethers.ZeroAddress);
      // Seller unpins (free) and re-pins both copies higher.
      for (const id of ids) {
        await reg.connect(seller).unpinFromSale(id);
        await reg.connect(seller).pinForSale(id, 900_000n);
      }
      await expect(camp.connect(buyer).buySlotCopies(ids, q.total))
        .to.be.revertedWithCustomError(camp, "TotalExceedsMax");
      for (const id of ids) expect(await reg.ownerOf(id)).to.equal(seller.address);
    });

    it("gas: buySlotViaAffiliateProfile 100 copies", async function () {
      const ids = await pinSlot(reg, seller, trackId, 100);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n, 0);
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      const q = await camp.quoteSlotBuy(1n, ids, affiliate.address);
      const tx = await camp.connect(buyer).buySlotViaAffiliateProfile(
        1n, ids, affiliate.address, q.total);
      const rc = await tx.wait();
      console.log(`    GAS buySlotViaAffiliateProfile(100) = ${rc.gasUsed}`);
      expect(await reg.balanceOf(buyer.address)).to.equal(100n);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(100n * 50_000n);
    });
  });

  describe("ownership safety (full-review fix)", function () {
    it("renounceOwnership reverts; ownership transfer is two-step", async function () {
      await expect(camp.connect(owner).renounceOwnership())
        .to.be.revertedWith("renounce disabled");
      await camp.connect(owner).transferOwnership(buyer.address);
      expect(await camp.owner()).to.equal(owner.address); // pending only
      expect(await camp.pendingOwner()).to.equal(buyer.address);
      await camp.connect(buyer).acceptOwnership();
      expect(await camp.owner()).to.equal(buyer.address);
    });
  });
});
