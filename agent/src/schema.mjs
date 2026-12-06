import { isValidNcm, normalizeNcm } from "./ncm.mjs";

export class SchemaError extends Error {
  constructor(path, message) {
    super(`${path}: ${message}`);
    this.name = "SchemaError";
    this.path = path;
  }
}

function fail(path, message) {
  throw new SchemaError(path, message);
}

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function object(value, path) {
  if (!isObject(value)) fail(path, "expected an object");
  return value;
}

function string(value, path, { min = 1, max = 4096 } = {}) {
  if (typeof value !== "string") fail(path, "expected a string");
  if (value.length < min) fail(path, `expected at least ${min} character(s)`);
  if (value.length > max) fail(path, `expected at most ${max} character(s)`);
  return value;
}

function number(value, path, { min = -Infinity, max = Infinity, integer = false } = {}) {
  if (typeof value !== "number" || !Number.isFinite(value)) fail(path, "expected a finite number");
  if (integer && !Number.isInteger(value)) fail(path, "expected an integer");
  if (value < min) fail(path, `expected >= ${min}`);
  if (value > max) fail(path, `expected <= ${max}`);
  return value;
}

function array(value, path, { min = 0, max = Infinity } = {}) {
  if (!Array.isArray(value)) fail(path, "expected an array");
  if (value.length < min) fail(path, `expected at least ${min} item(s)`);
  if (value.length > max) fail(path, `expected at most ${max} item(s)`);
  return value;
}

function oneOf(value, path, allowed) {
  if (!allowed.includes(value)) fail(path, `expected one of ${allowed.join(", ")}`);
  return value;
}

function email(value, path) {
  string(value, path);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)) fail(path, "expected an email address");
}

export function validateTaxProfile(profile, path = "taxProfile") {
  object(profile, path);
  number(profile.fxUsdBrl, `${path}.fxUsdBrl`, { min: 0.0001 });
  number(profile.importDutyRate, `${path}.importDutyRate`, { min: 0, max: 1 });
  number(profile.ipiRate, `${path}.ipiRate`, { min: 0, max: 1 });
  number(profile.icmsRate, `${path}.icmsRate`, { min: 0, max: 0.99 });
  number(profile.afrmmRate, `${path}.afrmmRate`, { min: 0, max: 1 });
  number(profile.bankSpreadRate, `${path}.bankSpreadRate`, { min: 0, max: 1 });
  number(profile.insuranceRate, `${path}.insuranceRate`, { min: 0, max: 1 });
  number(profile.siscomexBRL, `${path}.siscomexBRL`, { min: 0 });
  number(profile.thdBrl, `${path}.thdBrl`, { min: 0 });
  number(profile.handlingBrl, `${path}.handlingBrl`, { min: 0 });
  if (profile.ncm !== undefined) string(profile.ncm, `${path}.ncm`);
  return profile;
}

export function validateRfq(rfq, path = "rfq") {
  object(rfq, path);
  string(rfq.rfqId, `${path}.rfqId`, { max: 64 });

  object(rfq.buyer, `${path}.buyer`);
  string(rfq.buyer.company, `${path}.buyer.company`, { max: 200 });
  string(rfq.buyer.contactName, `${path}.buyer.contactName`, { max: 120 });
  if (rfq.buyer.email !== undefined) email(rfq.buyer.email, `${path}.buyer.email`);
  string(rfq.buyer.destinationCity, `${path}.buyer.destinationCity`, { max: 120 });
  string(rfq.buyer.destinationState, `${path}.buyer.destinationState`, { max: 40 });
  string(rfq.buyer.destinationCountry, `${path}.buyer.destinationCountry`, { max: 2 });

  object(rfq.product, `${path}.product`);
  string(rfq.product.name, `${path}.product.name`, { max: 200 });
  string(rfq.product.description, `${path}.product.description`, { max: 1000 });
  string(rfq.product.ncm, `${path}.product.ncm`, { max: 20 });
  number(rfq.product.quantity, `${path}.product.quantity`, { min: 1, integer: true });
  string(rfq.product.unit, `${path}.product.unit`, { max: 40 });
  number(rfq.product.targetUnitPriceUsd, `${path}.product.targetUnitPriceUsd`, { min: 0.0001 });
  array(rfq.product.specs, `${path}.product.specs`, { min: 1, max: 40 }).forEach((spec, i) =>
    string(spec, `${path}.product.specs[${i}]`, { max: 120 }),
  );

  object(rfq.trade, `${path}.trade`);
  string(rfq.trade.incoterm, `${path}.trade.incoterm`, { max: 20 });
  string(rfq.trade.originPort, `${path}.trade.originPort`, { max: 80 });
  string(rfq.trade.destinationPort, `${path}.trade.destinationPort`, { max: 80 });
  number(rfq.trade.requestedDeliveryDays, `${path}.trade.requestedDeliveryDays`, { min: 1, integer: true });
  string(rfq.trade.paymentTerms, `${path}.trade.paymentTerms`, { max: 80 });
  oneOf(rfq.trade.currency, `${path}.trade.currency`, ["USD"]);

  array(rfq.compliance, `${path}.compliance`, { min: 0, max: 40 }).forEach((item, i) =>
    string(item, `${path}.compliance[${i}]`, { max: 120 }),
  );
  if (rfq.notes !== undefined) string(rfq.notes, `${path}.notes`, { max: 2000 });
  return rfq;
}

export function validateNcmRecommendation(recommendation, path = "ncmRecommendation") {
  object(recommendation, path);
  const candidates = array(recommendation.candidates, `${path}.candidates`, { min: 1, max: 3 });
  const codes = new Set();
  candidates.forEach((candidate, i) => {
    const at = `${path}.candidates[${i}]`;
    object(candidate, at);
    const raw = string(candidate.code, `${at}.code`, { max: 20 });
    const normalized = normalizeNcm(raw);
    if (!normalized || !isValidNcm(normalized)) {
      fail(`${at}.code`, "expected an 8-digit NCM code (dddd.dd.dd or 8 digits)");
    }
    if (codes.has(normalized)) fail(`${at}.code`, "duplicate NCM candidate");
    codes.add(normalized);
    number(candidate.confidence, `${at}.confidence`, { min: 0, max: 1 });
    string(candidate.rationale, `${at}.rationale`, { max: 1000 });
    if (candidate.evidence !== undefined) string(candidate.evidence, `${at}.evidence`, { max: 1000 });
  });
  if (recommendation.disclaimer !== undefined) {
    string(recommendation.disclaimer, `${path}.disclaimer`, { max: 1000 });
  }
  return recommendation;
}

export function validateQuote(quote, path = "quote") {
  object(quote, path);
  string(quote.quoteId, `${path}.quoteId`, { max: 64 });

  object(quote.supplier, `${path}.supplier`);
  string(quote.supplier.name, `${path}.supplier.name`, { max: 200 });
  string(quote.supplier.country, `${path}.supplier.country`, { max: 2 });
  string(quote.supplier.city, `${path}.supplier.city`, { max: 120 });
  number(quote.supplier.years, `${path}.supplier.years`, { min: 0, integer: true });
  number(quote.supplier.rating, `${path}.supplier.rating`, { min: 0, max: 5 });

  number(quote.unitPriceUsd, `${path}.unitPriceUsd`, { min: 0.0001 });
  number(quote.moq, `${path}.moq`, { min: 1, integer: true });
  number(quote.quantity, `${path}.quantity`, { min: 1, integer: true });
  number(quote.leadTimeDays, `${path}.leadTimeDays`, { min: 1, integer: true });
  number(quote.freightUsd, `${path}.freightUsd`, { min: 0 });
  number(quote.insuranceUsd, `${path}.insuranceUsd`, { min: 0 });
  number(quote.originChargesUsd, `${path}.originChargesUsd`, { min: 0 });
  string(quote.paymentTerms, `${path}.paymentTerms`, { max: 120 });
  number(quote.validityDays, `${path}.validityDays`, { min: 1, integer: true });
  string(quote.incoterm, `${path}.incoterm`, { max: 40 });
  if (quote.notes !== undefined) string(quote.notes, `${path}.notes`, { max: 1000 });
  return quote;
}

export function validateQuotes(quotes, rfq, path = "quotes") {
  array(quotes, path, { min: 3, max: 3 });
  const ids = new Set();
  quotes.forEach((quote, i) => {
    validateQuote(quote, `${path}[${i}]`);
    if (ids.has(quote.quoteId)) fail(`${path}[${i}].quoteId`, "duplicate quoteId");
    ids.add(quote.quoteId);
    if (rfq) {
      if (quote.quantity !== rfq.product.quantity) {
        fail(`${path}[${i}].quantity`, `expected ${rfq.product.quantity}`);
      }
      if (quote.moq > rfq.product.quantity) {
        fail(`${path}[${i}].moq`, "MOQ is above the requested quantity");
      }
    }
  });
  return quotes;
}

export function validateNegotiation(negotiation, originalQuote, path = "negotiation") {
  object(negotiation, path);
  string(negotiation.message, `${path}.message`, { max: 2000 });
  validateQuote(negotiation.counterQuote, `${path}.counterQuote`);
  if (originalQuote) {
    if (negotiation.counterQuote.quantity !== originalQuote.quantity) {
      fail(`${path}.counterQuote.quantity`, `expected ${originalQuote.quantity}`);
    }
    if (negotiation.counterQuote.moq > originalQuote.quantity) {
      fail(`${path}.counterQuote.moq`, "MOQ is above the requested quantity");
    }
  }
  return negotiation;
}

export function validatePo(po, path = "po") {
  object(po, path);
  string(po.poNumber, `${path}.poNumber`, { max: 80 });
  string(po.createdAt, `${path}.createdAt`, { max: 40 });
  oneOf(po.status, `${path}.status`, ["DRAFT", "SIGNED", "FUNDED", "COMPLETED", "CANCELLED"]);

  object(po.buyer, `${path}.buyer`);
  string(po.buyer.company, `${path}.buyer.company`, { max: 200 });
  object(po.supplier, `${path}.supplier`);
  string(po.supplier.name, `${path}.supplier.name`, { max: 200 });
  object(po.product, `${path}.product`);
  string(po.product.name, `${path}.product.name`, { max: 200 });
  string(po.product.ncm, `${path}.product.ncm`, { max: 20 });

  number(po.quantity, `${path}.quantity`, { min: 1, integer: true });
  number(po.unitPriceUsd, `${path}.unitPriceUsd`, { min: 0.0001 });
  number(po.totalUsd, `${path}.totalUsd`, { min: 0.0001 });
  number(po.supplierBondUsd, `${path}.supplierBondUsd`, { min: 0 });

  array(po.milestones, `${path}.milestones`, { min: 3, max: 3 });
  let bpsSum = 0;
  let amountSum = 0;
  po.milestones.forEach((milestone, i) => {
    object(milestone, `${path}.milestones[${i}]`);
    string(milestone.key, `${path}.milestones[${i}].key`, { max: 40 });
    string(milestone.label, `${path}.milestones[${i}].label`, { max: 120 });
    number(milestone.bps, `${path}.milestones[${i}].bps`, { min: 1, integer: true });
    number(milestone.amountUsd, `${path}.milestones[${i}].amountUsd`, { min: 0 });
    bpsSum += milestone.bps;
    amountSum += milestone.amountUsd;
  });
  if (bpsSum !== 10000) fail(`${path}.milestones`, `bps sum must be 10000, got ${bpsSum}`);
  if (Math.abs(amountSum - po.totalUsd) > 0.011) {
    fail(`${path}.milestones`, `amount sum ${amountSum} does not match total ${po.totalUsd}`);
  }

  string(po.termsHash, `${path}.termsHash`, { max: 66 });
  if (!/^0x[0-9a-f]{64}$/i.test(po.termsHash)) fail(`${path}.termsHash`, "expected a 32-byte hex hash");
  string(po.termsUri, `${path}.termsUri`, { max: 200 });
  object(po.terms, `${path}.terms`);
  return po;
}
