import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const app = readFileSync(new URL("../app/index.html", import.meta.url), "utf8");
test("pending-sync marker is restored on load and on account activation", () => {
  assert.match(app, /function restorePendingSync\(\)/, "restorePendingSync defined");
  // On load (script end) and once the account is known (activateAccount),
  // so a marker stored under bav-pending-sync:<account> survives reload.
  const calls = app.match(/restorePendingSync\(\); renderKeyFileCollection\(\);/g) || [];
  assert.ok(calls.length >= 2, "restorePendingSync called on load + activate, got " + calls.length);
  assert.match(app, /bav-pending-sync:/, "per-account pending-sync key");
});
test("V2 account flow present, REGISTRY_V2 not flipped live", () => {
  assert.match(app, /const REGISTRY_V2 = false;/);
  assert.match(app, /"function createAccount\(\)"/);
  assert.match(app, /AccountRequired/);
  assert.match(app, /0x118Fc9f45223FF1D2a0D4631E141938b2160BB27/, "CREATOR pinned");
});
