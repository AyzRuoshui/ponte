import { validateQuote, validateTaxProfile } from "./schema.mjs";

export const DEFAULT_TAX_PROFILE = Object.freeze({
  ncm: "9405.11.00",
  description: "LED panel light, 600x600mm, 40W — mock Brazil import profile. Not tax advice.",
  fxUsdBrl: 5.42,
  importDutyRate: 0.16,
  ipiRate: 0.05,
  icmsRate: 0.18,
  afrmmRate: 0.08,
  siscomexBRL: 154.23,
  thdBrl: 1200,
  handlingBrl: 800,
  bankSpreadRate: 0.02,
  insuranceRate: 0.005,
});

function round2(value) {
  return Math.round((value + Number.EPSILON) * 100) / 100;
}

function round4(value) {
  return Math.round((value + Number.EPSILON) * 10000) / 10000;
}

/**
 * Estimate the landed cost of a quote in Brazil.
 *
 * Model (all USD inputs, BRL output):
 *   CIF = FOB goods + origin charges + freight + insurance
 *   II = CIF * importDutyRate
 *   IPI = (CIF + II) * ipiRate
 *   ICMS base = (CIF + II + IPI + fixed fees) / (1 - icmsRate)
 *   ICMS = ICMS base * icmsRate
 *   AFRMM = freight * fx * afrmmRate
 *   bank spread = CIF * bankSpreadRate
 *
 * The profile is a fixture, not tax advice. Real NCM rates and benefits must be
 * confirmed with a Brazilian customs broker before a real purchase.
 */
export function computeLandedCost(quote, profile = DEFAULT_TAX_PROFILE) {
  validateQuote(quote);
  validateTaxProfile(profile);

  const quantity = quote.quantity;
  const fx = profile.fxUsdBrl;

  const fobUsd = quote.unitPriceUsd * quantity;
  const originChargesUsd = quote.originChargesUsd;
  const freightUsd = quote.freightUsd;
  const insuranceUsd =
    quote.insuranceUsd > 0
      ? quote.insuranceUsd
      : (fobUsd + freightUsd) * profile.insuranceRate;

  const cifUsd = fobUsd + originChargesUsd + freightUsd + insuranceUsd;
  const cifBrl = cifUsd * fx;

  const importDutyBrl = cifBrl * profile.importDutyRate;
  const ipiBrl = (cifBrl + importDutyBrl) * profile.ipiRate;
  const fixedFeesBrl = profile.siscomexBRL + profile.thdBrl + profile.handlingBrl;
  const icmsBaseBrl =
    (cifBrl + importDutyBrl + ipiBrl + fixedFeesBrl) / (1 - profile.icmsRate);
  const icmsBrl = icmsBaseBrl * profile.icmsRate;
  const afrmmBrl = freightUsd * fx * profile.afrmmRate;
  const bankSpreadBrl = cifBrl * profile.bankSpreadRate;

  const taxesBrl = importDutyBrl + ipiBrl + icmsBrl + afrmmBrl;
  const feesBrl = fixedFeesBrl + bankSpreadBrl;
  const totalBrl = cifBrl + taxesBrl + feesBrl;
  const totalUsd = totalBrl / fx;
  const landedUnitUsd = totalUsd / quantity;
  const landedUnitBrl = totalBrl / quantity;

  return {
    quoteId: quote.quoteId,
    supplier: quote.supplier.name,
    quantity,
    fxUsdBrl: round4(fx),
    fobUsd: round2(fobUsd),
    originChargesUsd: round2(originChargesUsd),
    freightUsd: round2(freightUsd),
    insuranceUsd: round2(insuranceUsd),
    cifUsd: round2(cifUsd),
    cifBrl: round2(cifBrl),
    importDutyBrl: round2(importDutyBrl),
    ipiBrl: round2(ipiBrl),
    icmsBrl: round2(icmsBrl),
    afrmmBrl: round2(afrmmBrl),
    fixedFeesBrl: round2(fixedFeesBrl),
    bankSpreadBrl: round2(bankSpreadBrl),
    taxesBrl: round2(taxesBrl),
    feesBrl: round2(feesBrl),
    totalBrl: round2(totalBrl),
    totalUsd: round2(totalUsd),
    landedUnitUsd: round2(landedUnitUsd),
    landedUnitBrl: round2(landedUnitBrl),
    effectiveTaxRate: round4(taxesBrl / cifBrl),
    landedMultiplier: round4(totalUsd / fobUsd),
  };
}

/**
 * Rank by landed unit cost first (the buyer's decision rule), then by lead time
 * and supplier rating as deterministic tie-breakers. `score` is advisory only.
 */
export function rankQuotes(quotes, profile = DEFAULT_TAX_PROFILE) {
  if (!Array.isArray(quotes) || quotes.length === 0) {
    throw new Error("rankQuotes: quotes must be a non-empty array");
  }

  const rows = quotes.map((quote) => ({
    quote,
    landedCost: computeLandedCost(quote, profile),
  }));

  rows.sort((a, b) => {
    const byCost = a.landedCost.landedUnitUsd - b.landedCost.landedUnitUsd;
    if (Math.abs(byCost) > 0.0001) return byCost;
    const byLead = a.quote.leadTimeDays - b.quote.leadTimeDays;
    if (byLead !== 0) return byLead;
    return b.quote.supplier.rating - a.quote.supplier.rating;
  });

  const minUnit = rows[0].landedCost.landedUnitUsd;
  const minLead = Math.min(...rows.map((row) => row.quote.leadTimeDays));

  return rows.map((row, index) => ({
    rank: index + 1,
    quote: row.quote,
    landedCost: row.landedCost,
    score: round4(
      0.85 * (minUnit / row.landedCost.landedUnitUsd) +
        0.1 * (minLead / row.quote.leadTimeDays) +
        0.05 * (row.quote.supplier.rating / 5),
    ),
  }));
}

export { round2, round4 };
