import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  computeLandedCost,
  rankQuotes,
  DEFAULT_TAX_PROFILE,
} from "../src/landedCost.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const fixtures = path.join(here, "..", "fixtures");
const quotes = JSON.parse(fs.readFileSync(path.join(fixtures, "quotes.json"), "utf8"));
const profile = JSON.parse(fs.readFileSync(path.join(fixtures, "tax-profile.json"), "utf8"));

test("landed cost matches the Ningbo fixture", () => {
  const quote = quotes.find((q) => q.quoteId === "Q-NB-002");
  const cost = computeLandedCost(quote, profile);

  assert.equal(cost.fobUsd, 5725);
  assert.equal(cost.originChargesUsd, 180);
  assert.equal(cost.freightUsd, 1720);
  assert.equal(cost.insuranceUsd, 88);
  assert.equal(cost.cifUsd, 7713);
  assert.equal(cost.totalBrl, 66303.91);
  assert.equal(cost.totalUsd, 12233.19);
  assert.equal(cost.landedUnitUsd, 24.47);
  assert.equal(cost.landedUnitBrl, 132.61);
  assert.equal(cost.effectiveTaxRate, 0.5145);
});

test("ICMS is grossed up, not a flat 18% of CIF", () => {
  const quote = quotes.find((q) => q.quoteId === "Q-NB-002");
  const cost = computeLandedCost(quote, profile);
  assert.ok(cost.icmsBrl > cost.cifBrl * profile.icmsRate);
  assert.ok(cost.icmsBrl < cost.cifBrl * 0.3);
});

test("missing insurance falls back to the profile rate", () => {
  const quote = {
    ...quotes.find((q) => q.quoteId === "Q-SZ-001"),
    quoteId: "Q-NO-INS",
    insuranceUsd: 0,
  };
  const cost = computeLandedCost(quote, profile);
  const expected = (quote.unitPriceUsd * quote.quantity + quote.freightUsd) * profile.insuranceRate;
  assert.equal(cost.insuranceUsd, Math.round(expected * 100) / 100);
});

test("rankQuotes puts the lowest landed unit cost first", () => {
  const ranked = rankQuotes(quotes, profile);
  assert.deepEqual(
    ranked.map((row) => row.quote.quoteId),
    ["Q-NB-002", "Q-SZ-001", "Q-FS-003"],
  );
  assert.deepEqual(ranked.map((row) => row.rank), [1, 2, 3]);
  assert.ok(ranked[0].landedCost.landedUnitUsd < ranked[1].landedCost.landedUnitUsd);
});

test("invalid tax profile is rejected", () => {
  assert.throws(
    () => computeLandedCost(quotes[0], { ...profile, icmsRate: 1 }),
    /icmsRate/,
  );
  assert.throws(
    () => computeLandedCost(quotes[0], { ...profile, fxUsdBrl: 0 }),
    /fxUsdBrl/,
  );
});

test("DEFAULT_TAX_PROFILE stays aligned with the fixture", () => {
  assert.deepEqual(DEFAULT_TAX_PROFILE, profile);
});
