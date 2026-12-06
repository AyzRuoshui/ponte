// Verify a Ponte document bundle.
// Usage: node agent/src/verify-bundle.mjs <bundle.json>

import fs from "node:fs";
import path from "node:path";

import { verifyBundle } from "./bundle.mjs";

const file = process.argv[2];
if (!file) {
  console.error("usage: node agent/src/verify-bundle.mjs <bundle.json>");
  process.exitCode = 1;
} else {
  const bundle = JSON.parse(fs.readFileSync(path.resolve(file), "utf8"));
  const result = verifyBundle(bundle);
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
  if (!result.valid) process.exitCode = 1;
}
