import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { MockProvider } from "../src/providers/mock.mjs";
import { runPipeline } from "../src/pipeline.mjs";
import { normalizeNcm, selectNcmCandidate } from "../src/ncm.mjs";
import { validateNcmRecommendation } from "../src/schema.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const fixtures = path.join(here, "..", "fixtures");
const taxProfile = JSON.parse(fs.readFileSync(path.join(fixtures, "tax-profile.json"), "utf8"));
const input = fs.readFileSync(path.join(fixtures, "buyer-request.txt"), "utf8");
const now = new Date("2026-12-07T12:00:00Z");

function noNcmProvider() {
  return new MockProvider({ fixturesDir: fixtures, rfqFixture: "rfq-no-ncm.json" });
}

test("normalizeNcm accepts dotted and bare eight-digit codes", () => {
  assert.equal(normalizeNcm("9405.11.00"), "9405.11.00");
  assert.equal(normalizeNcm("94051100"), "9405.11.00");
  assert.equal(normalizeNcm("NOT_INFORMED"), null);
  assert.equal(normalizeNcm("9405.11"), null);
  assert.equal(normalizeNcm("00000000"), null);
  assert.equal(normalizeNcm("0000.00.00"), null);
});

test("NCM recommendations are capped at three with unique codes", () => {
  const recommendation = JSON.parse(fs.readFileSync(path.join(fixtures, "ncm-recommendations.json"), "utf8"));
  assert.equal(validateNcmRecommendation(recommendation).candidates.length, 3);

  const duplicate = structuredClone(recommendation);
  duplicate.candidates[1].code = duplicate.candidates[0].code;
  assert.throws(() => validateNcmRecommendation(duplicate), /duplicate NCM/);

  const tooMany = structuredClone(recommendation);
  tooMany.candidates.push({ ...tooMany.candidates[0], code: "9405.99.00" });
  assert.throws(() => validateNcmRecommendation(tooMany), /at most 3/);
});

test("missing NCM stops before quotes and landed cost", async () => {
  const result = await runPipeline({
    input,
    provider: noNcmProvider(),
    taxProfile,
    now,
  });
  assert.equal(result.status, "AWAITING_NCM_CONFIRMATION");
  assert.equal(result.ncmRecommendation.candidates.length, 3);
  assert.equal(result.quotes, undefined);
  assert.equal(result.po, undefined);
  assert.match(result.ncmRecommendation.candidates[0].rationale, /LED|panel/i);
});

test("human-confirmed candidate continues to PO and carries the audit trail", async () => {
  const awaiting = await runPipeline({
    input,
    provider: noNcmProvider(),
    taxProfile,
    now,
  });
  const result = await runPipeline({
    input,
    provider: noNcmProvider(),
    taxProfile,
    now,
    confirmedNcm: "9405.11.00",
    ncmRecommendation: awaiting.ncmRecommendation,
  });

  assert.equal(result.status, "COMPLETE");
  assert.equal(result.rfq.product.ncm, "9405.11.00");
  assert.equal(result.ncmConfirmation.code, "9405.11.00");
  assert.equal(result.ncmConfirmation.confirmedBy, "human");
  assert.equal(result.ncmConfirmation.selectedFromCandidates, true);
  assert.equal(result.po.product.ncm, "9405.11.00");
  assert.equal(result.po.totalUsd, 5550);
  assert.equal(result.meta.ncmConfirmed, true);
});

test("a code outside the candidate list is rejected when recommendation is supplied", async () => {
  const awaiting = await runPipeline({
    input,
    provider: noNcmProvider(),
    taxProfile,
    now,
  });
  await assert.rejects(
    () =>
      runPipeline({
        input,
        provider: noNcmProvider(),
        taxProfile,
        now,
        confirmedNcm: "9405.99.00",
        ncmRecommendation: awaiting.ncmRecommendation,
      }),
    /not one of the proposed candidates/,
  );
});

test("selectNcmCandidate never accepts a model-selected code that is absent", () => {
  const recommendation = JSON.parse(fs.readFileSync(path.join(fixtures, "ncm-recommendations.json"), "utf8"));
  assert.throws(() => selectNcmCandidate(recommendation, "1234.56.78"), /not one of the proposed/);
});
