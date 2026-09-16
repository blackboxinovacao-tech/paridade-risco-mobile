import assert from "node:assert/strict";
import test from "node:test";

import { isPluggyFallbackDue } from "./fallback-policy";

test("skips a successful Pluggy item while it is inside the 8 minute window", () => {
  const now = new Date("2026-08-24T18:30:00.000Z");
  assert.equal(isPluggyFallbackDue({
    lastSyncAt: new Date("2026-08-24T18:23:00.000Z"),
    lastSyncStatus: "SUCCEEDED",
    now,
  }), false);
});

test("keeps the 8 minute cadence when the previous sync finished a few seconds after its trigger", () => {
  const now = new Date("2026-08-24T18:30:00.000Z");
  assert.equal(isPluggyFallbackDue({
    lastSyncAt: new Date("2026-08-24T18:22:06.000Z"),
    lastSyncStatus: "SUCCEEDED",
    now,
  }), true);
});

test("runs fallback for missing, failed or expired syncs", () => {
  const now = new Date("2026-08-24T18:30:00.000Z");
  assert.equal(isPluggyFallbackDue({ lastSyncAt: null, lastSyncStatus: null, now }), true);
  assert.equal(isPluggyFallbackDue({ lastSyncAt: new Date("2026-08-24T18:20:00.000Z"), lastSyncStatus: "FAILED", now }), true);
  assert.equal(isPluggyFallbackDue({ lastSyncAt: new Date("2026-08-24T18:21:00.000Z"), lastSyncStatus: "SUCCEEDED", now }), true);
});
