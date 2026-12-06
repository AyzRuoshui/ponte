import path from "node:path";
import { agentRoot } from "../env.mjs";
import { HttpProvider, ProviderConfigError, ProviderError } from "./http.mjs";
import { MockProvider } from "./mock.mjs";

/**
 * Build a provider from configuration. `live` never silently falls back.
 */
export function createProvider({
  mode = process.env.LLM_MODE || "mock",
  env = process.env,
  fixturesDir = path.join(agentRoot, "fixtures"),
  rfqFixture = null,
  fetchImpl = globalThis.fetch,
} = {}) {
  const normalized = String(mode).toLowerCase();
  if (normalized === "mock") {
    return new MockProvider({ fixturesDir, ...(rfqFixture ? { rfqFixture } : {}) });
  }
  if (normalized === "live") {
    if (!env.LLM_BASE_URL) throw new ProviderConfigError("LLM_BASE_URL is required in live mode");
    if (!env.LLM_API_KEY) throw new ProviderConfigError("LLM_API_KEY is required in live mode");
    return new HttpProvider({
      baseUrl: env.LLM_BASE_URL,
      apiKey: env.LLM_API_KEY,
      model: env.LLM_MODEL || "hy4-flash",
      fetchImpl,
      jsonMode: String(env.LLM_JSON_MODE ?? "true") !== "false",
      temperature: Number(env.LLM_TEMPERATURE ?? 0.2),
      timeoutMs: Number(env.LLM_TIMEOUT_MS ?? 60_000),
      thinking: env.LLM_THINKING || "disabled",
      maxTokens: Number(env.LLM_MAX_TOKENS ?? 8_000),
      reasoningEffort: env.LLM_REASONING_EFFORT || "no_think",
      stream: String(env.LLM_STREAM ?? "true") === "true",
    });
  }
  throw new ProviderConfigError(`unknown LLM_MODE "${mode}" (expected mock or live)`);
}

export { HttpProvider, MockProvider, ProviderConfigError, ProviderError };
