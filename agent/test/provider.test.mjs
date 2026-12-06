import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  createProvider,
  HttpProvider,
  ProviderConfigError,
  ProviderError,
} from "../src/providers/index.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const fixtures = path.join(here, "..", "fixtures");
const rfq = JSON.parse(fs.readFileSync(path.join(fixtures, "rfq.json"), "utf8"));
const quotes = JSON.parse(fs.readFileSync(path.join(fixtures, "quotes.json"), "utf8"));
const negotiation = JSON.parse(fs.readFileSync(path.join(fixtures, "negotiation.json"), "utf8"));

function fakeResponse(body, { ok = true, status = 200 } = {}) {
  return {
    ok,
    status,
    json: async () => body,
    text: async () => JSON.stringify(body),
  };
}

function chatResponse(content) {
  return fakeResponse({
    choices: [{ message: { content: typeof content === "string" ? content : JSON.stringify(content) } }],
  });
}

test("mock mode returns fixtures", async () => {
  const provider = createProvider({ mode: "mock", fixturesDir: fixtures });
  assert.equal(provider.mode, "mock");
  assert.deepEqual(await provider.parseRfq("anything"), rfq);
  assert.equal((await provider.collectQuotes(rfq)).length, 3);
  assert.equal((await provider.negotiate(rfq, quotes[1], [])).counterQuote.unitPriceUsd, 11.1);
});

test("live mode requires base URL and key", () => {
  assert.throws(
    () => createProvider({ mode: "live", env: {} }),
    (error) => error instanceof ProviderConfigError && /LLM_BASE_URL/.test(error.message),
  );
  assert.throws(
    () => createProvider({ mode: "live", env: { LLM_BASE_URL: "https://api.example.com/v1" } }),
    (error) => error instanceof ProviderConfigError && /LLM_API_KEY/.test(error.message),
  );
});

test("live provider parses RFQ, quotes and negotiation JSON", async () => {
  let lastRequest;
  const fetchImpl = async (url, init) => {
    lastRequest = { url, body: JSON.parse(init.body) };
    const prompt = lastRequest.body.messages[1].content;
    if (prompt.includes("Buyer message:")) return chatResponse(rfq);
    if (prompt.includes("Return exactly three quotes")) return chatResponse({ quotes });
    if (prompt.includes("One negotiation round only.")) return chatResponse(negotiation);
    throw new Error("unexpected prompt");
  };

  const provider = createProvider({
    mode: "live",
    env: {
      LLM_BASE_URL: "https://api.example.com/v1",
      LLM_API_KEY: "test-key",
      LLM_MODEL: "hy4-flash",
      LLM_STREAM: "false",
    },
    fetchImpl,
  });

  assert.equal(provider.mode, "live");
  assert.deepEqual(await provider.parseRfq("buyer text"), rfq);
  assert.equal((await provider.collectQuotes(rfq)).length, 3);
  assert.equal((await provider.negotiate(rfq, quotes[1], [])).counterQuote.unitPriceUsd, 11.1);
  assert.equal(lastRequest.url, "https://api.example.com/v1/chat/completions");
  assert.equal(lastRequest.body.model, "hy4-flash");
  assert.equal(lastRequest.body.thinking.type, "disabled");
  assert.equal(lastRequest.body.reasoning_effort, "no_think");
});

test("live provider strips markdown fences", async () => {
  const provider = createProvider({
    mode: "live",
    env: { LLM_BASE_URL: "https://api.example.com/v1", LLM_API_KEY: "k", LLM_STREAM: "false" },
    fetchImpl: async () => chatResponse("```json\n" + JSON.stringify(rfq) + "\n```"),
  });
  assert.deepEqual(await provider.parseRfq("buyer"), rfq);
});

test("live provider normalizes an omitted NCM to NOT_INFORMED", async () => {
  const noNcm = structuredClone(rfq);
  delete noNcm.product.ncm;
  const provider = createProvider({
    mode: "live",
    env: { LLM_BASE_URL: "https://api.example.com/v1", LLM_API_KEY: "k", LLM_STREAM: "false" },
    fetchImpl: async () => chatResponse(noNcm),
  });
  assert.equal((await provider.parseRfq("buyer")).product.ncm, "NOT_INFORMED");
});

test("invalid JSON and HTTP errors surface, with no fallback", async () => {
  const badJson = createProvider({
    mode: "live",
    env: { LLM_BASE_URL: "https://api.example.com/v1", LLM_API_KEY: "k", LLM_STREAM: "false" },
    fetchImpl: async () => chatResponse("not json at all"),
  });
  await assert.rejects(() => badJson.parseRfq("buyer"), ProviderError);

  const http500 = createProvider({
    mode: "live",
    env: { LLM_BASE_URL: "https://api.example.com/v1", LLM_API_KEY: "k", LLM_STREAM: "false" },
    fetchImpl: async () => fakeResponse({ error: "boom" }, { ok: false, status: 500 }),
  });
  await assert.rejects(
    () => http500.parseRfq("buyer"),
    (error) => error instanceof ProviderError && error.status === 500,
  );

  const network = createProvider({
    mode: "live",
    env: { LLM_BASE_URL: "https://api.example.com/v1", LLM_API_KEY: "k", LLM_STREAM: "false" },
    fetchImpl: async () => {
      throw new Error("network down");
    },
  });
  await assert.rejects(() => network.parseRfq("buyer"), /LLM request failed/);
});

test("streaming provider assembles SSE content", async () => {
  const sse = new Response(
    'data: {"choices":[{"delta":{"content":"{\\"ok\\":true}"}}]}\n\n' +
      'data: {"choices":[{"delta":{"content":""}}]}\n\n' +
      "data: [DONE]\n\n",
    { status: 200, headers: { "content-type": "text/event-stream" } },
  );
  const provider = new HttpProvider({
    baseUrl: "https://api.example.com/v1",
    apiKey: "k",
    stream: true,
    fetchImpl: async () => sse,
  });
  assert.deepEqual(await provider.chatJson({ system: "s", user: "u" }), { ok: true });
});
