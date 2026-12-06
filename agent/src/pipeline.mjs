import { rankQuotes, computeLandedCost } from "./landedCost.mjs";
import { buildPurchaseOrder, chooseFinalQuote } from "./po.mjs";
import {
  validateNegotiation,
  validateQuotes,
  validateRfq,
  validateTaxProfile,
} from "./schema.mjs";

/**
 * M2 pipeline:
 *   natural language -> RFQ -> 3 quotes -> landed cost -> rank ->
 *   one negotiation round -> PO.
 *
 * Provider failures are surfaced, never replaced with a rule engine.
 */
export async function runPipeline({
  input,
  provider,
  taxProfile,
  now = new Date(),
  sequence = 1,
}) {
  if (!provider) throw new Error("runPipeline: provider is required");
  if (typeof input !== "string" || input.trim() === "") {
    throw new Error("runPipeline: input must be a non-empty string");
  }
  validateTaxProfile(taxProfile);

  const rfq = await provider.parseRfq(input);
  validateRfq(rfq);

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

  return {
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
    meta: {
      pipeline: "ponte-agent-m2-v1",
      provider: provider.mode,
      generatedAt: now.toISOString(),
      decisionRule: "lowest landed unit cost; lead time/rating are tie-breakers only",
    },
  };
}
