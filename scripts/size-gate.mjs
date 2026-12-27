// Ruling 38: every V2 contract runtime must fit EIP-170 (24,576B)
// with margin; fail CI otherwise. Reads Foundry artifacts.
import { readFileSync, readdirSync, existsSync } from "node:fs";
const LIMIT = 24576, MIN_MARGIN = 0;
const targets = ["BoltedAudioValueRegistryV2","BoltedCommissionCampaignsV2","BavStorageLedger","BavProfileIdentity","QuoteLib","ValidationLib","BavMoveLib","BavCoreLib","BavTradeLib"];
let fail = false;
for (const name of targets) {
  let found = null;
  for (const dir of ["out-foundry","out"]) {
    if (!existsSync(dir)) continue;
    for (const sub of readdirSync(dir)) {
      const f = `${dir}/${sub}/${name}.json`;
      if (existsSync(f)) found = f;
    }
  }
  if (!found) { console.log(`${name}: artifact missing (run forge build)`); fail = true; continue; }
  const art = JSON.parse(readFileSync(found,"utf8"));
  const hex = art.deployedBytecode?.object || art.deployedBytecode || "";
  const bytes = (hex.replace(/^0x/,"").length)/2;
  const margin = LIMIT - bytes;
  console.log(`${name}: ${bytes}B runtime, margin ${margin}B`);
  if (margin <= MIN_MARGIN) { console.log(`SIZE GATE FAIL: ${name}`); fail = true; }
}
process.exit(fail ? 1 : 0);
