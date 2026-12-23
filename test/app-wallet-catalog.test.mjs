// App wallet/catalog simulation: node test/app-wallet-catalog.test.mjs
// Extracts the pure visibility/identity helpers from app/index.html and
// simulates a new wallet facing pinned sales + other artists' unpinned
// creations, plus static checks for EIP-6963/account switching UI.
import assert from "node:assert";
import fs from "node:fs";
import { ethers } from "ethers";

const html = fs.readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
let passed = 0;
const ok = (name, cond) => { assert(cond, name); passed++; console.log("ok -", name); };

// Extract helpers between markers in the app script.
const start = html.indexOf("const sameAddress =");
const end = html.indexOf("const usdcFmt =", start);
assert(start > 0 && end > start, "helpers extractable");
const helpers = new Function("ethers",
  html.slice(start, end) +
  "\nreturn { sameAddress, visibleMarketTracks, visibleStorefrontTracks, identityLabel };"
)(ethers);
const { visibleMarketTracks, visibleStorefrontTracks, identityLabel } = helpers;

const artist = "0x118Fc9f45223FF1D2a0D4631E141938b2160BB27"; // pay wallet (track 3 artist)
const operator = "0x12c1cb2e979DDcE21330B48bB11db8e62F417150";
const fresh = ethers.Wallet.createRandom().address;
const tracks = [
  { trackId: 1n, artist, exists: true, description: "Drill 1" },
  { trackId: 3n, artist, exists: true, description: "1st Edition Access Masterkey + Album" },
  { trackId: 4n, artist: operator, exists: true, description: "Operator creation" },
  { trackId: 5n, artist: fresh, exists: true, description: "Fresh wallet creation" },
  { trackId: 6n, artist, exists: false, description: "gone" },
];

// New wallet: marketplace creations = only its own; others' unpinned hidden.
ok("new wallet sees only own creations in marketplace",
  visibleMarketTracks(tracks, fresh).map((t) => t.trackId).join() === "5");
ok("artist wallet sees own creations incl. track 3",
  visibleMarketTracks(tracks, artist).map((t) => t.trackId).join() === "1,3");
ok("disconnected viewer sees no unpinned creations",
  visibleMarketTracks(tracks, null).length === 0);
ok("case-insensitive owner match",
  visibleMarketTracks(tracks, artist.toLowerCase()).length === 2);

// Storefront: creations owner-only; pinned listings are separate path.
ok("other artist storefront hides creations",
  visibleStorefrontTracks(tracks, artist, fresh).length === 0);
ok("own storefront shows creations",
  visibleStorefrontTracks(tracks, artist, artist).length === 2);
ok("operator storefront viewed by artist hides creations",
  visibleStorefrontTracks(tracks, operator, artist).length === 0);

// Artist identity: profile name never stands alone as every account.
ok("artist label carries profile name + full artist address",
  identityLabel("Mr.Redd", artist) === `Mr.Redd (${artist})`);
ok("no profile -> full address, never a borrowed name",
  identityLabel("", operator) === operator);
ok("different artists produce different labels",
  identityLabel("Mr.Redd", artist) !== identityLabel("", operator));

// Wallet/account selection wiring (static, exact app source).
for (const needle of [
  "eip6963:announceProvider", "eip6963:requestProvider",
  "wallet_requestPermissions", "eth_requestAccounts",
  "Choose wallet", "Choose account — full address",
  "Switch wallet", "Switch account",
  "provider.getSigner(account)",
  "Campaigns contract (smart contract, not a wallet)",
  "0x463F0d4129BF920C6841d1B9Ae924a9f02Ef9d63",
  "Your creations",
  "Other artists' unpinned creations are not listed",
  "Creations are owner-only",
]) ok("app contains: " + needle, html.includes(needle));

// Regressions that caused the report must stay gone.
ok("no short-only wallet box", !html.includes('$("walletBox").textContent = short(account)'));
ok("no all-tracks mint grid", !html.includes("Tracks open for minting"));
ok("no legacy window.ethereum account listener",
  !html.includes('window.ethereum.on("accountsChanged"'));
ok("artist label not short-only fallback",
  !html.includes("p.exists && p.name ? p.name : short(address)"));

console.log(`\n${passed} passed`);
