// Canonical trade document bundle.
//
// A bundle is the off-chain source of truth for one PO: the RFQ, the three
// quotes, the negotiation round, the PO and the milestone state snapshot. Its
// `termsHash` is the same SHA-256 value the PO puts on-chain in TradeEscrow.
// `bundleHash` covers the whole bundle (excluding itself) so it can be signed
// by the attestation service and compared with the escrow's `bundleHash`.

import { createHash } from "node:crypto";

import { computeTermsHash, stableStringify } from "./po.mjs";
import { validatePo, validateQuotes, validateRfq } from "./schema.mjs";

export const BUNDLE_VERSION = "1.0";

function sha256Hex(value) {
  return createHash("sha256").update(stableStringify(value)).digest("hex");
}

function clone(value) {
  return structuredClone(value);
}

/** SHA-256 over canonical JSON, with the `0x` prefix used on-chain. */
export function hashBundle(bundleWithoutHash) {
  if (!bundleWithoutHash || typeof bundleWithoutHash !== "object") {
    throw new Error("bundle must be an object");
  }
  const { bundleHash: _ignored, ...payload } = bundleWithoutHash;
  return `0x${sha256Hex(payload)}`;
}

function defaultMilestoneStates(po) {
  return po.milestones.map((milestone, index) => ({
    index,
    key: milestone.key,
    label: milestone.label,
    bps: milestone.bps,
    amountUsd: milestone.amountUsd,
    status: "PENDING",
  }));
}

/**
 * Build a bundle from the pipeline result.
 *
 * @param {object} result - pipeline output containing rfq, quotes, negotiation, po
 * @param {object} [options]
 * @param {string|Date} [options.createdAt]
 * @param {Array} [options.milestoneStates]
 */
export function buildBundle(result, { createdAt = new Date(), milestoneStates } = {}) {
  if (!result || typeof result !== "object") throw new Error("pipeline result is required");
  const { rfq, quotes, negotiation, po } = result;

  validateRfq(rfq);
  validateQuotes(quotes, rfq);
  validatePo(po);

  if (po.rfqId !== rfq.rfqId) throw new Error("bundle: PO rfqId does not match RFQ");
  if (po.termsHash !== computeTermsHash(po.terms)) {
    throw new Error("bundle: PO termsHash does not match canonical terms");
  }
  if (negotiation && typeof negotiation === "object") {
    if (!negotiation.counterQuote || typeof negotiation.counterQuote !== "object") {
      throw new Error("bundle: negotiation.counterQuote is required");
    }
  }

  const createdAtIso = createdAt instanceof Date ? createdAt.toISOString() : String(createdAt);
  if (Number.isNaN(Date.parse(createdAtIso))) throw new Error("bundle: createdAt must be a valid date");

  const base = {
    version: BUNDLE_VERSION,
    createdAt: createdAtIso,
    rfq: clone(rfq),
    quotes: clone(quotes),
    negotiation: negotiation ? clone(negotiation) : null,
    po: clone(po),
    milestones: milestoneStates
      ? clone(milestoneStates)
      : defaultMilestoneStates(po),
    termsHash: po.termsHash,
  };

  return { ...base, bundleHash: hashBundle(base) };
}

/** Validate a bundle and return a detailed result instead of throwing. */
export function verifyBundle(bundle) {
  const errors = [];
  try {
    if (!bundle || typeof bundle !== "object") throw new Error("bundle must be an object");
    if (bundle.version !== BUNDLE_VERSION) errors.push(`unsupported bundle version: ${bundle.version}`);
    validateRfq(bundle.rfq);
    validateQuotes(bundle.quotes, bundle.rfq);
    validatePo(bundle.po);
    if (bundle.po.rfqId !== bundle.rfq.rfqId) errors.push("PO rfqId does not match RFQ");
    if (bundle.termsHash !== bundle.po.termsHash) errors.push("termsHash does not match po.termsHash");
    if (bundle.termsHash !== computeTermsHash(bundle.po.terms)) {
      errors.push("termsHash does not match canonical PO terms");
    }
    if (!Array.isArray(bundle.milestones) || bundle.milestones.length !== bundle.po.milestones.length) {
      errors.push("milestones length does not match PO");
    }
    if (typeof bundle.bundleHash !== "string" || !/^0x[0-9a-f]{64}$/i.test(bundle.bundleHash)) {
      errors.push("bundleHash must be a 32-byte hex string");
    } else if (hashBundle(bundle) !== bundle.bundleHash) {
      errors.push("bundleHash does not match canonical bundle content");
    }
  } catch (error) {
    errors.push(error instanceof Error ? error.message : "invalid bundle");
  }

  return {
    valid: errors.length === 0,
    errors,
    recomputed: {
      termsHash: bundle?.po?.termsHash ? computeTermsHash(bundle.po.terms) : null,
      bundleHash: bundle && typeof bundle === "object" ? hashBundle(bundle) : null,
    },
  };
}

/** Return the exact JSON string whose SHA-256 is the bundleHash. */
export function canonicalBundleJson(bundle) {
  const { bundleHash: _ignored, ...payload } = bundle;
  return stableStringify(payload);
}
