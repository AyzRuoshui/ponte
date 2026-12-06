const PLACEHOLDERS = new Set([
  "",
  "NOT_INFORMED",
  "NOT INFORMED",
  "N/A",
  "NA",
  "UNKNOWN",
  "NAO INFORMADO",
  "NÃO INFORMADO",
  "SEM NCM",
]);

/**
 * Normalize a Brazilian NCM code to `dddd.dd.dd`.
 * Returns null when the value is missing or clearly a placeholder.
 */
export function normalizeNcm(value) {
  if (typeof value !== "string") return null;
  const upper = value.trim().toUpperCase();
  if (PLACEHOLDERS.has(upper)) return null;
  const digits = upper.replace(/[^0-9]/g, "");
  if (digits.length !== 8) return null;
  // NCM chapters start at 01; all-zero codes are placeholders emitted by
  // weaker models when the buyer did not provide a classification.
  if (digits.startsWith("0000")) return null;
  return `${digits.slice(0, 4)}.${digits.slice(4, 6)}.${digits.slice(6, 8)}`;
}

export function isValidNcm(value) {
  return typeof value === "string" && /^\d{4}\.\d{2}\.\d{2}$/.test(value);
}

export function hasUsableNcm(rfq) {
  return isValidNcm(normalizeNcm(rfq?.product?.ncm));
}

/**
 * Select one of the candidates. The model may propose; only a human-provided
 * code is accepted here. A code outside the candidate list is rejected rather
 * than silently treated as a model choice.
 */
export function selectNcmCandidate(recommendation, code) {
  const selected = normalizeNcm(code);
  if (!selected) throw new Error(`invalid NCM code: ${code}`);
  const candidates = recommendation?.candidates;
  if (!Array.isArray(candidates) || candidates.length === 0) {
    throw new Error("NCM recommendation has no candidates");
  }
  const match = candidates.find((candidate) => normalizeNcm(candidate.code) === selected);
  if (!match) {
    throw new Error(`NCM ${selected} is not one of the proposed candidates`);
  }
  return {
    code: selected,
    rationale: match.rationale,
    confidence: match.confidence,
    evidence: match.evidence,
    selectedFromCandidates: true,
  };
}

export function buildNcmConfirmation({ code, recommendation, now = new Date(), confirmedBy = "human" }) {
  const selected = selectNcmCandidate(recommendation, code);
  if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
    throw new Error("buildNcmConfirmation: now must be a valid Date");
  }
  return {
    ...selected,
    confirmedBy,
    confirmedAt: now.toISOString(),
    disclaimer: "NCM classification must be confirmed by a Brazilian customs broker before filing.",
  };
}
