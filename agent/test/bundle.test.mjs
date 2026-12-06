import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

import {
  BUNDLE_VERSION,
  buildBundle,
  canonicalBundleJson,
  hashBundle,
  verifyBundle,
} from "../src/bundle.mjs";
import { computeTermsHash } from "../src/po.mjs";

const sample = JSON.parse(
  readFileSync(new URL("../examples/sample-output.json", import.meta.url), "utf8"),
);

function freshResult() {
  return structuredClone(sample);
}

test("buildBundle anchors termsHash to the PO terms", () => {
  const bundle = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:00.000Z" });

  assert.equal(bundle.version, BUNDLE_VERSION);
  assert.equal(bundle.termsHash, bundle.po.termsHash);
  assert.equal(bundle.termsHash, computeTermsHash(bundle.po.terms));
  assert.match(bundle.bundleHash, /^0x[0-9a-f]{64}$/);
  assert.equal(bundle.milestones.length, 3);
  assert.equal(bundle.milestones[0].status, "PENDING");
  assert.equal(bundle.bundleHash, hashBundle(bundle));
});

test("bundleHash is deterministic across equivalent builds", () => {
  const first = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:00.000Z" });
  const second = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:00.000Z" });
  const third = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:01.000Z" });

  assert.equal(first.bundleHash, second.bundleHash);
  assert.notEqual(first.bundleHash, third.bundleHash);
  assert.equal(canonicalBundleJson(first), canonicalBundleJson(second));
});

test("verifyBundle accepts a valid bundle and reports tampering", () => {
  const bundle = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:00.000Z" });
  assert.deepEqual(verifyBundle(bundle), {
    valid: true,
    errors: [],
    recomputed: { termsHash: bundle.termsHash, bundleHash: bundle.bundleHash },
  });

  const tampered = structuredClone(bundle);
  tampered.rfq.product.quantity = 501;
  const result = verifyBundle(tampered);
  assert.equal(result.valid, false);
  assert.ok(result.errors.some((error) => error.includes("quantity")));
});

test("verifyBundle catches a swapped termsHash", () => {
  const bundle = buildBundle(freshResult(), { createdAt: "2026-12-07T00:00:00.000Z" });
  bundle.po.termsHash = `0x${"00".repeat(32)}`;
  bundle.termsHash = bundle.po.termsHash;
  bundle.bundleHash = hashBundle(bundle);

  const result = verifyBundle(bundle);
  assert.equal(result.valid, false);
  assert.ok(result.errors.some((error) => error.includes("canonical PO terms")));
});

test("buildBundle rejects a PO whose termsHash does not match its terms", () => {
  const result = freshResult();
  result.po.terms.totalUsd += 1;
  assert.throws(() => buildBundle(result), /termsHash/);
});

test("bundleHash survives a JSON round-trip with optional undefined fields", () => {
  const result = freshResult();
  delete result.rfq.buyer.email;
  delete result.po.buyer.email;
  const bundle = buildBundle(result, { createdAt: "2026-12-07T00:00:00.000Z" });
  const roundTrip = JSON.parse(JSON.stringify(bundle));
  assert.equal(verifyBundle(roundTrip).valid, true);
  assert.equal(roundTrip.bundleHash, bundle.bundleHash);
});
