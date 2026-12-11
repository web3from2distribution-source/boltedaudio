const { expect } = require("chai");
const { ethers, network } = require("hardhat");

const USDC_ADDR = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359";
const MINT_FEE_PER_COPY = 10_000n;

async function setup() {
  const [owner, artist, fan, fan2, treasury] = await ethers.getSigners();
  // Place the MockUSDC runtime code at the real Polygon USDC address so the
  // registry's hardcoded USDC calls hit a working token on the local network.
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

function decodeTokenURI(uri) {
  const prefix = "data:application/json;base64,";
  expect(uri.startsWith(prefix)).to.equal(true);
  return JSON.parse(
    Buffer.from(uri.slice(prefix.length), "base64").toString("utf8")
  );
}

function decodeSVG(dataUri) {
  const prefix = "data:image/svg+xml;base64,";
  expect(dataUri.startsWith(prefix)).to.equal(true);
  return Buffer.from(dataUri.slice(prefix.length), "base64").toString("utf8");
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

describe("BoltedAudioValueRegistry v3 — metadata, samples, playback", function () {
  let owner, artist, fan, fan2, treasury, usdc, reg;

  beforeEach(async function () {
    ({ owner, artist, fan, fan2, treasury, usdc, reg } = await setup());
  });

  describe("tokenURI — no player NFT", function () {
    it("tokenURI reverts for an unminted token", async function () {
      await expect(reg.tokenURI(999)).to.be.revertedWithCustomError(reg, "ERC721NonexistentToken");
    });
  });

  describe("tokenURI — file tokens", function () {
    it("file tokenURI uses the custom imageURI and animation_url = mediaURI", async function () {
      const trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId);
      const fileId = 1n; // first token minted in this test
      const meta = decodeTokenURI(await reg.tokenURI(fileId));
      expect(meta.name).to.equal("Range #1");
      expect(meta.description).to.equal("Range");
      expect(meta.image).to.equal("https://example.com/cover.png");
      expect(meta.animation_url).to.equal("https://example.com/master.mp3");
      expect(meta.attributes).to.deep.include({
        trait_type: "Role",
        value: "Media File",
      });
      expect(meta.attributes).to.deep.include({
        trait_type: "Track ID",
        value: Number(trackId),
      });
      expect(meta.attributes).to.deep.include({
        trait_type: "Media Type",
        value: "MP3",
      });
      expect(meta.attributes).to.deep.include({
        trait_type: "Frozen",
        value: "No",
      });
    });

    it("file tokenURI falls back to a non-blank SVG when imageURI is empty", async function () {
      const trackId = await createTrack(reg, artist, { imageURI: "" });
      await reg.connect(fan).buyCopy(trackId);
      const meta = decodeTokenURI(await reg.tokenURI(1n));
      expect(meta.image.startsWith("data:image/svg+xml;base64,")).to.equal(
        true
      );
      const svg = decodeSVG(meta.image);
      expect(svg).to.include("Range");
      expect(svg).to.include(`Track #${trackId}`);
      expect(svg).to.include("Edition #1");
      expect(svg).to.include("MP3");
      expect(svg).to.include("0x");
    });

    it("file SVG shows FROZEN when the file is frozen", async function () {
      const trackId = await createTrack(reg, artist, { imageURI: "" });
      await reg.connect(fan).buyCopy(trackId);
      await reg.connect(owner).freezeFile(1n);
      const meta = decodeTokenURI(await reg.tokenURI(1n));
      const svg = decodeSVG(meta.image);
      expect(svg).to.include("FROZEN");
      expect(meta.attributes).to.deep.include({
        trait_type: "Frozen",
        value: "Yes",
      });
    });

    it("file SVG uses the right media badge for MP4 and WAV", async function () {
      const t1 = await createTrack(reg, artist, {
        mediaType: 1,
        imageURI: "",
        description: "Clip",
      });
      const t2 = await createTrack(reg, artist, {
        mediaType: 2,
        imageURI: "",
        description: "Song",
      });
      await reg.connect(fan).buyCopy(t1);
      await reg.connect(fan).buyCopy(t2);
      const svg1 = decodeSVG(decodeTokenURI(await reg.tokenURI(1n)).image);
      const svg2 = decodeSVG(decodeTokenURI(await reg.tokenURI(2n)).image);
      expect(svg1).to.include("MP4");
      expect(svg2).to.include("WAV");
      expect(decodeTokenURI(await reg.tokenURI(1n)).attributes).to.deep.include(
        { trait_type: "Media Type", value: "MP4" }
      );
    });
  });

  describe("JSON / XML escaping", function () {
    it("a description with quotes and backslashes still parses as valid JSON", async function () {
      const description = 'Say "hi" \\ test';
      const trackId = await createTrack(reg, artist, { description });
      await reg.connect(fan).buyCopy(trackId);
      const meta = decodeTokenURI(await reg.tokenURI(1n)); // JSON.parse must not throw
      expect(meta.description).to.equal(description);
      expect(meta.name).to.equal(`${description} #1`);
    });

    it("a description with < > & is XML-escaped in the SVG fallback", async function () {
      const description = "Rock & Roll <live>";
      const trackId = await createTrack(reg, artist, {
        description,
        imageURI: "",
      });
      await reg.connect(fan).buyCopy(trackId);
      const meta = decodeTokenURI(await reg.tokenURI(1n));
      const svg = decodeSVG(meta.image);
      expect(svg).to.include("Rock &amp; Roll &lt;live&gt;");
      expect(svg).to.not.include("Rock & Roll <live>");
      // The JSON itself still round-trips the raw description.
      expect(meta.description).to.equal(description);
    });
  });

  describe("hearSample + getSamplePlayback", function () {
    it("sample is locked before hearing and unlocked after $0.01 once-only fee", async function () {
      const trackId = await createTrack(reg, artist);
      let pb = await reg.getSamplePlayback(trackId, fan.address);
      expect(pb.unlocked).to.equal(false);
      expect(pb.sampleURI).to.equal("");
      expect(pb.mediaType).to.equal(0);
      expect(pb.imageURI).to.equal("https://example.com/cover.png");

      const artistBefore = await usdc.balanceOf(artist.address);
      const fanBefore = await usdc.balanceOf(fan.address);
      await expect(reg.connect(fan).hearSample(trackId))
        .to.emit(reg, "SampleHeard")
        .withArgs(trackId, fan.address, artist.address);
      expect(await usdc.balanceOf(artist.address)).to.equal(artistBefore + 10_000n);
      expect(await usdc.balanceOf(fan.address)).to.equal(fanBefore - 10_000n);
      expect(await reg.hasHeardSample(trackId, fan.address)).to.equal(true);
      expect(await reg.sampleUnlockedAt(trackId, fan.address)).to.be.gt(0);

      pb = await reg.getSamplePlayback(trackId, fan.address);
      expect(pb.unlocked).to.equal(true);
      expect(pb.sampleURI).to.equal("https://example.com/sample.mp3");
    });

    it("hearSample returns the sample URI", async function () {
      const trackId = await createTrack(reg, artist);
      const uri = await reg.connect(fan).hearSample.staticCall(trackId);
      expect(uri).to.equal("https://example.com/sample.mp3");
    });

    it("the artist is always unlocked", async function () {
      const trackId = await createTrack(reg, artist);
      const pb = await reg.getSamplePlayback(trackId, artist.address);
      expect(pb.unlocked).to.equal(true);
      expect(pb.sampleURI).to.equal("https://example.com/sample.mp3");
    });

    it("hearSample reverts for a nonexistent track", async function () {
      await expect(
        reg.connect(fan).hearSample(999)
      ).to.be.revertedWithCustomError(reg, "TrackNotFound");
    });
  });

  describe("canPlay + getPlaybackData (golden rule, no player NFT)", function () {
    let trackId, fileId;
    beforeEach(async function () {
      trackId = await createTrack(reg, artist);
      await reg.connect(fan).buyCopy(trackId); // auto-creates free profile
      fileId = 1n;
    });
    it("canPlay true for owner with profile, file minted here", async function () {
      expect(await reg.canPlay(fileId, fan.address)).to.equal(true);
    });
    it("getPlaybackData returns mediaURI only when allowed", async function () {
      const d = await reg.getPlaybackData(fileId, fan.address);
      expect(d.allowed).to.equal(true); expect(d.trackId).to.equal(trackId);
      expect(d.mediaURI).to.equal("https://example.com/master.mp3");
      const d2 = await reg.getPlaybackData(fileId, fan2.address);
      expect(d2.allowed).to.equal(false); expect(d2.mediaURI).to.equal("");
      expect(d2.description).to.equal("Range");
    });
    it("canPlay false for different wallet", async function () {
      expect(await reg.canPlay(fileId, fan2.address)).to.equal(false);
    });
    it("canPlay false until recipient profile exists, true after free register", async function () {
      await reg.connect(fan).transferFile(fileId, fan2.address);
      expect((await reg.profiles(fan2.address)).exists).to.equal(false);
      expect(await reg.canPlay(fileId, fan2.address)).to.equal(false);
      await reg.connect(fan2).registerProfile("", "");
      expect(await reg.canPlay(fileId, fan2.address)).to.equal(true);
    });
    it("canPlay false when frozen / paused", async function () {
      await reg.connect(owner).freezeFile(fileId);
      expect(await reg.canPlay(fileId, fan.address)).to.equal(false);
      await reg.connect(owner).unfreezeFile(fileId);
      await reg.connect(owner).pause();
      expect(await reg.canPlay(fileId, fan.address)).to.equal(false);
      await reg.connect(owner).unpause();
      expect(await reg.canPlay(fileId, fan.address)).to.equal(true);
    });
    it("canPlay false for nonexistent token and zero wallet (not created here)", async function () {
      expect(await reg.canPlay(999, fan.address)).to.equal(false);
      expect(await reg.canPlay(fileId, ethers.ZeroAddress)).to.equal(false);
    });
  });
});
