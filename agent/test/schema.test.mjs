import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  SchemaError,
  validatePo,
  validateQuotes,
  validateRfq,
} from "../src/schema.mjs";
import { buildPurchaseOrder } from "../src/po.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const fixtures = path.join(here, "..", "fixtures");
const rfq = JSON.parse(fs.readFileSync(path.join(fixtures, "rfq.json"), "utf8"));
const quotes = JSON.parse(fs.readFileSync(path.join(fixtures, "quotes.json"), "utf8"));
const po = buildPurchaseOrder({
  rfq,
  quote: quotes.find((q) => q.quoteId === "Q-NB-002"),
  now: new Date("2026-12-07T12:00:00Z"),
});

test("fixtures pass their schemas", () => {
  assert.equal(validateRfq(rfq).rfqId, rfq.rfqId);
  assert.equal(validateQuotes(quotes, rfq).length, 3);
  assert.equal(validatePo(po).poNumber, po.poNumber);
});

test("RFQ rejects zero quantity and missing NCM", () => {
  assert.throws(
    () => validateRfq({ ...rfq, product: { ...rfq.product, quantity: 0 } }),
    SchemaError,
  );
  assert.throws(
    () => validateRfq({ ...rfq, product: { ...rfq.product, ncm: "" } }),
    SchemaError,
  );
});

test("quotes require exactly three unique suppliers", () => {
  assert.throws(() => validateQuotes(quotes.slice(0, 2), rfq), /exactly 3|at least 3/);
  const duplicate = [quotes[0], { ...quotes[1], quoteId: quotes[0].quoteId }, quotes[2]];
  assert.throws(() => validateQuotes(duplicate, rfq), /duplicate quoteId/);
  const highMoq = [quotes[0], { ...quotes[1], moq: 501 }, quotes[2]];
  assert.throws(() => validateQuotes(highMoq, rfq), /MOQ/);
});

test("quote rejects negative price", () => {
  assert.throws(
    () => validateQuotes([{ ...quotes[0], unitPriceUsd: -1 }, quotes[1], quotes[2]], rfq),
    /unitPriceUsd/,
  );
});

test("PO rejects a broken milestone split", () => {
  const broken = structuredClone(po);
  broken.milestones[0].bps = 2000;
  assert.throws(() => validatePo(broken), /bps sum/);

  const wrongAmount = structuredClone(po);
  wrongAmount.milestones[2].amountUsd += 1;
  assert.throws(() => validatePo(wrongAmount), /amount sum/);
});
