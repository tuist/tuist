import assert from "node:assert/strict";
import test from "node:test";
import { estimate } from "./compute-pricing.js";

// Rates from the sandboxes guide: Linux 2 vCPU guaranteed / 8 GiB is $0.144
// an hour, macOS is $3 an hour ($0.05 a minute); the free minutes are worth
// $6 on Linux and $5 on macOS.
test("free minutes are credited by value and never past the compute", () => {
  assert.equal(estimate({ hourly: 0.144, hours: 100, freeValue: 6 }).total.toFixed(2), "8.40");
  assert.deepEqual(estimate({ hourly: 3, hours: 1, freeValue: 5 }), { compute: 3, credit: 3, total: 0 });
  assert.equal(estimate({ hourly: 3, hours: 10, freeValue: 5 }).total, 25);
});
