const { expect } = require("chai");
const { ethers, network } = require("hardhat");

const USDC_ADDR = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359";
const MINT_FEE_PER_COPY = 10_000n;
const SAMPLE_FEE = 10_000n;
const PIN_FEE = 10_000n;
const TRANSFER_FEE = 20_000n;
const ARTIST_SHARE = 10_000n;
const TREASURY_SHARE = 10_000n;
const MAX_TOTAL = 100_000_000_000n; // generous maxTotal guard for legacy-path tests
const DUMMY_PK = ethers.keccak256(ethers.toUtf8Bytes("dummy-pattern"));
const dummyHashes = (n) => Array.from({ length: n }, (_, i) =>
  ethers.keccak256(ethers.solidityPacked(["string", "uint256"], ["dummy-pattern", i])));

async function setup() {
  const [owner, artist, fan, fan2, treasury] = await ethers.getSigners();
  const MockArtifact = require("../artifacts/contracts/MockUSDC.sol/MockUSDC.json");
  await network.provider.send("hardhat_setCode", [
    USDC_ADDR,
    MockArtifact.deployedBytecode,
  ]);
  const usdc = await ethers.getContractAt("MockUSDC", USDC_ADDR);
  const Registry = await ethers.getContractFactory("BoltedAudioValueRegistry");
  const reg = await Registry.deploy(treasury.address);
  const big = 100_000_000_000n; // 100,000 USDC (6 decimals)
  for (const a of [owner, artist, fan, fan2]) {
    await usdc.mint(a.address, big);
    await usdc.connect(a).approve(await reg.getAddress(), big);
  }
  return { owner, artist, fan, fan2, treasury, usdc, reg };
}

async function createTrack(reg, artist, opts = {}) {
  const {
    mediaType = 0,
    contentHash = ethers.keccak256(ethers.toUtf8Bytes("master-audio")),
    description = "Range",
    imageURI = "https://example.com/cover.png",
    sampleURI = "https://example.com/sample.mp3",
    mediaURI = "https://example.com/master.mp3",
    price = 250_000n,
  } = opts;
  const trackId = await reg
    .connect(artist)
    .createTrack.staticCall(
      mediaType,
      contentHash,
      description,
      imageURI,
      sampleURI,
      mediaURI,
      price
    );
  await reg
    .connect(artist)
    .createTrack(
      mediaType,
      contentHash,
      description,
      imageURI,
      sampleURI,
      mediaURI,
      price
    );
  return trackId;
}

describe("BoltedAudioValueRegistry v3 — lifecycle, transfers, market, admin", function () {
  let owner, artist, fan, fan2, treasury, usdc, reg;

  beforeEach(async function () {
    ({ owner, artist, fan, fan2, treasury, usdc, reg } = await setup());
  });

  describe("createTrack validation", function () {
    it("creates a track with the stored URIs and fields", async function () {
      const hash = ethers.keccak256(ethers.toUtf8Bytes("master-audio"));
      const trackId = await createTrack(reg, artist);
      const t = await reg.tracks(trackId);
      expect(t.artist).to.equal(artist.address);
      expect(t.mediaType).to.equal(0);
      expect(t.contentHash).to.equal(hash);
      expect(t.description).to.equal("Range");
      expect(t.imageURI).to.equal("https://example.com/cover.png");
      expect(t.sampleURI).to.equal("https://example.com/sample.mp3");
      expect(t.mediaURI).to.equal("https://example.com/master.mp3");
      expect(t.price).to.equal(250_000n);
      expect(t.exists).to.equal(true);
    });

    it("reverts on mediaType > 2", async function () {
      await expect(
        createTrack(reg, artist, { mediaType: 3 })
      ).to.be.revertedWithCustomError(reg, "InvalidMediaType");
    });

    it("reverts on a zero content hash", async function () {
      await expect(
        createTrack(reg, artist, { contentHash: ethers.ZeroHash })
      ).to.be.revertedWithCustomError(reg, "EmptyContentHash");
    });

    it("reverts on an empty description", async function () {
      await expect(
        createTrack(reg, artist, { description: "" })
      ).to.be.revertedWithCustomError(reg, "DescriptionEmpty");
    });

    it("reverts on a description over 200 bytes", async function () {
      await expect(
        createTrack(reg, artist, { description: "x".repeat(201) })
      ).to.be.revertedWithCustomError(reg, "DescriptionTooLong");
    });

    it("accepts a description of exactly 200 bytes", async function () {
      const trackId = await createTrack(reg, artist, {
        description: "x".repeat(200),
      });
      expect(await reg.tracks(trackId)).to.not.equal(null);
    });

    it("reverts on an empty sampleURI or mediaURI", async function () {
      await expect(
        createTrack(reg, artist, { sampleURI: "" })
      ).to.be.revertedWithCustomError(reg, "EmptySampleURI");
      await expect(
        createTrack(reg, artist, { mediaURI: "" })
      ).to.be.revertedWithCustomError(reg, "EmptyMediaURI");
    });

    it("allows an empty imageURI (SVG fallback)", async function () {
      const trackId = await createTrack(reg, artist, { imageURI: "" });
      expect((await reg.tracks(trackId)).imageURI).to.equal("");
    });

    it("reverts on a non ipfs/https URI scheme", async function () {
      await expect(
        createTrack(reg, artist, { imageURI: "ftp://example.com/c.png" })
      ).to.be.revertedWithCustomError(reg, "InvalidURI");
      await expect(
        createTrack(reg, artist, { mediaURI: "ar://example.com/m.mp3" })
      ).to.be.revertedWithCustomError(reg, "InvalidURI");
    });

    it("reverts on a URI over 512 bytes", async function () {
      await expect(
        createTrack(reg, artist, {
          imageURI: "https://example.com/" + "x".repeat(500),
        })
      ).to.be.revertedWithCustomError(reg, "URITooLong");
    });
  });

  describe("updateTrackURIs", function () {
    it("the artist can update URIs; contentHash and mediaType stay fixed", async function () {
      const hash = ethers.keccak256(ethers.toUtf8Bytes("master-audio"));
      const trackId = await createTrack(reg, artist);
      await expect(
        reg
          .connect(artist)
          .updateTrackURIs(
            trackId,
            "ipfs://QmNewCover",
            "https://example.com/s2.mp3",
            "https://example.com/m2.mp3"
          )
      )
        .to.emit(reg, "TrackURIsUpdated")
        .withArgs(
          trackId,
          "ipfs://QmNewCover",
          "https://example.com/s2.mp3",
          "https://example.com/m2.mp3"
        );
      const t = await reg.tracks(trackId);
      expect(t.imageURI).to.equal("ipfs://QmNewCover");
      expect(t.sampleURI).to.equal("https://example.com/s2.mp3");
      expect(t.mediaURI).to.equal("https://example.com/m2.mp3");
      expect(t.contentHash).to.equal(hash);
      expect(t.mediaType).to.equal(0);
    });

    it("a non-artist cannot update track URIs", async function () {
      const trackId = await createTrack(reg, artist);
      await expect(
        reg
          .connect(fan)
          .updateTrackURIs(
            trackId,
            "",
            "https://example.com/s.mp3",
            "https://example.com/m.mp3"
          )
      ).to.be.revertedWithCustomError(reg, "NotTrackArtist");
    });

  });

  describe("profiles (free, 1 per wallet, no player NFT)", function () {
    it("registerProfile is free, one per wallet, stores name/URI", async function () {
      const before = await usdc.balanceOf(fan.address);
      await expect(reg.connect(fan).registerProfile("Fan One", "https://example.com/fan.json"))
        .to.emit(reg, "ProfileCreated").withArgs(fan.address);
      expect(await usdc.balanceOf(fan.address)).to.equal(before);
      expect((await reg.profiles(fan.address)).exists).to.equal(true);
      const pr = await reg.profiles(fan.address);
      expect(pr.name).to.equal("Fan One"); expect(pr.exists).to.equal(true);
      expect(await reg.profileCount()).to.equal(1n);
      // second call updates, does not create a second profile
      await reg.connect(fan).registerProfile("Fan Uno", "");
      expect(await reg.profileCount()).to.equal(1n);
      expect((await reg.profiles(fan.address)).name).to.equal("Fan Uno");
    });
    it("profile auto-generates on first interaction (buyCopy/createTrack)", async function () {
      const trackId = await createTrack(reg, artist);
      expect((await reg.profiles(artist.address)).exists).to.equal(true);
      expect((await reg.profiles(fan.address)).exists).to.equal(false);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      expect((await reg.profiles(fan.address)).exists).to.equal(true);
    });
    it("library is enumerable owned files", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      expect(await reg.balanceOf(fan.address)).to.equal(2n);
      expect(await reg.tokenOfOwnerByIndex(fan.address, 0)).to.equal(1n);
      expect(await reg.tokenOfOwnerByIndex(fan.address, 1)).to.equal(2n);
      expect(await reg.totalSupply()).to.equal(2n);
    });
  });

  describe("buyCopy + buyBatch", function () {
    it("buyCopy pays the artist price + $0.01 creation fee to the treasury", async function () {
      const trackId = await createTrack(reg, artist);
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId()))
        .to.emit(reg, "FileMinted")
        .withArgs(trackId, 1n, fan.address, 250_000n);
      expect(await usdc.balanceOf(artist.address)).to.equal(
        artistBefore + 250_000n
      );
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + MINT_FEE_PER_COPY
      );
      expect(await reg.fileTrack(1n)).to.equal(trackId);
      expect(await reg.ownerOf(1n)).to.equal(fan.address);
    });

    it("buyCopy of a free track charges only the $0.01 fee", async function () {
      const trackId = await createTrack(reg, artist, { price: 0n });
      const artistBefore = await usdc.balanceOf(artist.address);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore);
    });

    it("buyBatch mints 100 sequential tokens for 100x price + $1.00 ($0.01/copy)", async function () {
      const trackId = await createTrack(reg, artist);
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).buyBatch(trackId, 100, dummyHashes(100), await reg.nextTokenId()))
        .to.emit(reg, "BatchMinted")
        .withArgs(trackId, fan.address, 1n, 100n);
      expect(await usdc.balanceOf(artist.address)).to.equal(
        artistBefore + 250_000n * 100n
      );
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + 1_000_000n
      );
      expect(await reg.balanceOf(fan.address)).to.equal(100n);
      expect(await reg.ownerOf(100n)).to.equal(fan.address);
      expect(await reg.fileTrack(100n)).to.equal(trackId);
    });

    it("buyCopy / buyBatch revert for a nonexistent track", async function () {
      await expect(
        reg.connect(fan).buyCopy(999, DUMMY_PK, await reg.nextTokenId())
      ).to.be.revertedWithCustomError(reg, "TrackNotFound");
      await expect(
        reg.connect(fan).buyBatch(999, 100, dummyHashes(100), await reg.nextTokenId())
      ).to.be.revertedWithCustomError(reg, "TrackNotFound");
    });
  });

  describe("direct-transfer blocks", function () {
    it("direct transferFrom / safeTransferFrom on a file token reverts", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan).transferFrom(fan.address, fan2.address, 1n)
      ).to.be.revertedWithCustomError(reg, "DirectTransferBlocked");
      await expect(
        reg
          .connect(fan)
          ["safeTransferFrom(address,address,uint256)"](
            fan.address,
            fan2.address,
            1n
          )
      ).to.be.revertedWithCustomError(reg, "DirectTransferBlocked");
    });


    it("transferFile by a non-owner reverts", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan2).transferFile(1n, fan2.address)
      ).to.be.revertedWithCustomError(reg, "NotTokenOwner");
    });
  });

  describe("transferFile + transferBatch", function () {
    it("transferFile moves the token for a $0.02 split fee", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).transferFile(1n, fan2.address))
        .to.emit(reg, "FileTransferred")
        .withArgs(1n, fan.address, fan2.address);
      expect(await reg.ownerOf(1n)).to.equal(fan2.address);
      expect(await usdc.balanceOf(artist.address)).to.equal(
        artistBefore + ARTIST_SHARE
      );
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + TREASURY_SHARE
      );
    });

    it("transferFile unpins a pinned token first", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await reg.connect(fan).transferFile(1n, fan2.address);
      expect((await reg.listings(1n)).active).to.equal(false);
    });

    it("transferBatch moves many same-track files for one flat $0.02", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyBatch(trackId, 100, dummyHashes(100), await reg.nextTokenId());
      const ids = Array.from({ length: 10 }, (_, i) => BigInt(i + 1));
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).transferBatch(ids, fan2.address))
        .to.emit(reg, "BatchTransferred")
        .withArgs(fan.address, fan2.address, 10n);
      expect(await reg.ownerOf(10n)).to.equal(fan2.address);
      expect(await reg.balanceOf(fan2.address)).to.equal(10n);
      // One flat fee, not per-token.
      expect(await usdc.balanceOf(artist.address)).to.equal(
        artistBefore + ARTIST_SHARE
      );
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + TREASURY_SHARE
      );
    });

    it("transferBatch reverts on mixed tracks", async function () {
      const t1 = await createTrack(reg, artist, { description: "A" });
      const t2 = await createTrack(reg, artist, { description: "B" });
      await reg.connect(fan).buyCopy(t1, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).buyCopy(t2, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan).transferBatch([1n, 2n], fan2.address)
      ).to.be.revertedWithCustomError(reg, "BatchTrackMismatch");
    });

    it("transferBatch reverts on 0 or 101 tokens", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyBatch(trackId, 100, dummyHashes(100), await reg.nextTokenId());
      await expect(
        reg.connect(fan).transferBatch([], fan2.address)
      ).to.be.revertedWithCustomError(reg, "InvalidBatchSize");
      const ids = Array.from({ length: 101 }, (_, i) => BigInt(i + 1));
      await expect(
        reg.connect(fan).transferBatch(ids, fan2.address)
      ).to.be.revertedWithCustomError(reg, "InvalidBatchSize");
    });

    it("transferBatch reverts when a file is frozen", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyBatch(trackId, 100, dummyHashes(100), await reg.nextTokenId());
      await reg.connect(owner).freezeFile(2n);
      await expect(
        reg.connect(fan).transferBatch([1n, 2n], fan2.address)
      ).to.be.revertedWithCustomError(reg, "TokenFrozen");
    });
  });

  describe("sales page pin/unpin", function () {
    it("pinForSale charges $0.01 to treasury, locks onto sales page", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).pinForSale(1n, 500_000n))
        .to.emit(reg, "Pinned")
        .withArgs(1n, fan.address, 500_000n);
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + PIN_FEE
      );
      const l = await reg.listings(1n);
      expect(l.seller).to.equal(fan.address);
      expect(l.price).to.equal(500_000n);
      expect(l.active).to.equal(true);
    });

    it("pinForSale reverts on zero price or double pin", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan).pinForSale(1n, 0n)
      ).to.be.revertedWithCustomError(reg, "ZeroPrice");
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await expect(
        reg.connect(fan).pinForSale(1n, 600_000n)
      ).to.be.revertedWithCustomError(reg, "AlreadyPinned");
    });

    it("unpin works for seller only and is FREE", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await expect(
        reg.connect(fan2).unpinFromSale(1n)
      ).to.be.revertedWithCustomError(reg, "NotSeller");
      await expect(reg.connect(fan).unpinFromSale(1n))
        .to.emit(reg, "Unpinned")
        .withArgs(1n, fan.address);
      expect((await reg.listings(1n)).active).to.equal(false);
      await expect(
        reg.connect(fan).unpinFromSale(1n)
      ).to.be.revertedWithCustomError(reg, "NotPinned");
    });

    it("buyPinned settles: price to seller + $0.02 split, token moves", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      const sellerBefore = await usdc.balanceOf(fan.address);
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan2).buyPinned(1n, MAX_TOTAL))
        .to.emit(reg, "Sold")
        .withArgs(1n, fan.address, fan2.address, 500_000n);
      expect(await reg.ownerOf(1n)).to.equal(fan2.address);
      expect((await reg.listings(1n)).active).to.equal(false);
      expect(await usdc.balanceOf(fan.address)).to.equal(
        sellerBefore + 500_000n
      );
      expect(await usdc.balanceOf(artist.address)).to.equal(
        artistBefore + ARTIST_SHARE
      );
      expect(await usdc.balanceOf(treasury.address)).to.equal(
        treasuryBefore + TREASURY_SHARE
      );
    });

    it("the seller cannot buy their own pinned copy", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await expect(
        reg.connect(fan).buyPinned(1n, MAX_TOTAL)
      ).to.be.revertedWithCustomError(reg, "SellerCannotBuy");
    });

    it("buyPinned on a frozen file reverts", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await reg.connect(owner).freezeFile(1n);
      await expect(
        reg.connect(fan2).buyPinned(1n, MAX_TOTAL)
      ).to.be.revertedWithCustomError(reg, "TokenFrozen");
    });
  });

  describe("admin: freeze, treasury, pause, ownership", function () {
    it("freeze/unfreeze is owner-only and only for files", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan).freezeFile(1n)
      ).to.be.revertedWithCustomError(reg, "OwnableUnauthorizedAccount");
      await expect(reg.connect(owner).freezeFile(1n))
        .to.emit(reg, "FileFrozen")
        .withArgs(1n);
      expect(await reg.frozen(1n)).to.equal(true);
      await expect(reg.connect(owner).unfreezeFile(1n))
        .to.emit(reg, "FileUnfrozen")
        .withArgs(1n);
      expect(await reg.frozen(1n)).to.equal(false);
      await expect(
        reg.connect(owner).freezeFile(999n)
      ).to.be.revertedWithCustomError(reg, "NotFile");
    });

    it("setTreasury is owner-only, rejects zero, and emits", async function () {
      await expect(
        reg.connect(fan).setTreasury(fan2.address)
      ).to.be.revertedWithCustomError(reg, "OwnableUnauthorizedAccount");
      await expect(
        reg.connect(owner).setTreasury(ethers.ZeroAddress)
      ).to.be.revertedWithCustomError(reg, "ZeroAddress");
      await expect(reg.connect(owner).setTreasury(fan2.address))
        .to.emit(reg, "TreasuryUpdated")
        .withArgs(treasury.address, fan2.address);
      expect(await reg.treasury()).to.equal(fan2.address);
    });

    it("pause blocks money moves; unpause restores them ", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(owner).pause();
      expect(await reg.paused()).to.equal(true);
      await expect(
        reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId())
      ).to.be.revertedWithCustomError(reg, "EnforcedPause");
      await reg.connect(owner).unpause();
      expect(await reg.paused()).to.equal(false);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      expect(await reg.ownerOf(1n)).to.equal(fan.address);
    });

    it("ownership is two-step: transfer then accept", async function () {
      expect(await reg.owner()).to.equal(owner.address);
      await reg.connect(owner).transferOwnership(fan.address);
      expect(await reg.pendingOwner()).to.equal(fan.address);
      expect(await reg.owner()).to.equal(owner.address);
      await reg.connect(fan).acceptOwnership();
      expect(await reg.owner()).to.equal(fan.address);
      expect(await reg.pendingOwner()).to.equal(ethers.ZeroAddress);
    });

    it("the constructor rejects a zero treasury", async function () {
      const Registry = await ethers.getContractFactory(
        "BoltedAudioValueRegistry"
      );
      await expect(
        Registry.deploy(ethers.ZeroAddress)
      ).to.be.revertedWithCustomError(Registry, "ZeroAddress");
    });
  });

  describe("constants + registry holds no USDC", function () {
    it("fee constants match the settled schedule", async function () {
      expect(await reg.MINT_FEE_PER_COPY()).to.equal(10_000n);
      expect(await reg.MIN_BATCH_SIZE()).to.equal(10n);
      expect(await reg.BATCH_SIZE()).to.equal(100n);
      expect(await reg.SAMPLE_FEE()).to.equal(10_000n);
      expect(await reg.PIN_FEE()).to.equal(10_000n);
      expect(reg.PLAYER_PRICE).to.equal(undefined);
      expect(reg.mintPlayer).to.equal(undefined);
      expect(await reg.TRANSFER_FEE()).to.equal(20_000n);
      expect(await reg.ARTIST_SHARE()).to.equal(10_000n);
      expect(await reg.TREASURY_SHARE()).to.equal(10_000n);
      expect(await reg.MAX_DESCRIPTION_BYTES()).to.equal(200n);
      expect(await reg.MAX_URI_BYTES()).to.equal(512n);
      expect(await reg.USDC()).to.equal(USDC_ADDR);
      expect(await reg.name()).to.equal("Bolted Audio Value");
      expect(await reg.symbol()).to.equal("BAV");
    });

    it("the registry holds no USDC after a full round trip", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).buyBatch(trackId, 100, dummyHashes(100), await reg.nextTokenId());
      await reg.connect(fan).pinForSale(2n, 500_000n);
      await reg.connect(fan2).buyPinned(2n, MAX_TOTAL);
      await reg.connect(fan).hearSample(trackId);
      expect(await usdc.balanceOf(await reg.getAddress())).to.equal(0n);
    });
  });

  describe("fee transparency: quotes + FeeBreakdown sums", function () {
    it("quotes return exact splits before signing", async function () {
      const trackId = await createTrack(reg, artist);
      let q = await reg.quoteMint(trackId);
      expect(q.artistAmount).to.equal(250_000n); expect(q.treasuryAmount).to.equal(10_000n);
      expect(q.artistAmount + q.treasuryAmount).to.equal(q.total);
      q = await reg.quoteBatchMint(trackId, 100);
      expect(q.artistAmount).to.equal(25_000_000n); expect(q.treasuryAmount).to.equal(1_000_000n);
      expect(q.artistAmount + q.treasuryAmount).to.equal(q.total);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      q = await reg.quoteTransfer(1n, fan.address);
      expect(q.artist).to.equal(artist.address);
      expect(q.artistAmount + q.treasuryAmount).to.equal(q.total);
      expect(await reg.PIN_FEE()).to.equal(PIN_FEE);
      await reg.connect(fan).pinForSale(1n, 500_000n);
      q = await reg.quoteBuyPinned(1n);
      expect(q.sellerAmount + q.artistAmount + q.treasuryAmount).to.equal(q.total);
    });
    it("FeeBreakdown amounts sum to total on mint/pin/buy/transfer; unpin emits none", async function () {
      const trackId = await createTrack(reg, artist);
      const check = async (txPromise) => {
        const rc = await (await txPromise).wait();
        let found = 0;
        for (const log of rc.logs) {
          try { const e = reg.interface.parseLog(log);
            if (e && e.name === "FeeBreakdown") { found++;
              expect(e.args.artistAmount + e.args.sellerAmount + e.args.treasuryAmount).to.equal(e.args.total); }
          } catch {}
        }
        expect(found).to.be.greaterThan(0);
      };
      await check(reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId()));
      await check(reg.connect(fan).pinForSale(1n, 500_000n));
      await check(reg.connect(fan2).buyPinned(1n, MAX_TOTAL));
      await check(reg.connect(fan2).transferFile(1n, fan.address));
      await reg.connect(fan).pinForSale(1n, 500_000n);
      // Unpin is free: no FeeBreakdown, no USDC moves.
      const fanBefore = await usdc.balanceOf(fan.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      const rc = await (await reg.connect(fan).unpinFromSale(1n)).wait();
      for (const log of rc.logs) {
        try { const e = reg.interface.parseLog(log);
          expect(e && e.name).to.not.equal("FeeBreakdown");
        } catch {}
      }
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore);
      expect(await usdc.balanceOf(treasury.address)).to.equal(treasuryBefore);
    });
  });

  describe("2026-12-11 fee decisions", function () {
    it("buyBatch accepts 10..100 at $0.01/copy, rejects 9 and 101", async function () {
      const trackId = await createTrack(reg, artist);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await reg.connect(fan).buyBatch(trackId, 10, dummyHashes(10), await reg.nextTokenId());
      expect(await reg.balanceOf(fan.address)).to.equal(10n);
      expect(await usdc.balanceOf(treasury.address)).to.equal(treasuryBefore + 100_000n);
      await expect(reg.connect(fan).buyBatch(trackId, 9, dummyHashes(9), await reg.nextTokenId())).to.be.revertedWithCustomError(reg, "InvalidBatchSize");
      await expect(reg.connect(fan).buyBatch(trackId, 101, dummyHashes(101), await reg.nextTokenId())).to.be.revertedWithCustomError(reg, "InvalidBatchSize");
    });
    it("artist sending own file pays only $0.01 (treasury cent)", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(artist).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      const artistBefore = await usdc.balanceOf(artist.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await reg.connect(artist).transferFile(1n, fan.address);
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore - 10_000n);
      expect(await usdc.balanceOf(treasury.address)).to.equal(treasuryBefore + 10_000n);
      const q = await reg.quoteTransfer(1n, artist.address);
      expect(q.artistAmount).to.equal(0n); expect(q.total).to.equal(10_000n);
    });
    it("artist batch-sending own files pays flat $0.01 total", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(artist).buyBatch(trackId, 10, dummyHashes(10), await reg.nextTokenId());
      const artistBefore = await usdc.balanceOf(artist.address);
      await reg.connect(artist).transferBatch([1n,2n,3n], fan.address);
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore - 10_000n);
    });
    it("buyPinned from artist-seller: buyer pays price + $0.01 only", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(artist).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(artist).pinForSale(1n, 500_000n);
      const q = await reg.quoteBuyPinned(1n);
      expect(q.artistAmount).to.equal(0n); expect(q.treasuryAmount).to.equal(10_000n);
      expect(q.total).to.equal(510_000n);
      const fanBefore = await usdc.balanceOf(fan.address);
      await reg.connect(fan).buyPinned(1n, MAX_TOTAL);
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore - 510_000n);
    });
    it("sample charges $0.01 to artist once per wallet per track", async function () {
      const trackId = await createTrack(reg, artist);
      const artistBefore = await usdc.balanceOf(artist.address);
      const fanBefore = await usdc.balanceOf(fan.address);
      let q = await reg.quoteSample(trackId, fan.address);
      expect(q.artistAmount).to.equal(SAMPLE_FEE); expect(q.total).to.equal(SAMPLE_FEE);
      await reg.connect(fan).hearSample(trackId);
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore + SAMPLE_FEE);
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore - SAMPLE_FEE);
      q = await reg.quoteSample(trackId, fan.address);
      expect(q.total).to.equal(0n);
      await reg.connect(fan).hearSample(trackId); // repeat: free
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore - SAMPLE_FEE);
      await reg.connect(artist).hearSample(trackId); // artist: free
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore + SAMPLE_FEE);
    });
  });

  describe("2026-12-11 fix pass — registry", function () {
    it("unanchored buyCopy/buyBatch forms are gone", async function () {
      expect(reg.interface.hasFunction("buyCopy(uint256)")).to.equal(false);
      expect(reg.interface.hasFunction("buyBatch(uint256,uint256)")).to.equal(false);
      expect(reg.interface.hasFunction("buyCopy(uint256,bytes32)")).to.equal(false);
      expect(reg.interface.hasFunction("buyCopy(uint256,bytes32,uint256)")).to.equal(true);
      expect(reg.interface.hasFunction(
        "buyBatch(uint256,uint256,bytes32[],uint256)")).to.equal(true);
    });

    it("buyCopy expectedTokenId guard reverts on interleave; unpin works while paused", async function () {
      const trackId = await createTrack(reg, artist);
      const next = await reg.nextTokenId();
      await expect(reg.connect(fan).buyCopy(trackId, DUMMY_PK, next + 1n))
        .to.be.revertedWithCustomError(reg, "ExpectedTokenIdMismatch");
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      const tokenId = (await reg.nextTokenId()) - 1n;
      await reg.connect(fan).pinForSale(tokenId, 500_000n);
      await reg.pause();
      await reg.connect(fan).unpinFromSale(tokenId); // exit never blocked
      expect((await reg.listings(tokenId)).active).to.equal(false);
      await reg.unpause();
    });

    it("maxTotal guard: exact total settles, below-total and 0 revert", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      const q = await reg.quoteBuyPinned(1n);
      expect(q.total).to.equal(520_000n);
      await expect(reg.connect(fan2).buyPinned(1n, q.total - 1n))
        .to.be.revertedWithCustomError(reg, "TotalExceedsMax");
      await expect(reg.connect(fan2).buyPinned(1n, 0n))
        .to.be.revertedWithCustomError(reg, "TotalExceedsMax");
      expect((await reg.listings(1n)).active).to.equal(true);
      await reg.connect(fan2).buyPinned(1n, q.total);
      expect(await reg.ownerOf(1n)).to.equal(fan2.address);
    });

    it("maxTotal guard: unpin + re-pin higher cannot exceed buyer's guard", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      const quoted = (await reg.quoteBuyPinned(1n)).total; // 520_000
      // Seller reprices between quote and execution.
      await reg.connect(fan).unpinFromSale(1n);
      await reg.connect(fan).pinForSale(1n, 900_000n);
      const fan2Before = await usdc.balanceOf(fan2.address);
      await expect(reg.connect(fan2).buyPinned(1n, quoted))
        .to.be.revertedWithCustomError(reg, "TotalExceedsMax");
      expect(await usdc.balanceOf(fan2.address)).to.equal(fan2Before);
      expect(await reg.ownerOf(1n)).to.equal(fan.address);
      // Buyer who accepts the new price settles at exactly the new total.
      await reg.connect(fan2).buyPinned(1n, 920_000n);
      expect(await usdc.balanceOf(fan2.address)).to.equal(fan2Before - 920_000n);
    });

    it("buyBatch expectedFirstTokenId mismatch reverts (anchor griefing)", async function () {
      const trackId = await createTrack(reg, artist);
      await expect(
        reg.connect(fan).buyBatch(trackId, 10, dummyHashes(10), 999n)
      ).to.be.revertedWithCustomError(reg, "ExpectedTokenIdMismatch");
      // Stale expectation: patterns derived for id 1, another mint lands first.
      await reg.connect(fan2).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await expect(
        reg.connect(fan).buyBatch(trackId, 10, dummyHashes(10), 1n)
      ).to.be.revertedWithCustomError(reg, "ExpectedTokenIdMismatch");
      expect(await reg.balanceOf(fan.address)).to.equal(0n);
      // Correct expectation settles.
      await reg.connect(fan).buyBatch(trackId, 10, dummyHashes(10), 2n);
      expect(await reg.balanceOf(fan.address)).to.equal(10n);
      expect(await reg.ownerOf(2n)).to.equal(fan.address);
    });

    it("unpin is free even with zero balance allowance", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await usdc.connect(fan).approve(await reg.getAddress(), 0n);
      const fanBefore = await usdc.balanceOf(fan.address);
      const treasuryBefore = await usdc.balanceOf(treasury.address);
      await expect(reg.connect(fan).unpinFromSale(1n))
        .to.emit(reg, "Unpinned").withArgs(1n, fan.address);
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore);
      expect(await usdc.balanceOf(treasury.address)).to.equal(treasuryBefore);
    });

    it("freezeTrack blocks mint/play/pin/sale/sample; exit paths stay open; unfreeze restores", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId()); // token 1
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId()); // token 2
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await reg.connect(fan2).hearSample(trackId);
      expect(await reg.canPlay(2n, fan.address)).to.equal(true);

      await expect(reg.connect(fan).freezeTrack(trackId))
        .to.be.revertedWithCustomError(reg, "OwnableUnauthorizedAccount");
      await expect(reg.connect(owner).freezeTrack(999n))
        .to.be.revertedWithCustomError(reg, "TrackNotFound");
      await expect(reg.connect(owner).freezeTrack(trackId))
        .to.emit(reg, "TrackFrozen").withArgs(trackId);
      expect(await reg.trackFrozen(trackId)).to.equal(true);

      // Blocked: mint (single + batch), pin, pinned sale, sample, play.
      await expect(reg.connect(fan2).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId()))
        .to.be.revertedWithCustomError(reg, "TrackIsFrozen");
      await expect(reg.connect(fan2).buyBatch(
        trackId, 10, dummyHashes(10), await reg.nextTokenId()))
        .to.be.revertedWithCustomError(reg, "TrackIsFrozen");
      await expect(reg.connect(fan).pinForSale(2n, 500_000n))
        .to.be.revertedWithCustomError(reg, "TrackIsFrozen");
      await expect(reg.connect(fan2).buyPinned(1n, MAX_TOTAL))
        .to.be.revertedWithCustomError(reg, "TrackIsFrozen");
      await expect(reg.connect(owner).hearSample(trackId))
        .to.be.revertedWithCustomError(reg, "TrackIsFrozen");
      expect(await reg.canPlay(2n, fan.address)).to.equal(false);
      const pb = await reg.getPlaybackData(2n, fan.address);
      expect(pb.allowed).to.equal(false);
      expect(pb.mediaURI).to.equal("");
      const sp = await reg.getSamplePlayback(trackId, fan2.address);
      expect(sp.unlocked).to.equal(false);
      expect(sp.sampleURI).to.equal("");

      // Exit paths stay open: unpin (free) and transfer.
      await reg.connect(fan).unpinFromSale(1n);
      expect((await reg.listings(1n)).active).to.equal(false);
      await reg.connect(fan).transferFile(2n, fan2.address);
      expect(await reg.ownerOf(2n)).to.equal(fan2.address);
      expect(await reg.canPlay(2n, fan2.address)).to.equal(false);

      // Unfreeze restores everything.
      await expect(reg.connect(owner).unfreezeTrack(trackId))
        .to.emit(reg, "TrackUnfrozen").withArgs(trackId);
      expect(await reg.trackFrozen(trackId)).to.equal(false);
      expect(await reg.canPlay(2n, fan2.address)).to.equal(true);
      await reg.connect(fan).pinForSale(1n, 500_000n);
      await reg.connect(fan2).buyPinned(1n, MAX_TOTAL);
      await reg.connect(fan).buyCopy(trackId, DUMMY_PK, await reg.nextTokenId());
    });

    it("renounceOwnership always reverts, including while paused", async function () {
      await expect(reg.connect(owner).renounceOwnership())
        .to.be.revertedWithCustomError(reg, "RenounceDisabled");
      await reg.connect(owner).pause();
      await expect(reg.connect(owner).renounceOwnership())
        .to.be.revertedWithCustomError(reg, "RenounceDisabled");
      expect(await reg.owner()).to.equal(owner.address);
      await reg.connect(owner).unpause(); // never bricked
      expect(await reg.paused()).to.equal(false);
      await expect(reg.connect(fan).renounceOwnership())
        .to.be.revertedWithCustomError(reg, "OwnableUnauthorizedAccount");
    });

    it("gas: buyBatch 100 anchored", async function () {
      const trackId = await createTrack(reg, artist);
      const tx = await reg.connect(fan).buyBatch(
        trackId, 100, dummyHashes(100), await reg.nextTokenId());
      const rc = await tx.wait();
      console.log(`    GAS buyBatch(100 anchored) = ${rc.gasUsed}`);
      expect(await reg.balanceOf(fan.address)).to.equal(100n);
    });
  });
});
