import fs from "node:fs";
import path from "node:path";

/**
 * Fixture-driven provider for M2 development and demos.
 * It does not parse the buyer text with heuristics; it returns a known fixture.
 * That keeps the mock deterministic and avoids pretending a rule engine is an LLM.
 */
export class MockProvider {
  constructor({ fixturesDir }) {
    this.mode = "mock";
    this.fixturesDir = fixturesDir;
  }

  readFixture(name) {
    const file = path.join(this.fixturesDir, name);
    return JSON.parse(fs.readFileSync(file, "utf8"));
  }

  async parseRfq(_input) {
    return structuredClone(this.readFixture("rfq.json"));
  }

  async collectQuotes(_rfq) {
    return structuredClone(this.readFixture("quotes.json"));
  }

  async negotiate(_rfq, _quote, _ranked) {
    return structuredClone(this.readFixture("negotiation.json"));
  }
}
