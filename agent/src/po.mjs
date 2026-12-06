import { createHash } from "node:crypto";
import { validatePo, validateQuote, validateRfq } from "./schema.mjs";
import { round2 } from "./landedCost.mjs";

export const MILESTONE_BPS = Object.freeze([3000, 6000, 1000]);
export const SUPPLIER_BOND_BPS = 1000;

function stableStringify(value) {
  if (Array.isArray(value)) {
    return `[${value.map((item) => (item === undefined ? "null" : stableStringify(item))).join(",")}]`;
  }
  if (value !== null && typeof value === "object") {
    // Match JSON.stringify: object properties with undefined values are omitted.
    const keys = Object.keys(value)
      .filter((key) => value[key] !== undefined)
      .sort();
    return `{${keys
      .map((key) => `${JSON.stringify(key)}:${stableStringify(value[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}

function splitMilestones(totalUsd, bps = MILESTONE_BPS) {
  const totalCents = Math.round(totalUsd * 100);
  const amounts = [];
  let allocated = 0;
  for (let i = 0; i < bps.length; i += 1) {
    const cents = i === bps.length - 1
      ? totalCents - allocated
      : Math.floor((totalCents * bps[i]) / 10000);
    amounts.push(cents / 100);
    allocated += cents;
  }
  return amounts;
}

/**
 * Pick the negotiated quote only when it strictly improves the unit price.
 * This is commercial selection logic, not an LLM fallback.
 */
export function chooseFinalQuote(originalQuote, counterQuote) {
  validateQuote(originalQuote, "originalQuote");
  validateQuote(counterQuote, "counterQuote");
  if (counterQuote.quantity !== originalQuote.quantity) {
    throw new Error("chooseFinalQuote: quantity mismatch");
  }
  if (counterQuote.unitPriceUsd < originalQuote.unitPriceUsd) {
    return { quote: counterQuote, accepted: true };
  }
  return { quote: originalQuote, accepted: false };
}

export function computeTermsHash(terms) {
  return `0x${createHash("sha256").update(stableStringify(terms)).digest("hex")}`;
}

export function buildPurchaseOrder({
  rfq,
  quote,
  landedCost = null,
  now = new Date(),
  sequence = 1,
}) {
  validateRfq(rfq);
  validateQuote(quote);
  if (quote.quantity !== rfq.product.quantity) {
    throw new Error("buildPurchaseOrder: quote quantity does not match RFQ");
  }
  if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
    throw new Error("buildPurchaseOrder: now must be a valid Date");
  }

  const quantity = rfq.product.quantity;
  const unitPriceUsd = round2(quote.unitPriceUsd);
  const totalUsd = round2(unitPriceUsd * quantity);
  const amounts = splitMilestones(totalUsd);
  const datePart = now.toISOString().slice(0, 10).replaceAll("-", "");
  const poNumber = `PONTE-PO-${datePart}-${String(sequence).padStart(3, "0")}`;

  const paymentTerms = "30% deposit / 60% against B/L copy / 10% on arrival";
  const milestones = [
    { key: "deposit", label: "Deposit", bps: MILESTONE_BPS[0], amountUsd: amounts[0] },
    { key: "bill-of-lading", label: "Against B/L copy", bps: MILESTONE_BPS[1], amountUsd: amounts[1] },
    { key: "arrival", label: "On arrival", bps: MILESTONE_BPS[2], amountUsd: amounts[2] },
  ];

  const terms = {
    poNumber,
    rfqId: rfq.rfqId,
    buyer: {
      company: rfq.buyer.company,
      destinationCity: rfq.buyer.destinationCity,
      destinationState: rfq.buyer.destinationState,
      destinationCountry: rfq.buyer.destinationCountry,
    },
    supplier: {
      name: quote.supplier.name,
      country: quote.supplier.country,
      city: quote.supplier.city,
    },
    product: {
      name: rfq.product.name,
      ncm: rfq.product.ncm,
      quantity,
      unit: rfq.product.unit,
      specs: rfq.product.specs,
    },
    unitPriceUsd,
    totalUsd,
    incoterm: quote.incoterm,
    originPort: rfq.trade.originPort,
    destinationPort: rfq.trade.destinationPort,
    leadTimeDays: quote.leadTimeDays,
    paymentTerms,
    milestonesBps: [...MILESTONE_BPS],
    supplierBondBps: SUPPLIER_BOND_BPS,
    currency: "USD",
    generatedBy: "ponte-agent-m2",
  };

  const termsHash = computeTermsHash(terms);

  const po = {
    poNumber,
    createdAt: now.toISOString(),
    status: "DRAFT",
    rfqId: rfq.rfqId,
    buyer: {
      company: rfq.buyer.company,
      contactName: rfq.buyer.contactName,
      email: rfq.buyer.email,
      destinationCity: rfq.buyer.destinationCity,
      destinationState: rfq.buyer.destinationState,
      destinationCountry: rfq.buyer.destinationCountry,
    },
    supplier: {
      name: quote.supplier.name,
      country: quote.supplier.country,
      city: quote.supplier.city,
      rating: quote.supplier.rating,
    },
    product: {
      name: rfq.product.name,
      description: rfq.product.description,
      ncm: rfq.product.ncm,
      quantity,
      unit: rfq.product.unit,
      specs: rfq.product.specs,
    },
    quantity,
    unitPriceUsd,
    totalUsd,
    incoterm: quote.incoterm,
    originPort: rfq.trade.originPort,
    destinationPort: rfq.trade.destinationPort,
    leadTimeDays: quote.leadTimeDays,
    paymentTerms,
    milestones,
    supplierBondUsd: round2((totalUsd * SUPPLIER_BOND_BPS) / 10000),
    supplierBondBps: SUPPLIER_BOND_BPS,
    landedCost: landedCost
      ? {
          totalUsd: landedCost.totalUsd,
          totalBrl: landedCost.totalBrl,
          landedUnitUsd: landedCost.landedUnitUsd,
          fxUsdBrl: landedCost.fxUsdBrl,
        }
      : null,
    terms,
    termsHash,
    termsUri: `ipfs://${termsHash.slice(2)}`,
    onchain: {
      chainId: 421614,
      escrow: null,
      txHash: null,
    },
    notes: [
      "Draft generated by the Ponte M2 mock pipeline.",
      "Terms hash is SHA-256 over canonical JSON; on-chain use will switch to the escrow's termsHash convention.",
      "Supplier bond and escrow addresses are wired in M3/M4.",
    ],
  };

  validatePo(po);
  return po;
}

export { splitMilestones, stableStringify };
