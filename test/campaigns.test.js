const { expect } = require("chai");
const { ethers, network } = require("hardhat");

const USDC_ADDR = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359";
const PRICE = 500_000n; // $0.50 listed price
const ARTIST_CENT = 10_000n;
const TREASURY_CENT = 10_000n;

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
    await reg.connect(seller).buyCopy(trackId);
  } else if (count < 10) {
    for (let i = 0; i < count; i++) await reg.connect(seller).buyCopy(trackId);
  } else {
    await reg.connect(seller).buyBatch(trackId, count);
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
      ).to.be.revertedWithCustomError(reg, "ZeroAddress");
    });

    it("buyPinnedViaCampaign reverts for anyone but the router", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await expect(
        reg.connect(buyer).buyPinnedViaCampaign(id, buyer.address, affiliate.address, 1n)
      ).to.be.revertedWithCustomError(reg, "NotCommissionRouter");
    });

    it("plain buyPinned still settles with no commission", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      const before = await balances(usdc, {
        seller: seller.address, artist: artist.address,
        treasury: treasury.address, buyer: buyer.address,
      });
      await reg.connect(buyer).buyPinned(id);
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
      await expect(camp.connect(seller).joinCampaign(1n))
        .to.be.revertedWithCustomError(camp, "SellerCannotAffiliate");
      await expect(camp.connect(affiliate).joinCampaign(1n))
        .to.emit(camp, "AffiliateJoined").withArgs(1n, affiliate.address);
      await expect(camp.connect(affiliate).joinCampaign(1n))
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
      await camp.connect(affiliate).joinCampaign(1n);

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
      await expect(camp.connect(buyer).buyViaCampaign(1n, id, affiliate.address))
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
      await camp.connect(affiliate).joinCampaign(1n);
      const q = await camp.quoteCampaignBuy(1n, id, affiliate.address);
      expect(q.artistAmount).to.equal(0n);
      expect(q.treasuryAmount).to.equal(TREASURY_CENT);
      expect(q.commission).to.equal(100_000n);
      expect(q.total).to.equal(PRICE + TREASURY_CENT);
      const before = await balances(usdc, {
        artist: artist.address, affiliate: affiliate.address, buyer: buyer.address,
      });
      await camp.connect(buyer).buyViaCampaign(1n, id, affiliate.address);
      expect(await usdc.balanceOf(artist.address)).to.equal(before.artist + 400_000n);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 100_000n);
      expect(await usdc.balanceOf(buyer.address)).to.equal(before.buyer - q.total);
    });

    it("self-referral blocked; unjoined affiliate blocked", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n);
      await expect(camp.connect(affiliate).buyViaCampaign(1n, id, affiliate.address))
        .to.be.revertedWithCustomError(camp, "SelfReferral");
      await expect(camp.connect(buyer).buyViaCampaign(1n, id, buyer2.address))
        .to.be.revertedWithCustomError(camp, "NotAffiliate");
    });

    it("campaign for another seller/track does not settle this listing", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await camp.connect(artist).createCampaign(trackId, 1000, 0); // artist's campaign
      await camp.connect(affiliate).joinCampaign(1n);
      await expect(camp.connect(buyer).buyViaCampaign(1n, id, affiliate.address))
        .to.be.revertedWithCustomError(camp, "ListingMismatch");
      expect((await reg.listings(id)).active).to.equal(true);
    });

    it("deactivation and expiry stop future commissions; rate change is forward-only", async function () {
      const ids = await pinSlot(reg, seller, trackId, 3);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n);
      await camp.connect(buyer).buyViaCampaign(1n, ids[0], affiliate.address);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);

      await camp.connect(seller).updateCampaignRate(1n, 2000); // 20% going forward
      await camp.connect(buyer).buyViaCampaign(1n, ids[1], affiliate.address);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(150_000n);

      await camp.connect(seller).setCampaignActive(1n, false);
      await expect(camp.connect(buyer).buyViaCampaign(1n, ids[2], affiliate.address))
        .to.be.revertedWithCustomError(camp, "CampaignInactive");
      // Plain sale still works after deactivation.
      await reg.connect(buyer).buyPinned(ids[2]);
      expect(await reg.ownerOf(ids[2])).to.equal(buyer.address);
    });

    it("expired campaign cannot be joined or bought through", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      const now = (await ethers.provider.getBlock("latest")).timestamp;
      await camp.connect(seller).createCampaign(trackId, 1000, now + 100);
      await camp.connect(affiliate).joinCampaign(1n);
      await network.provider.send("evm_increaseTime", [200]);
      await network.provider.send("evm_mine", []);
      await expect(camp.connect(buyer).buyViaCampaign(1n, id, affiliate.address))
        .to.be.revertedWithCustomError(camp, "CampaignExpired");
      await expect(camp.connect(buyer2).joinCampaign(1n))
        .to.be.revertedWithCustomError(camp, "CampaignExpired");
    });

    it("sale clears anchored WOTS pattern, same as plain buyPinned", async function () {
      const pkHash = ethers.keccak256(ethers.toUtf8Bytes("pattern"));
      await reg.connect(seller)["buyCopy(uint256,bytes32)"](trackId, pkHash);
      await reg.connect(seller).pinForSale(1n, PRICE);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n);
      await camp.connect(buyer).buyViaCampaign(1n, 1n, affiliate.address);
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
      await expect(camp.connect(buyer).buySlotCopies(0n, buyIds, ethers.ZeroAddress))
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
      await camp.connect(affiliate).joinCampaign(1n);
      const buyIds = ids.slice(0, 4);
      const q = await camp.quoteSlotBuy(1n, buyIds, affiliate.address);
      expect(q.commissionTotal).to.equal(4n * 50_000n);
      expect(q.sellerNetTotal).to.equal(4n * 450_000n);
      expect(q.total).to.equal(4n * (PRICE + ARTIST_CENT + TREASURY_CENT));

      const before = await balances(usdc, {
        seller: seller.address, affiliate: affiliate.address, buyer: buyer.address,
      });
      await camp.connect(buyer).buySlotCopies(1n, buyIds, affiliate.address);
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
      await camp.connect(buyer).buySlotCopies(0n, ids, ethers.ZeroAddress);
      for (const id of ids) {
        expect(await reg.ownerOf(id)).to.equal(buyer.address);
        expect((await reg.listings(id)).active).to.equal(false);
      }
      // Re-buying a depleted slot reverts; nothing settles.
      await expect(camp.connect(buyer2).buySlotCopies(0n, ids, ethers.ZeroAddress))
        .to.be.revertedWithCustomError(camp, "NotPinned");
    });

    it("mixed slot terms revert atomically (price/seller/track mismatch)", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      const [other] = await pinSlot(reg, seller, trackId, 1, 600_000n);
      await expect(
        camp.connect(buyer).buySlotCopies(0n, [ids[0], other], ethers.ZeroAddress)
      ).to.be.revertedWithCustomError(camp, "ListingMismatch");
      expect((await reg.listings(ids[0])).active).to.equal(true);
      expect(await reg.ownerOf(ids[0])).to.equal(seller.address);
    });

    it("duplicate token in one checkout reverts atomically", async function () {
      const [id] = await pinSlot(reg, seller, trackId, 1);
      await expect(
        camp.connect(buyer).buySlotCopies(0n, [id, id], ethers.ZeroAddress)
      ).to.be.reverted;
      expect((await reg.listings(id)).active).to.equal(true);
      expect(await reg.ownerOf(id)).to.equal(seller.address);
    });

    it("quantity bounds: 0 and >100 revert", async function () {
      await expect(camp.connect(buyer).buySlotCopies(0n, [], ethers.ZeroAddress))
        .to.be.revertedWithCustomError(camp, "InvalidQuantity");
      const many = Array.from({ length: 101 }, (_, i) => BigInt(i + 1));
      await expect(camp.connect(buyer).buySlotCopies(0n, many, ethers.ZeroAddress))
        .to.be.revertedWithCustomError(camp, "InvalidQuantity");
    });

    it("seller cannot buy own slot; affiliate cannot self-refer in slot", async function () {
      const ids = await pinSlot(reg, seller, trackId, 2);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n);
      await expect(camp.connect(seller).buySlotCopies(0n, ids, ethers.ZeroAddress))
        .to.be.revertedWithCustomError(camp, "ListingMismatch");
      await expect(camp.connect(affiliate).buySlotCopies(1n, ids, affiliate.address))
        .to.be.revertedWithCustomError(camp, "SelfReferral");
    });

    it("campaigns contract never holds USDC or NFTs", async function () {
      const ids = await pinSlot(reg, seller, trackId, 10);
      await camp.connect(seller).createCampaign(trackId, 1000, 0);
      await camp.connect(affiliate).joinCampaign(1n);
      await camp.connect(buyer).buySlotCopies(1n, ids.slice(0, 3), affiliate.address);
      expect(await usdc.balanceOf(await camp.getAddress())).to.equal(0n);
      expect(await reg.balanceOf(await camp.getAddress())).to.equal(0n);
    });
  });

  describe("affiliate profile pins — deliberate on-chain attribution", function () {
    async function campaignWithPin(count = 10) {
      const ids = await pinSlot(reg, seller, trackId, count);
      await camp.connect(seller).createCampaign(trackId, 1000, 0); // 10%
      await camp.connect(affiliate).joinCampaign(1n);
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
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(0, 3), affiliate.address)
      ).to.emit(camp, "SlotPurchase")
        .withArgs(buyer.address, seller.address, 1n, affiliate.address, trackId, 3n, PRICE,
          3n * PRICE, 3n * 50_000n, 3n * 450_000n, 3n * ARTIST_CENT, 3n * TREASURY_CENT,
          3n * (PRICE + ARTIST_CENT + TREASURY_CENT));
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate + 150_000n);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 3n * 450_000n);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(150_000n);
      // Single-copy profile purchase works too.
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[3], affiliate.address);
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
      await camp.connect(buyer).buySlotCopies(0n, ids.slice(0, 2), ethers.ZeroAddress);
      await reg.connect(buyer).buyPinned(ids[2]);
      expect(await usdc.balanceOf(seller.address)).to.equal(before.seller + 3n * PRICE);
      expect(await usdc.balanceOf(affiliate.address)).to.equal(before.affiliate);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(0n);
    });

    it("unpinned affiliate earns nothing: profile checkout reverts after unpin", async function () {
      const ids = await campaignWithPin(10);
      // Never pinned: profile checkout reverts.
      await expect(
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(0, 1), affiliate.address)
      ).to.be.revertedWithCustomError(camp, "NotPinnedToProfile");
      await camp.connect(affiliate).pinCampaignToProfile(1n);
      await camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address);
      expect(await camp.affiliateEarnings(affiliate.address)).to.equal(50_000n);
      // Unpin: later profile sales revert and earn nothing more.
      await camp.connect(affiliate).unpinCampaignFromProfile(1n);
      await expect(
        camp.connect(buyer).buySlotViaAffiliateProfile(1n, ids.slice(1, 3), affiliate.address)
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
        camp.connect(buyer).buyViaAffiliateProfile(1n, ids[0], affiliate.address)
      ).to.be.revertedWithCustomError(camp, "NotAffiliate");
    });
  });
});
