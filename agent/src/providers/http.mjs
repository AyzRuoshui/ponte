import {
  validateNegotiation,
  validateQuotes,
  validateRfq,
} from "../schema.mjs";
import { negotiationPrompt, quotesPrompt, rfqPrompt } from "../prompts.mjs";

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

/**
 * OpenAI-compatible chat-completions provider.
 * Configure with LLM_BASE_URL, LLM_API_KEY, LLM_MODEL (default deepseek-v4.1-flash).
 * There is deliberately no fallback to the mock provider or a rule engine.
 */
export class HttpProvider {
  constructor({
    baseUrl,
    apiKey,
    model = "deepseek-v4.1-flash",
    fetchImpl = globalThis.fetch,
    jsonMode = true,
    temperature = 0.2,
    timeoutMs = 60_000,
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
  }

  async chatJson({ system, user }) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    let response;
    try {
      response = await this.fetchImpl(this.endpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${this.apiKey}`,
        },
        body: JSON.stringify({
          model: this.model,
          temperature: this.temperature,
          max_tokens: 3000,
          messages: [
            { role: "system", content: system },
            { role: "user", content: user },
          ],
          ...(this.jsonMode ? { response_format: { type: "json_object" } } : {}),
        }),
        signal: controller.signal,
      });
    } catch (error) {
      throw new ProviderError(`LLM request failed: ${error.message}`);
    } finally {
      clearTimeout(timer);
    }

    if (!response.ok) {
      const body = await response.text().catch(() => "");
      throw new ProviderError(`LLM HTTP ${response.status}`, {
        status: response.status,
        body: body.slice(0, 500),
      });
    }

    const payload = await response.json().catch((error) => {
      throw new ProviderError(`LLM response is not JSON: ${error.message}`);
    });
    const content = payload?.choices?.[0]?.message?.content;
    if (typeof content !== "string" || content.trim() === "") {
      throw new ProviderError("LLM response is missing choices[0].message.content");
    }
    return parseJsonContent(content);
  }

  async parseRfq(input) {
    const prompt = rfqPrompt(input);
    const parsed = await this.chatJson(prompt);
    return validateRfq(parsed);
  }

  async collectQuotes(rfq) {
    const prompt = quotesPrompt(rfq);
    const parsed = await this.chatJson(prompt);
    const quotes = Array.isArray(parsed) ? parsed : parsed?.quotes;
    return validateQuotes(quotes, rfq);
  }

  async negotiate(rfq, quote, ranked) {
    const prompt = negotiationPrompt(rfq, quote, ranked);
    const parsed = await this.chatJson(prompt);
    return validateNegotiation(parsed, quote);
  }
}
