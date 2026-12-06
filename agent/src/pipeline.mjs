import { rankQuotes, computeLandedCost } from "./landedCost.mjs";
import { buildPurchaseOrder, chooseFinalQuote } from "./po.mjs";
import { buildBundle } from "./bundle.mjs";
import { buildNcmConfirmation, hasUsableNcm, normalizeNcm } from "./ncm.mjs";
import {
  validateNcmRecommendation,
  validateNegotiation,
  validateQuotes,
  validateRfq,
  validateTaxProfile,
} from "./schema.mjs";

/**
 * Pipeline:
 *   natural language -> RFQ -> [NCM recommendation + human confirmation] ->
 *   3 quotes -> landed cost -> rank -> one negotiation round -> PO.
 *
 * When the buyer did not provide a usable NCM, the pipeline stops at
 * AWAITING_NCM_CONFIRMATION and never chooses a candidate itself. The caller
 * must pass a human-confirmed `confirmedNcm` to continue.
 */
export async function runPipeline({
  input,
  rfq: providedRfq = null,
  provider,
  taxProfile,
  now = new Date(),
  sequence = 1,
  confirmedNcm = null,
  ncmRecommendation = null,
}) {
  if (!provider) throw new Error("runPipeline: provider is required");
  validateTaxProfile(taxProfile);

  let rfq;
  if (providedRfq) {
    validateRfq(providedRfq);
    rfq = structuredClone(providedRfq);
  } else {
    if (typeof input !== "string" || input.trim() === "") {
      throw new Error("runPipeline: input must be a non-empty string when no RFQ is supplied");
    }
    rfq = await provider.parseRfq(input);
    validateRfq(rfq);
  }

  let ncmConfirmation = null;
  const rfqNcm = normalizeNcm(rfq.product.ncm);

  if (!hasUsableNcm(rfq)) {
    if (!confirmedNcm) {
      if (typeof provider.recommendNcm !== "function") {
        throw new Error("provider does not implement recommendNcm");
      }
      const recommendation = validateNcmRecommendation(await provider.recommendNcm(rfq));
      return {
        status: "AWAITING_NCM_CONFIRMATION",
        rfq,
        ncmRecommendation: recommendation,
        meta: {
          pipeline: "ponte-agent-m3b",
          provider: provider.mode,
          generatedAt: now.toISOString(),
          decisionRule: "human NCM confirmation required before landed cost",
        },
      };
    }

    const selected = normalizeNcm(confirmedNcm);
    if (!selected) throw new Error(`invalid confirmed NCM: ${confirmedNcm}`);
    if (ncmRecommendation) {
      validateNcmRecommendation(ncmRecommendation);
      ncmConfirmation = buildNcmConfirmation({
        code: selected,
        recommendation: ncmRecommendation,
        now,
      });
    } else {
      ncmConfirmation = {
        code: selected,
        selectedFromCandidates: false,
        confirmedBy: "human",
        confirmedAt: now.toISOString(),
        disclaimer: "NCM classification must be confirmed by a Brazilian customs broker before filing.",
      };
    }
    rfq = {
      ...rfq,
      product: { ...rfq.product, ncm: selected },
      ncmConfirmation,
    };
  } else if (confirmedNcm && normalizeNcm(confirmedNcm) !== rfqNcm) {
    throw new Error("confirmedNcm conflicts with the NCM already present in the RFQ");
  }

  const quotes = await provider.collectQuotes(rfq);
  validateQuotes(quotes, rfq);

  const ranked = rankQuotes(quotes, taxProfile);
  const winner = ranked[0];

  const negotiation = await provider.negotiate(rfq, winner.quote, ranked);
  validateNegotiation(negotiation, winner.quote);

  const final = chooseFinalQuote(winner.quote, negotiation.counterQuote);
  const finalLandedCost = computeLandedCost(final.quote, taxProfile);
  const po = buildPurchaseOrder({
    rfq,
    quote: final.quote,
    landedCost: finalLandedCost,
    now,
    sequence,
  });

  const result = {
    status: "COMPLETE",
    rfq,
    quotes,
    ranked,
    negotiation: {
      ...negotiation,
      accepted: final.accepted,
      originalQuoteId: winner.quote.quoteId,
      finalQuoteId: final.quote.quoteId,
    },
    po,
    ncmConfirmation,
    meta: {
      pipeline: "ponte-agent-m3b",
      provider: provider.mode,
      generatedAt: now.toISOString(),
      decisionRule: "lowest landed unit cost; lead time/rating are tie-breakers only",
      ncmConfirmed: Boolean(ncmConfirmation) || Boolean(rfqNcm),
    },
  };
  result.bundle = buildBundle(result, { createdAt: now });
  return result;
}
