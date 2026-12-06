#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { loadEnv, agentRoot } from "./env.mjs";
import { runPipeline } from "./pipeline.mjs";
import { createProvider } from "./providers/index.mjs";

function usage() {
  return `Ponte Trade agent (M2)

Usage:
  node agent/src/cli.mjs --input <buyer-request.txt> [options]
  node agent/src/cli.mjs --text "Preciso comprar ..." [options]

Options:
  --input <path>       Buyer request file
  --text <string>      Buyer request as inline text
  --mode <mock|live>   Provider mode (default: LLM_MODE or mock)
  --tax-profile <path> Brazil tax profile JSON (default: fixtures/tax-profile.json)
  --out <path>         Write full JSON result to a file
  --pretty             Pretty-print JSON
  --sequence <n>       PO sequence number (default: 1)
  --debug              Print stack traces on error
  --help               Show this help

Live mode requires LLM_BASE_URL, LLM_API_KEY, LLM_MODEL (default deepseek-v4.1-flash).
There is no rule-engine fallback: a live failure is reported as an error.
`;
}

function parseArgs(argv) {
  const args = { pretty: false, sequence: 1, debug: false };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`missing value for ${arg}`);
      i += 1;
      return argv[i];
    };
    switch (arg) {
      case "--input":
        args.input = next();
        break;
      case "--text":
        args.text = next();
        break;
      case "--mode":
        args.mode = next();
        break;
      case "--tax-profile":
        args.taxProfile = next();
        break;
      case "--out":
        args.out = next();
        break;
      case "--sequence":
        args.sequence = Number(next());
        break;
      case "--pretty":
        args.pretty = true;
        break;
      case "--debug":
        args.debug = true;
        break;
      case "--help":
      case "-h":
        args.help = true;
        break;
      default:
        throw new Error(`unknown argument: ${arg}`);
    }
  }
  return args;
}

function readInput(args) {
  if (args.text) return args.text;
  const file = args.input
    ? path.resolve(args.input)
    : path.join(agentRoot, "fixtures", "buyer-request.txt");
  return fs.readFileSync(file, "utf8");
}

function readTaxProfile(args) {
  const file = args.taxProfile
    ? path.resolve(args.taxProfile)
    : path.join(agentRoot, "fixtures", "tax-profile.json");
  return JSON.parse(fs.readFileSync(file, "utf8"));
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) {
    process.stdout.write(usage());
    return;
  }
  if (!Number.isInteger(args.sequence) || args.sequence < 1) {
    throw new Error("--sequence must be a positive integer");
  }

  loadEnv();
  const mode = args.mode || process.env.LLM_MODE || "mock";
  const input = readInput(args);
  const taxProfile = readTaxProfile(args);
  const provider = createProvider({ mode });

  const result = await runPipeline({
    input,
    provider,
    taxProfile,
    sequence: args.sequence,
  });

  const output = args.pretty ? JSON.stringify(result, null, 2) : JSON.stringify(result);
  if (args.out) {
    const outPath = path.resolve(args.out);
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, `${output}\n`);
    process.stderr.write(`wrote ${outPath}\n`);
  } else {
    process.stdout.write(`${output}\n`);
  }

  const { rfq, ranked, negotiation, po } = result;
  process.stderr.write(
    [
      `provider: ${provider.mode}`,
      `rfq: ${rfq.rfqId} — ${rfq.product.quantity} x ${rfq.product.name}`,
      `quotes: ${ranked.length}; winner: ${ranked[0].quote.quoteId} (${ranked[0].quote.supplier.name})`,
      `negotiation: ${negotiation.accepted ? "accepted" : "kept original"} -> ${negotiation.finalQuoteId}`,
      `po: ${po.poNumber}; total US$ ${po.totalUsd}; landed unit US$ ${po.landedCost?.landedUnitUsd ?? "n/a"}`,
    ].join("\n") + "\n",
  );
}

main().catch((error) => {
  const debug = process.argv.includes("--debug");
  process.stderr.write(`error: ${error.message}\n`);
  if (debug && error.stack) process.stderr.write(`${error.stack}\n`);
  process.exitCode = 1;
});
