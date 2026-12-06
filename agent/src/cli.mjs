#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { loadEnv, agentRoot } from "./env.mjs";
import { runPipeline } from "./pipeline.mjs";
import { createProvider } from "./providers/index.mjs";

function usage() {
  return `Ponte Trade agent (M3-B)

Usage:
  node agent/src/cli.mjs --input <buyer-request.txt> [options]
  node agent/src/cli.mjs --text "Preciso comprar ..." [options]

Options:
  --input <path>       Buyer request file
  --text <string>      Buyer request as inline text
  --mode <mock|live>   Provider mode (default: LLM_MODE or mock)
  --tax-profile <path> Brazil tax profile JSON (default: fixtures/tax-profile.json)
  --rfq-fixture <path> Mock RFQ fixture (default: fixtures/rfq.json)
  --confirm-ncm <code> Human-confirmed NCM; continues landed cost
  --ncm-recommendation <path> Prior output JSON containing ncmRecommendation
  --resume <path>      Resume from an AWAITING_NCM_CONFIRMATION result
  --out <path>         Write full JSON result to a file
  --bundle-out <path>  Write the canonical document bundle to a file
  --pretty             Pretty-print JSON
  --sequence <n>       PO sequence number (default: 1)
  --debug              Print stack traces on error
  --help               Show this help

Without a usable NCM, the command stops at AWAITING_NCM_CONFIRMATION and
prints up to three candidates. Re-run with --confirm-ncm to continue.
Live mode requires LLM_BASE_URL, LLM_API_KEY, LLM_MODEL (default hy4-flash).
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
      case "--rfq-fixture":
        args.rfqFixture = next();
        break;
      case "--confirm-ncm":
        args.confirmNcm = next();
        break;
      case "--ncm-recommendation":
        args.ncmRecommendation = next();
        break;
      case "--resume":
        args.resume = next();
        break;
      case "--out":
        args.out = next();
        break;
      case "--bundle-out":
        args.bundleOut = next();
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

function readNcmRecommendation(args) {
  if (!args.ncmRecommendation) return null;
  const file = path.resolve(args.ncmRecommendation);
  const parsed = JSON.parse(fs.readFileSync(file, "utf8"));
  return parsed.ncmRecommendation || parsed;
}

function readResume(args) {
  if (!args.resume) return null;
  const file = path.resolve(args.resume);
  const parsed = JSON.parse(fs.readFileSync(file, "utf8"));
  if (!parsed.rfq || !parsed.rfq.rfqId) throw new Error("--resume file must contain a pipeline result with rfq");
  return parsed;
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
  const resumed = readResume(args);
  if (resumed?.status === "AWAITING_NCM_CONFIRMATION" && !args.confirmNcm) {
    throw new Error("--resume requires --confirm-ncm <code> for an AWAITING_NCM_CONFIRMATION result");
  }
  const input = resumed ? "" : readInput(args);
  const taxProfile = readTaxProfile(args);
  const ncmRecommendation = readNcmRecommendation(args) || resumed?.ncmRecommendation || null;
  const provider = createProvider({ mode, rfqFixture: args.rfqFixture || null });

  const result = await runPipeline({
    input,
    rfq: resumed?.rfq || null,
    provider,
    taxProfile,
    sequence: args.sequence,
    confirmedNcm: args.confirmNcm || null,
    ncmRecommendation,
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

  if (args.bundleOut && result.bundle) {
    const bundlePath = path.resolve(args.bundleOut);
    fs.mkdirSync(path.dirname(bundlePath), { recursive: true });
    fs.writeFileSync(bundlePath, `${JSON.stringify(result.bundle, null, 2)}\n`);
    process.stderr.write(`wrote bundle ${bundlePath} (${result.bundle.bundleHash})\n`);
  }

  if (result.status === "AWAITING_NCM_CONFIRMATION") {
    const candidates = result.ncmRecommendation.candidates
      .map((candidate) => `  - ${candidate.code} (confidence ${candidate.confidence}): ${candidate.rationale}`)
      .join("\n");
    process.stderr.write(
      [
        `provider: ${provider.mode}`,
        `rfq: ${result.rfq.rfqId} — ${result.rfq.product.quantity} x ${result.rfq.product.name}`,
        "NCM is missing. Human confirmation required; no landed cost or PO was generated.",
        candidates,
        "Re-run with --confirm-ncm <code> (and optionally --ncm-recommendation <this-output.json>).",
      ].join("\n") + "\n",
    );
    return;
  }

  const { rfq, ranked, negotiation, po } = result;
  process.stderr.write(
    [
      `provider: ${provider.mode}`,
      `rfq: ${rfq.rfqId} — ${rfq.product.quantity} x ${rfq.product.name}`,
      `ncm: ${rfq.product.ncm} (${result.ncmConfirmation ? "human-confirmed" : "from RFQ"})`,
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
