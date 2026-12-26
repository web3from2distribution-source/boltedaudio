import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const app = readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
test("collection tab lists owned articles and artist creations", () => {
  assert.match(app, /data-tab="collection">Collection</);
  assert.match(app, /id="tab-collection"/);
  assert.match(app, /Collection — articles you own/);
  assert.match(app, /async function loadCollection\(\)/);
  assert.match(app, /tokenOfOwnerByIndex\(account, i\)/);
  assert.match(app, /collectionCreations/);
});
test("store only pinned for sale; unpinned preview only, no retail mint", () => {
  assert.match(app, /Preview only — unpinned creations/);
  assert.match(app, /only pinned copies are for sale/);
  assert.match(app, /trackCard\(track, true\)/);
  assert.match(app, /Preview only — not pinned for sale/);
  assert.match(app, /Retail mint is closed/);
  assert.match(app, /no mint unless pinned/);
});
test("artist bulk limitation noted; no retail bulk charge", () => {
  assert.match(app, /app batch cap 100/);
  assert.match(app, /artist bulk limitation is noted/);
  assert.match(app, /no bulk charge beyond the per-copy/);
});
