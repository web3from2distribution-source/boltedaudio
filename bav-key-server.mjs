// BAV key server. Node 18+.  npm i ethers
// RPC_URL=... BAV_ADDRESS=0x... PINATA_JWT=... PINATA_GATEWAY=https://yourname.mypinata.cloud node bav-key-server.mjs
// ONE upload per track goes to Pinata (IPFS); its CID is recorded on-chain. Any number of NFT copies point at it.
// The chain decides everything: a file is found ONLY by the on-chain contentHash of the token's track.
import http from "node:http";
import fs from "node:fs";
import { ethers } from "ethers";

const { RPC_URL, BAV_ADDRESS, PINATA_JWT, PINATA_GATEWAY = "https://gateway.pinata.cloud", PORT = 8787, DATA = "./bav-data" } = process.env;
if (!RPC_URL || !BAV_ADDRESS || !PINATA_JWT) throw new Error("Set RPC_URL, BAV_ADDRESS and PINATA_JWT");
const bav = new ethers.Contract(BAV_ADDRESS, [
  "function getPlaybackData(uint256,address) view returns (uint256 trackId,uint8 mediaType,bytes32 contentHash,string cid,address artist)",
  "function tracks(uint256) view returns (address artist,uint8 mediaType,bytes32 contentHash,string cid,string description,uint256 price,bool exists)",
  "event SampleHeard(uint256 indexed trackId,address indexed listener,address indexed artist)"
], new ethers.JsonRpcProvider(RPC_URL));
for (const d of ["keys", "samples"]) fs.mkdirSync(`${DATA}/${d}`, { recursive: true });

// Pin the ENCRYPTED file to public IPFS. Useless without the key, so public is fine. (Pinata simple uploads: 100 MB max.)
async function pin(cipher, hash) {
  const f = new FormData();
  f.append("network", "public");
  f.append("name", `bav-${hash}.bolt`);
  f.append("keyvalues", JSON.stringify({ bav_hash: hash })); // lets you recover hash -> CID from Pinata if local data is lost
  f.append("file", new Blob([cipher]), `${hash}.bolt`);
  const r = await fetch("https://uploads.pinata.cloud/v3/files", { method: "POST", headers: { Authorization: `Bearer ${PINATA_JWT}` }, body: f });
  if (!r.ok) throw new Error("Pinata upload failed: " + await r.text());
  return (await r.json()).data.cid;
}

const MIME = ["audio/mpeg", "video/mp4", "audio/wav"];
const seen = new Set(); // nonces and sample payments already used (use Redis if you run more than one server)

// message = "BAV|action|id|timestampMs|nonce", signed by the wallet. Must be fresh and single-use.
function verify(b, action, id) {
  const [tag, act, mid, ts, nonce] = String(b.message).split("|");
  if (tag !== "BAV" || act !== action || mid !== String(id) || !nonce) throw new Error("bad message");
  if (Math.abs(Date.now() - Number(ts)) > 60_000) throw new Error("stale request");
  if (seen.has(nonce)) throw new Error("replayed request");
  if (ethers.verifyMessage(b.message, b.signature).toLowerCase() !== String(b.wallet).toLowerCase()) throw new Error("bad signature");
  seen.add(nonce);
}

const routes = {
  async play(b) {
    verify(b, "play", b.tokenId);
    const d = await bav.getPlaybackData(b.tokenId, b.wallet); // reverts unless canPlay
    const key = fs.readFileSync(`${DATA}/keys/${d.contentHash}.key`, "utf8");
    if (!d.cid) throw new Error("content not uploaded yet");
    return { json: { key, url: `${PINATA_GATEWAY.replace(/\/$/, "")}/ipfs/${d.cid}` } }; // file chosen by the chain, not the caller
  },
  async sample(b) {
    verify(b, "sample", b.trackId);
    const t = await bav.tracks(b.trackId);
    if (!t.exists) throw new Error("no such track");
    const head = await bav.runner.provider.getBlockNumber();
    const evs = await bav.queryFilter(bav.filters.SampleHeard(b.trackId, b.wallet), head - 600); // ~last 20 min
    const ev = evs.find(e => !seen.has(e.transactionHash));
    if (!ev) throw new Error("no unused sample payment found");
    seen.add(ev.transactionHash); // one payment, one listen
    return { raw: fs.readFileSync(`${DATA}/samples/${t.contentHash}.clip`), type: MIME[t.mediaType] };
  },
  async upload(b) {
    verify(b, "upload", b.trackId);
    const t = await bav.tracks(b.trackId);
    if (!t.exists || t.artist.toLowerCase() !== b.wallet.toLowerCase()) throw new Error("not this track's artist");
    const cipher = Buffer.from(b.ciphertext, "base64");
    if (cipher.length > 100e6) throw new Error("file is over 100 MB (Pinata simple-upload limit)");
    if ("0x" + ethers.sha256(cipher).slice(2) !== t.contentHash) throw new Error("file does not match on-chain contentHash");
    if (t.cid) throw new Error("content already uploaded for this track");
    const cid = await pin(cipher, t.contentHash); // the ONE upload for this track
    fs.writeFileSync(`${DATA}/keys/${t.contentHash}.key`, b.key);
    if (b.sample) fs.writeFileSync(`${DATA}/samples/${t.contentHash}.clip`, Buffer.from(b.sample, "base64"));
    return { json: { cid } }; // the artist records this on-chain with setContentCid
  }
};

http.createServer(async (req, res) => {
  const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "Content-Type" };
  const end = (code, body, type = "text/plain") => { res.writeHead(code, { ...cors, "Content-Type": type }); res.end(body); };
  try {
    if (req.method === "OPTIONS") return end(204, "");
    const name = req.url.slice(1);
    if (req.method !== "POST" || !routes[name]) return end(404, "not found");
    let size = 0; const chunks = [];
    for await (const c of req) { if ((size += c.length) > 300e6) return end(413, "too large"); chunks.push(c); }
    const out = await routes[name](JSON.parse(Buffer.concat(chunks)));
    out.json ? end(200, JSON.stringify(out.json), "application/json") : end(200, out.raw, out.type);
  } catch (e) { end(400, e.reason || e.message); }
}).listen(PORT, () => console.log("BAV key server on :" + PORT));
