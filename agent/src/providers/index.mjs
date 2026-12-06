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
  fetchImpl = globalThis.fetch,
} = {}) {
  const normalized = String(mode).toLowerCase();
  if (normalized === "mock") {
    return new MockProvider({ fixturesDir });
  }
  if (normalized === "live") {
    if (!env.LLM_BASE_URL) throw new ProviderConfigError("LLM_BASE_URL is required in live mode");
    if (!env.LLM_API_KEY) throw new ProviderConfigError("LLM_API_KEY is required in live mode");
    return new HttpProvider({
      baseUrl: env.LLM_BASE_URL,
      apiKey: env.LLM_API_KEY,
      model: env.LLM_MODEL || "deepseek-v4.1-flash",
      fetchImpl,
      jsonMode: String(env.LLM_JSON_MODE ?? "true") !== "false",
      temperature: Number(env.LLM_TEMPERATURE ?? 0.2),
      timeoutMs: Number(env.LLM_TIMEOUT_MS ?? 60_000),
    });
  }
  throw new ProviderConfigError(`unknown LLM_MODE "${mode}" (expected mock or live)`);
}

export { HttpProvider, MockProvider, ProviderConfigError, ProviderError };
