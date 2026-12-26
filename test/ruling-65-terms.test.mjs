// Ruling 65A: terms published — uploader liable, no takedown, buyer
// play/resale license, artist tax, fiat escrow refund, crypto final.
import assert from "node:assert";
import fs from "node:fs";

let passed = 0;
const ok = (n, c) => { assert(c, n); passed++; console.log("ok -", n); };
const terms = fs.readFileSync(new URL("../docs/TERMS.md", import.meta.url), "utf8");
const app = fs.readFileSync(new URL("../app/index.html", import.meta.url), "utf8");

ok("65A uploader liable + indemnity",
  terms.includes("The uploader, not Bolted, is liable") &&
  terms.includes("indemnifies Bolted"));
ok("65A no admin takedown, disputes vs uploader",
  terms.includes("no admin takedown lever") &&
  terms.includes("between the\n  claimant and the uploader") &&
  terms.includes("cannot be undone"));
ok("65A buyer license play + resale, no download/copyright",
  terms.includes("stream/play the work inside Bolted") &&
  terms.includes("resell, gift, or otherwise transfer") &&
  terms.includes("does **not** include downloading") &&
  terms.includes("does not transfer any copyright"));
ok("65A tax is artist's, no crypto withholding",
  terms.includes("responsible for reporting and paying") &&
  terms.includes("does\n  not withhold tax on crypto sales"));
ok("65A crypto final, fiat escrow chargeback refund",
  terms.includes("settle instantly and are final") &&
  terms.includes("refunds the buyer from escrow, never from the artist after release"));
ok("65A app HowTo 15 mirrors terms",
  app.includes("15. Terms — read before you register or buy") &&
  app.includes("Uploader liable") && app.includes("Tax is the artist's") &&
  app.includes("docs/TERMS.md"));
ok("65A terms never promise takedown/refund of crypto",
  !/Bolted will remove|we will take down|crypto refund/i.test(terms));

console.log(`ruling-65-terms: ${passed} passed`);
