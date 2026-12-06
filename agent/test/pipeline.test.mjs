import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { MockProvider } from "../src/providers/mock.mjs";
import { createProvider } from "../src/providers/index.mjs";
import { runPipeline } from "../src/pipeline.mjs";
import { chooseFinalQuote, splitMilestones } from "../src/po.mjs";
import { hashBundle } from "../src/bundle.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const fixtures = path.join(here, "..", "fixtures");
const taxProfile = JSON.parse(fs.readFileSync(path.join(fixtures, "tax-profile.json"), "utf8"));
const input = fs.readFileSync(path.join(fixtures, "buyer-request.txt"), "utf8");
const quotes = JSON.parse(fs.readFileSync(path.join(fixtures, "quotes.json"), "utf8"));

const now = new Date("2026-12-07T12:00:00Z");

test("mock pipeline runs RFQ -> quotes -> landed cost -> negotiation -> PO", async () => {
  const provider = new MockProvider({ fixturesDir: fixtures });
  const result = await runPipeline({ input, provider, taxProfile, now });

  assert.equal(result.rfq.product.quantity, 500);
  assert.equal(result.quotes.length, 3);
  assert.deepEqual(
    result.ranked.map((row) => row.quote.quoteId),
    ["Q-NB-002", "Q-SZ-001", "Q-FS-003"],
  );

  assert.equal(result.negotiation.accepted, true);
  assert.equal(result.negotiation.originalQuoteId, "Q-NB-002");
  assert.equal(result.negotiation.finalQuoteId, "Q-NB-002-R1");

  const po = result.po;
  assert.equal(po.poNumber, "PONTE-PO-20261207-001");
  assert.equal(po.unitPriceUsd, 11.1);
  assert.equal(po.totalUsd, 5550);
  assert.equal(po.supplierBondUsd, 555);
  assert.deepEqual(po.milestones.map((m) => m.amountUsd), [1665, 3330, 555]);
  assert.equal(po.milestones.reduce((sum, m) => sum + m.amountUsd, 0), 5550);
  assert.equal(po.landedCost.landedUnitUsd, 23.94);
  assert.match(po.termsHash, /^0x[0-9a-f]{64}$/);
  assert.equal(po.termsUri, `ipfs://${po.termsHash.slice(2)}`);
  assert.equal(result.bundle.termsHash, po.termsHash);
  assert.equal(result.bundle.bundleHash, hashBundle(result.bundle));
  assert.equal(result.bundle.milestones.length, 3);
});

test("the same inputs produce the same terms hash", async () => {
  const provider = new MockProvider({ fixturesDir: fixtures });
  const a = await runPipeline({ input, provider, taxProfile, now, sequence: 7 });
  const b = await runPipeline({ input, provider, taxProfile, now, sequence: 7 });
  assert.equal(a.po.termsHash, b.po.termsHash);
  assert.equal(a.po.poNumber, "PONTE-PO-20261207-007");
});

test("negotiation is accepted only when the unit price drops", () => {
  const original = quotes[1];
  const improved = { ...original, quoteId: "Q-NB-002-R1", unitPriceUsd: 11.1 };
  const unchanged = { ...original, quoteId: "Q-NB-002-R0", unitPriceUsd: original.unitPriceUsd };
  const worse = { ...original, quoteId: "Q-NB-002-R2", unitPriceUsd: original.unitPriceUsd + 0.1 };

  assert.deepEqual(chooseFinalQuote(original, improved), { quote: improved, accepted: true });
  assert.deepEqual(chooseFinalQuote(original, unchanged), { quote: original, accepted: false });
  assert.deepEqual(chooseFinalQuote(original, worse), { quote: original, accepted: false });
});

test("splitMilestones keeps the total and absorbs cents in the last milestone", () => {
  assert.deepEqual(splitMilestones(5550), [1665, 3330, 555]);
  const odd = splitMilestones(100.01);
  assert.deepEqual(odd, [30, 60, 10.01]);
  assert.equal(odd.reduce((sum, amount) => sum + amount, 0), 100.01);
});

test("live mode without credentials fails instead of falling back to mock", async () => {
  assert.throws(() => createProvider({ mode: "live", env: {} }), /LLM_BASE_URL/);
});

test("provider errors propagate out of the pipeline", async () => {
  const failing = {
    mode: "live",
    async parseRfq() {
      throw new Error("upstream 503");
    },
  };
  await assert.rejects(
    () => runPipeline({ input, provider: failing, taxProfile, now }),
    /upstream 503/,
  );
});
