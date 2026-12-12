const { expect } = require("chai");
const { ethers, network } = require("hardhat");

// WOTS content-unlock tests (docs/wots-content-unlock.md).
// Each NFT carries its OWN independent WOTS pattern, anchored on-chain
// per tokenId (tokenWotsPkHash) — not an app-invented credential. The
// pattern is derived deterministically from the owner's content seed +
// tokenId + trackId + registry + chain; the .bolt key file merely
// prints/reads the signature line for that pattern.
// Parameters match the Stork vault discipline: w = 16, Keccak-256,
// LEN1 = 64 nibbles, LEN2 = 3 checksum nibbles, NUM_CHAINS = 67,
// signature = 67 x 32 bytes = 2,144 bytes. Content keys are a separate
// key chain from any vault spend keys; this file is the reference
// implementation the app mirrors.

const USDC_ADDR = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359";
const NUM_CHAINS = 67;
const MAX_TOTAL = 100_000_000_000n; // generous maxTotal guard for legacy-path tests
const DUMMY_PK = ethers.keccak256(ethers.toUtf8Bytes("dummy-pattern"));
const dummyHashes = (n) => Array.from({ length: n }, (_, i) =>
  ethers.keccak256(ethers.solidityPacked(["string", "uint256"], ["dummy-pattern", i])));

function chainStep(x, steps) {
  let v = x;
  for (let i = 0; i < steps; i++) v = ethers.keccak256(v);
  return v;
}
function nibbles(digestHex) {
  const b = ethers.getBytes(digestHex);
  const d = [];
  for (const byte of b) { d.push(byte >> 4, byte & 0x0f); }
  let checksum = 0;
  for (const n of d) checksum += 15 - n;
  d.push((checksum >> 8) & 0x0f, (checksum >> 4) & 0x0f, checksum & 0x0f);
  return d; // 67 nibbles
}
// Per-token pattern derivation: one independent WOTS keypair per NFT.
function tokenSeed(seedHex, registry, tokenId, trackId) {
  return ethers.keccak256(
    ethers.solidityPacked(
      ["string", "bytes32", "address", "uint256", "uint256", "uint256"],
      ["BAV-WOTS-TOKEN-SK", seedHex, registry, tokenId, trackId, 137]));
}
function secretChain(tSeed, chain) {
  return ethers.keccak256(
    ethers.solidityPacked(["string", "bytes32", "uint256"],
      ["BAV-WOTS-TOKEN-CHAIN", tSeed, chain]));
}
function tokenPkHash(seedHex, registry, tokenId, trackId) {
  const tSeed = tokenSeed(seedHex, registry, tokenId, trackId);
  const pk = [];
  for (let j = 0; j < NUM_CHAINS; j++)
    pk.push(chainStep(secretChain(tSeed, j), 15));
  return ethers.keccak256(ethers.concat(pk));
}
function tokenSign(seedHex, registry, tokenId, trackId, challengeHex) {
  const tSeed = tokenSeed(seedHex, registry, tokenId, trackId);
  const d = nibbles(challengeHex);
  const sig = [];
  for (let j = 0; j < NUM_CHAINS; j++)
    sig.push(chainStep(secretChain(tSeed, j), d[j]));
  return ethers.concat(sig); // 2,144 bytes
}
function wotsVerifyPkHash(signatureHex, challengeHex) {
  const sig = ethers.getBytes(signatureHex);
  if (sig.length !== NUM_CHAINS * 32) return null;
  const d = nibbles(challengeHex);
  const pk = [];
  for (let j = 0; j < NUM_CHAINS; j++)
    pk.push(chainStep(ethers.hexlify(sig.slice(j * 32, j * 32 + 32)), 15 - d[j]));
  return ethers.keccak256(ethers.concat(pk));
}
function unlockChallenge(registry, wallet, tokenId, trackId) {
  return ethers.keccak256(
    ethers.solidityPacked(
      ["string", "address", "address", "uint256", "uint256", "uint256"],
      ["BAV-UNLOCK-v1", registry, wallet, tokenId, trackId, 137]));
}

async function setup() {
  const [owner, artist, fan, treasury, other] = await ethers.getSigners();
  const MockArtifact = require("../artifacts/contracts/MockUSDC.sol/MockUSDC.json");
  await network.provider.send("hardhat_setCode", [USDC_ADDR, MockArtifact.deployedBytecode]);
  const usdc = await ethers.getContractAt("MockUSDC", USDC_ADDR);
  const Registry = await ethers.getContractFactory("BoltedAudioValueRegistry");
  const reg = await Registry.deploy(treasury.address);
  const big = 100_000_000_000n;
  for (const a of [owner, artist, fan, other]) {
    await usdc.mint(a.address, big);
    await usdc.connect(a).approve(await reg.getAddress(), big);
  }
  await reg.connect(artist).createTrack(0,
    ethers.keccak256(ethers.toUtf8Bytes("master")), "Range",
    "", "https://example.com/sample.mp3", "https://example.com/master.boltenc", 250_000n);
  return { owner, artist, fan, treasury, other, usdc, reg };
}

describe("WOTS per-token pattern — derivation + on-chain anchor", function () {
  let owner, artist, fan, treasury, other, usdc, reg, regAddr;
  const seed = ethers.keccak256(ethers.toUtf8Bytes("test-content-seed"));
  const seed2 = ethers.keccak256(ethers.toUtf8Bytes("other-content-seed"));

  beforeEach(async function () {
    ({ owner, artist, fan, treasury, other, usdc, reg } = await setup());
    regAddr = await reg.getAddress();
  });

  it("each NFT derives its own independent pattern (token/track/seed all matter)", async function () {
    const p1 = tokenPkHash(seed, regAddr, 1, 1);
    expect(tokenPkHash(seed, regAddr, 2, 1)).to.not.equal(p1); // different token
    expect(tokenPkHash(seed, regAddr, 1, 2)).to.not.equal(p1); // different track
    expect(tokenPkHash(seed2, regAddr, 1, 1)).to.not.equal(p1); // different owner seed
    expect(tokenPkHash(seed, regAddr, 1, 1)).to.equal(p1); // deterministic reprint
  });

  it("token pattern signs a 2,144-byte signature verifying to its pkHash only", async function () {
    const challenge = unlockChallenge(regAddr, fan.address, 1, 1);
    const sig = tokenSign(seed, regAddr, 1, 1, challenge);
    expect(ethers.getBytes(sig).length).to.equal(2144);
    expect(wotsVerifyPkHash(sig, challenge)).to.equal(tokenPkHash(seed, regAddr, 1, 1));
    // Not valid for another token, another wallet, or another owner's pattern.
    expect(wotsVerifyPkHash(sig, unlockChallenge(regAddr, fan.address, 2, 1)))
      .to.not.equal(tokenPkHash(seed, regAddr, 1, 1));
    expect(wotsVerifyPkHash(sig, unlockChallenge(regAddr, other.address, 1, 1)))
      .to.not.equal(tokenPkHash(seed, regAddr, 1, 1));
    expect(wotsVerifyPkHash(sig, challenge)).to.not.equal(tokenPkHash(seed2, regAddr, 1, 1));
  });

  it("buyCopy with pkHash anchors the NFT's own pattern at mint", async function () {
    const pkHash = tokenPkHash(seed, regAddr, 1, 1); // nextTokenId = 1
    await expect(reg.connect(fan).buyCopy(1, pkHash, await reg.nextTokenId()))
      .to.emit(reg, "TokenWotsAnchored").withArgs(1, fan.address, pkHash);
    expect(await reg.tokenWotsPkHash(1)).to.equal(pkHash);
    expect(await reg.tokenWotsPkHash(1)).to.equal(pkHash);
    expect(await reg.ownerOf(1)).to.equal(fan.address);
    // The printed line verifies against the anchored pattern.
    const sig = tokenSign(seed, regAddr, 1, 1, unlockChallenge(regAddr, fan.address, 1, 1));
    expect(wotsVerifyPkHash(sig, unlockChallenge(regAddr, fan.address, 1, 1)))
      .to.equal(await reg.tokenWotsPkHash(1));
  });

  it("buyCopy with zero pkHash reverts; unanchored form is gone", async function () {
    await expect(reg.connect(fan).buyCopy(1, ethers.ZeroHash, await reg.nextTokenId()))
      .to.be.revertedWithCustomError(reg, "ZeroWotsPkHash");
    expect(reg.interface.hasFunction("buyCopy(uint256)")).to.equal(false);
    expect(reg.interface.hasFunction("buyBatch(uint256,uint256)")).to.equal(false);
  });

  it("buyBatch with pkHashes anchors every copy's own pattern at mint", async function () {
    const pkHashes = [];
    for (let tokenId = 1; tokenId <= 10; tokenId++)
      pkHashes.push(tokenPkHash(seed, regAddr, tokenId, 1));
    await reg.connect(fan).buyBatch(1, 10, pkHashes, 1n);
    for (let tokenId = 1; tokenId <= 10; tokenId++)
      expect(await reg.tokenWotsPkHash(tokenId)).to.equal(pkHashes[tokenId - 1]);
    // All ten patterns are independent.
    expect(new Set(pkHashes).size).to.equal(10);
  });

  it("buyBatch pkHashes length must match quantity; zero entries revert", async function () {
    await expect(reg.connect(fan).buyBatch(1, 10, [tokenPkHash(seed, regAddr, 1, 1)], 1n))
      .to.be.revertedWithCustomError(reg, "WotsArrayMismatch");
    const withZero = Array(10).fill(tokenPkHash(seed, regAddr, 1, 1));
    withZero[3] = ethers.ZeroHash;
    await expect(reg.connect(fan).buyBatch(1, 10, withZero, 1n))
      .to.be.revertedWithCustomError(reg, "ZeroWotsPkHash");
  });

  it("anchorTokenWots: only current owner, nonzero, real file; auto-creates profile", async function () {
    await reg.connect(fan).buyCopy(1, DUMMY_PK, await reg.nextTokenId()); // placeholder pattern, re-anchored below
    const pkHash = tokenPkHash(seed, regAddr, 1, 1);
    await expect(reg.connect(other).anchorTokenWots(1, pkHash))
      .to.be.revertedWithCustomError(reg, "NotTokenOwner");
    await expect(reg.connect(fan).anchorTokenWots(1, ethers.ZeroHash))
      .to.be.revertedWithCustomError(reg, "ZeroWotsPkHash");
    await expect(reg.connect(fan).anchorTokenWots(999, pkHash))
      .to.be.revertedWithCustomError(reg, "NotFile");
    await expect(reg.connect(fan).anchorTokenWots(1, pkHash))
      .to.emit(reg, "TokenWotsAnchored").withArgs(1, fan.address, pkHash);
    expect(await reg.tokenWotsPkHash(1)).to.equal(pkHash);
  });

  it("anchorTokenWotsBatch anchors many; mismatched arrays revert", async function () {
    await reg.connect(fan).buyBatch(1, 10, dummyHashes(10), 1n); // placeholder patterns
    const ids = [], hashes = [];
    for (let tokenId = 1; tokenId <= 10; tokenId++) {
      ids.push(tokenId);
      hashes.push(tokenPkHash(seed, regAddr, tokenId, 1));
    }
    await expect(reg.connect(fan).anchorTokenWotsBatch(ids, hashes.slice(1)))
      .to.be.revertedWithCustomError(reg, "WotsArrayMismatch");
    await reg.connect(fan).anchorTokenWotsBatch(ids, hashes);
    for (let tokenId = 1; tokenId <= 10; tokenId++)
      expect(await reg.tokenWotsPkHash(tokenId)).to.equal(hashes[tokenId - 1]);
  });

  it("transfer clears the pattern: seller's line no longer matches the chain", async function () {
    const pkHash = tokenPkHash(seed, regAddr, 1, 1);
    await reg.connect(fan).buyCopy(1, pkHash, await reg.nextTokenId());
    await expect(reg.connect(fan).transferFile(1, other.address))
      .to.emit(reg, "TokenWotsCleared").withArgs(1, fan.address, other.address);
    expect(await reg.tokenWotsPkHash(1)).to.equal(ethers.ZeroHash);
    expect(await reg.canPlay(1, fan.address)).to.equal(false);
    // New owner anchors THEIR pattern for the same token; seller's old
    // signature verifies to the seller pattern, not the anchored one.
    const otherPkHash = tokenPkHash(seed2, regAddr, 1, 1);
    await reg.connect(other).anchorTokenWots(1, otherPkHash);
    const sellerSig = tokenSign(seed, regAddr, 1, 1, unlockChallenge(regAddr, fan.address, 1, 1));
    expect(wotsVerifyPkHash(sellerSig, unlockChallenge(regAddr, fan.address, 1, 1)))
      .to.not.equal(await reg.tokenWotsPkHash(1));
    const otherSig = tokenSign(seed2, regAddr, 1, 1, unlockChallenge(regAddr, other.address, 1, 1));
    expect(wotsVerifyPkHash(otherSig, unlockChallenge(regAddr, other.address, 1, 1)))
      .to.equal(await reg.tokenWotsPkHash(1));
  });

  it("buyPinned clears seller pattern; buyer re-anchors their own", async function () {
    const pkHash = tokenPkHash(seed, regAddr, 1, 1);
    await reg.connect(fan).buyCopy(1, pkHash, await reg.nextTokenId());
    await reg.connect(fan).pinForSale(1, 500_000n);
    await expect(reg.connect(other).buyPinned(1, MAX_TOTAL))
      .to.emit(reg, "TokenWotsCleared").withArgs(1, fan.address, other.address);
    expect(await reg.tokenWotsPkHash(1)).to.equal(ethers.ZeroHash);
    await reg.connect(other).anchorTokenWots(1, tokenPkHash(seed2, regAddr, 1, 1));
    expect(await reg.tokenWotsPkHash(1)).to.equal(tokenPkHash(seed2, regAddr, 1, 1));
    expect(await reg.canPlay(1, other.address)).to.equal(true);
  });

  it("batch transfer clears every moved token's pattern", async function () {
    const pkHashes = [];
    for (let tokenId = 1; tokenId <= 10; tokenId++)
      pkHashes.push(tokenPkHash(seed, regAddr, tokenId, 1));
    await reg.connect(fan).buyBatch(1, 10, pkHashes, 1n);
    await reg.connect(fan).transferBatch([1, 2, 3], other.address);
    for (const tokenId of [1, 2, 3])
      expect(await reg.tokenWotsPkHash(tokenId)).to.equal(ethers.ZeroHash);
    expect(await reg.tokenWotsPkHash(4)).to.equal(pkHashes[3]); // untouched
  });

  it("re-anchor with a fresh seed rotates the pattern (compromise recovery)", async function () {
    await reg.connect(fan).buyCopy(1, tokenPkHash(seed, regAddr, 1, 1), await reg.nextTokenId());
    const fresh = tokenPkHash(seed2, regAddr, 1, 1);
    await reg.connect(fan).anchorTokenWots(1, fresh);
    expect(await reg.tokenWotsPkHash(1)).to.equal(fresh);
  });

  it("anchoring reverts while paused", async function () {
    await reg.connect(fan).buyCopy(1, DUMMY_PK, await reg.nextTokenId());
    await reg.connect(owner).pause();
    await expect(reg.connect(fan).anchorTokenWots(1, tokenPkHash(seed, regAddr, 1, 1)))
      .to.be.revertedWithCustomError(reg, "EnforcedPause");
  });
});
