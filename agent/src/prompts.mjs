export const RFQ_SCHEMA = `{
  "rfqId": "string",
  "buyer": {
    "company": "string",
    "contactName": "string",
    "email": "string (optional)",
    "destinationCity": "string",
    "destinationState": "string",
    "destinationCountry": "ISO-2"
  },
  "product": {
    "name": "string",
    "description": "string",
    "ncm": "string (8 digits, dot allowed)",
    "quantity": 1,
    "unit": "string",
    "targetUnitPriceUsd": 0.01,
    "specs": ["string"]
  },
  "trade": {
    "incoterm": "string",
    "originPort": "string",
    "destinationPort": "string",
    "requestedDeliveryDays": 1,
    "paymentTerms": "string",
    "currency": "USD"
  },
  "compliance": ["string"],
  "notes": "string (optional)"
}`;

export const QUOTES_SCHEMA = `{
  "quotes": [
    {
      "quoteId": "string",
      "supplier": {
        "name": "string",
        "country": "ISO-2",
        "city": "string",
        "years": 1,
        "rating": 0.0
      },
      "unitPriceUsd": 0.01,
      "moq": 1,
      "quantity": 1,
      "leadTimeDays": 1,
      "freightUsd": 0,
      "insuranceUsd": 0,
      "originChargesUsd": 0,
      "paymentTerms": "string",
      "validityDays": 1,
      "incoterm": "string",
      "notes": "string (optional)"
    }
  ]
}`;

export const NEGOTIATION_SCHEMA = `{
  "message": "string (the counteroffer message to the supplier)",
  "counterQuote": { ...same shape as one quote... }
}`;

export const NCM_SCHEMA = `{
  "candidates": [
    {
      "code": "dddd.dd.dd",
      "confidence": 0.0,
      "rationale": "why this NCM fits the product",
      "evidence": "short source or classification reasoning"
    }
  ],
  "disclaimer": "string"
}`;

export function rfqPrompt(input) {
  return {
    system: [
      "You are Ponte Trade's sourcing analyst for Brazilian SMBs importing physical goods from China.",
      "Extract a structured RFQ from the buyer message. Do not invent specifications, certifications, quantities, or prices.",
      "If a field is unknown, use a reasonable placeholder only for non-critical display fields and explain it in notes; never invent the NCM, quantity, target price, or destination.",
      "Return JSON only, no markdown fences, matching this schema:",
      RFQ_SCHEMA,
    ].join("\n"),
    user: `Buyer message:\n${input}`,
  };
}

export function ncmPrompt(rfq) {
  return {
    system: [
      "You are a Brazilian customs classification assistant. Propose likely NCM codes for the product below.",
      "Give at most three candidates, ordered by fit. Each candidate needs a code in dddd.dd.dd format, a confidence between 0 and 1, a concise rationale, and short evidence.",
      "Do not choose a final code and do not claim legal certainty. The buyer must confirm a candidate before any landed-cost calculation.",
      "If the description is too vague, return fewer candidates and say what is missing.",
      "Return JSON only, no markdown fences, matching this schema:",
      NCM_SCHEMA,
    ].join("\n"),
    user: `RFQ:\n${JSON.stringify(rfq, null, 2)}`,
  };
}

export function quotesPrompt(rfq) {
  return {
    system: [
      "You are simulating three independent Chinese export suppliers for a Brazilian buyer.",
      "Give realistic, differentiated quotes: different unit prices, MOQs, lead times, freight, insurance, origin charges, payment terms, and validity.",
      "All quotes must be FOB, in USD, for exactly the requested quantity, and must satisfy the MOQ.",
      "Do not invent certifications that the RFQ did not ask for; mention documentation in notes.",
      "Return JSON only, no markdown fences, matching this schema:",
      QUOTES_SCHEMA,
    ].join("\n"),
    user: `RFQ:\n${JSON.stringify(rfq, null, 2)}\n\nReturn exactly three quotes.`,
  };
}

export function negotiationPrompt(rfq, quote, ranked) {
  const alternatives = ranked
    .filter((row) => row.quote.quoteId !== quote.quoteId)
    .map((row) => ({
      quoteId: row.quote.quoteId,
      supplier: row.quote.supplier.name,
      unitPriceUsd: row.quote.unitPriceUsd,
      leadTimeDays: row.quote.leadTimeDays,
      landedUnitUsd: row.landedCost.landedUnitUsd,
    }));

  return {
    system: [
      "You are Ponte Trade's procurement negotiator. Write one concise counteroffer message in Brazilian Portuguese.",
      "Ask for a 3-7% unit-price reduction, a lower deposit, or a shorter lead time. Do not change the quantity, product, NCM, or destination.",
      "Return a realistic revised quote from the same supplier, plus the message. The revised quote must keep the same quantity and must not increase the unit price.",
      "Return JSON only, no markdown fences, matching this schema:",
      NEGOTIATION_SCHEMA,
    ].join("\n"),
    user: [
      `RFQ:\n${JSON.stringify(rfq, null, 2)}`,
      `Quote to negotiate:\n${JSON.stringify(quote, null, 2)}`,
      `Ranked alternatives (for leverage only):\n${JSON.stringify(alternatives, null, 2)}`,
      "One negotiation round only.",
    ].join("\n\n"),
  };
}
