import {
  validateNcmRecommendation,
  validateNegotiation,
  validateQuotes,
  validateRfq,
} from "../schema.mjs";
import { ncmPrompt, negotiationPrompt, quotesPrompt, rfqPrompt } from "../prompts.mjs";

export class ProviderConfigError extends Error {
  constructor(message) {
    super(message);
    this.name = "ProviderConfigError";
  }
}

export class ProviderError extends Error {
  constructor(message, { status, body } = {}) {
    super(message);
    this.name = "ProviderError";
    this.status = status;
    this.body = body;
  }
}

function stripCodeFences(text) {
  const trimmed = text.trim();
  const fenced = trimmed.match(/^```(?:json)?\s*([\s\S]*?)\s*```$/i);
  return fenced ? fenced[1].trim() : trimmed;
}

export function parseJsonContent(text) {
  const cleaned = stripCodeFences(text);
  try {
    return JSON.parse(cleaned);
  } catch (firstError) {
    const start = cleaned.indexOf("{");
    const end = cleaned.lastIndexOf("}");
    if (start >= 0 && end > start) {
      try {
        return JSON.parse(cleaned.slice(start, end + 1));
      } catch {
        // fall through to the original error
      }
    }
    throw new ProviderError(`LLM did not return valid JSON: ${firstError.message}`);
  }
}

async function readSseContent(response) {
  if (!response.body) throw new ProviderError("LLM streaming response has no body");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "";
  let content = "";
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let newline = buffer.indexOf("\n");
      while (newline >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (line.startsWith("data:")) {
          const data = line.slice(5).trim();
          if (data && data !== "[DONE]") {
            try {
              const event = JSON.parse(data);
              const delta = event?.choices?.[0]?.delta?.content;
              if (typeof delta === "string") content += delta;
            } catch {
              // Ignore keep-alive or malformed SSE frames.
            }
          }
        }
        newline = buffer.indexOf("\n");
      }
    }
  } finally {
    reader.releaseLock();
  }
  return content;
}

/**
 * OpenAI-compatible chat-completions provider.
 * Configure with LLM_BASE_URL, LLM_API_KEY, LLM_MODEL (default hy4-flash), LLM_THINKING (default disabled).
 * There is deliberately no fallback to the mock provider or a rule engine.
 */
export class HttpProvider {
  constructor({
    baseUrl,
    apiKey,
    model = "hy4-flash",
    fetchImpl = globalThis.fetch,
    jsonMode = true,
    temperature = 0.2,
    timeoutMs = 60_000,
    thinking = "disabled",
    maxTokens = 8_000,
    reasoningEffort = "no_think",
    stream = false,
  }) {
    if (!baseUrl) throw new ProviderConfigError("LLM_BASE_URL is required in live mode");
    if (!apiKey) throw new ProviderConfigError("LLM_API_KEY is required in live mode");
    if (typeof fetchImpl !== "function") throw new ProviderConfigError("fetch is not available");
    this.mode = "live";
    this.baseUrl = baseUrl.replace(/\/+$/, "");
    this.endpoint = this.baseUrl.endsWith("/chat/completions")
      ? this.baseUrl
      : `${this.baseUrl}/chat/completions`;
    this.apiKey = apiKey;
    this.model = model;
    this.fetchImpl = fetchImpl;
    this.jsonMode = jsonMode;
    this.temperature = temperature;
    this.timeoutMs = timeoutMs;
    this.thinking = thinking;
    this.maxTokens = maxTokens;
    this.reasoningEffort = reasoningEffort;
    this.stream = stream;
  }

  async chatJson({ system, user }) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    try {
      const response = await this.fetchImpl(this.endpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${this.apiKey}`,
        },
        body: JSON.stringify({
          model: this.model,
          temperature: this.temperature,
          max_tokens: this.maxTokens,
          stream: this.stream,
          messages: [
            { role: "system", content: system },
            { role: "user", content: user },
          ],
          ...(this.jsonMode ? { response_format: { type: "json_object" } } : {}),
          ...(this.thinking && this.thinking !== "none" ? { thinking: { type: this.thinking } } : {}),
          ...(this.reasoningEffort ? { reasoning_effort: this.reasoningEffort } : {}),
        }),
        signal: controller.signal,
      });

      if (!response.ok) {
        const body = await response.text().catch(() => "");
        throw new ProviderError(`LLM HTTP ${response.status}`, {
          status: response.status,
          body: body.slice(0, 500),
        });
      }

      const content = this.stream
        ? await readSseContent(response)
        : await response
            .json()
            .then((payload) => payload?.choices?.[0]?.message?.content)
            .catch((error) => {
              throw new ProviderError(`LLM response is not JSON: ${error.message}`);
            });

      if (typeof content !== "string" || content.trim() === "") {
        throw new ProviderError(
          this.stream
            ? "LLM stream ended without content"
            : "LLM response is missing choices[0].message.content",
        );
      }
      return parseJsonContent(content);
    } catch (error) {
      if (error instanceof ProviderError) throw error;
      throw new ProviderError(`LLM request failed: ${error.message}`);
    } finally {
      clearTimeout(timer);
    }
  }

  async parseRfq(input) {
    const prompt = rfqPrompt(input);
    const parsed = await this.chatJson(prompt);
    // The live model may omit non-critical display fields. Fill only explicit
    // placeholders; never infer NCM, quantity, price, destination or deadline.
    if (parsed?.product) {
      if (parsed.product.ncm == null || String(parsed.product.ncm).trim() === "") {
        parsed.product.ncm = "NOT_INFORMED";
      }
      if (!parsed.product.unit) parsed.product.unit = "piece";
      if (!parsed.product.description) parsed.product.description = parsed.product.name || "TBD";
    }
    if (parsed?.buyer) {
      if (!parsed.buyer.company) parsed.buyer.company = "Buyer (TBD)";
      if (!parsed.buyer.contactName) parsed.buyer.contactName = "Buyer contact (TBD)";
      if (!parsed.buyer.destinationState) parsed.buyer.destinationState = "TBD";
      if (!parsed.buyer.destinationCountry) parsed.buyer.destinationCountry = "BR";
    }
    if (parsed?.trade) {
      if (!parsed.trade.incoterm) parsed.trade.incoterm = "FOB";
      if (!parsed.trade.originPort) parsed.trade.originPort = "TBD";
      if (!parsed.trade.destinationPort) parsed.trade.destinationPort = "TBD";
      if (!parsed.trade.paymentTerms) parsed.trade.paymentTerms = "TBD";
      if (!parsed.trade.currency) parsed.trade.currency = "USD";
    }
    return validateRfq(parsed);
  }

  async collectQuotes(rfq) {
    const prompt = quotesPrompt(rfq);
    const parsed = await this.chatJson(prompt);
    const quotes = Array.isArray(parsed) ? parsed : parsed?.quotes;
    return validateQuotes(quotes, rfq);
  }

  async recommendNcm(rfq) {
    const prompt = ncmPrompt(rfq);
    const parsed = await this.chatJson(prompt);
    return validateNcmRecommendation(parsed);
  }

  async negotiate(rfq, quote, ranked) {
    const prompt = negotiationPrompt(rfq, quote, ranked);
    const parsed = await this.chatJson(prompt);
    return validateNegotiation(parsed, quote);
  }
}
