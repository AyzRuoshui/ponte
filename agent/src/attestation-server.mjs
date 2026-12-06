// Minimal HTTP wrapper around the EIP-712 attestation signer/verifier.
//
// Run:
//   node src/attestation-server.mjs
// Required env:
//   ATTESTOR_PRIVATE_KEY (or PRIVATE_KEY), ATTESTATION_VERIFYING_CONTRACT
// Optional env:
//   ATTESTATION_CHAIN_ID=421614, ATTESTATION_HOST=127.0.0.1,
//   ATTESTATION_PORT=8787, ATTESTATION_TOKEN=<shared secret>

import { createServer } from "node:http";
import { pathToFileURL } from "node:url";
import { privateKeyToAccount } from "viem/accounts";

import {
  attestationDomain,
  buildAttestation,
  recoverAttestationSigner,
  serializeAttestation,
  signAttestation,
  verifyAttestation,
} from "./attestation.mjs";

const MAX_BODY_BYTES = 1_000_000;

function json(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
    "cache-control": "no-store",
  });
  res.end(body);
}

async function readJson(req) {
  let total = 0;
  const chunks = [];
  for await (const chunk of req) {
    total += chunk.length;
    if (total > MAX_BODY_BYTES) throw new Error("request body too large");
    chunks.push(chunk);
  }
  if (chunks.length === 0) return {};
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    throw new Error("request body must be valid JSON");
  }
}

function authorized(req, token) {
  if (!token) return true;
  return req.headers["x-ponte-token"] === token;
}

/**
 * Create (but do not start) the attestation HTTP service.
 * @returns {import("node:http").Server}
 */
export function createAttestationServer({
  privateKey,
  chainId = 421614,
  verifyingContract,
  token = "",
  host = "127.0.0.1",
  port = 8787,
} = {}) {
  if (!privateKey) throw new Error("ATTESTOR_PRIVATE_KEY (or PRIVATE_KEY) is required");
  if (!verifyingContract) throw new Error("ATTESTATION_VERIFYING_CONTRACT is required");

  const account = privateKeyToAccount(privateKey);
  const domain = attestationDomain({ chainId, verifyingContract });
  const state = { account, domain, host, port, token };

  const server = createServer(async (req, res) => {
    try {
      const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "localhost"}`);

      if (req.method === "GET" && url.pathname === "/health") {
        return json(res, 200, {
          ok: true,
          signer: state.account.address,
          domain: state.domain,
          service: "ponte-attestation",
        });
      }

      if (!authorized(req, state.token)) {
        return json(res, 401, { ok: false, error: "unauthorized" });
      }

      if (req.method === "POST" && url.pathname === "/sign") {
        const body = await readJson(req);
        const attestation = buildAttestation(body.attestation ?? body);
        const signed = await signAttestation({
          privateKey,
          attestation,
          domain: state.domain,
        });
        return json(res, 200, {
          ok: true,
          signer: signed.signer,
          signature: signed.signature,
          digest: signed.digest,
          domain: state.domain,
          attestation: signed.attestation,
        });
      }

      if (req.method === "POST" && url.pathname === "/verify") {
        const body = await readJson(req);
        const attestation = buildAttestation(body.attestation ?? body);
        if (typeof body.signature !== "string") throw new Error("signature is required");
        const expectedSigner = body.expectedSigner ?? state.account.address;
        const valid = await verifyAttestation({
          signature: body.signature,
          attestation,
          domain: state.domain,
          expectedSigner,
        });
        const recovered = await recoverAttestationSigner({
          signature: body.signature,
          attestation,
          domain: state.domain,
        });
        return json(res, 200, {
          ok: true,
          valid,
          recovered,
          expectedSigner,
          attestation: serializeAttestation(attestation),
        });
      }

      return json(res, 404, { ok: false, error: "not found" });
    } catch (error) {
      return json(res, 400, { ok: false, error: error instanceof Error ? error.message : "bad request" });
    }
  });

  server.requestTimeout = 30_000;
  server.headersTimeout = 35_000;
  return server;
}

export function startAttestationServer(options = {}) {
  const server = createAttestationServer(options);
  server.listen(options.port ?? 8787, options.host ?? "127.0.0.1", () => {
    const address = server.address();
    const port = typeof address === "object" && address ? address.port : options.port;
    console.log(`ponte-attestation listening on http://${options.host ?? "127.0.0.1"}:${port}`);
    console.log(`signer: ${privateKeyToAccount(options.privateKey).address}`);
  });
  return server;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const privateKey = process.env.ATTESTOR_PRIVATE_KEY || process.env.PRIVATE_KEY;
  const verifyingContract = process.env.ATTESTATION_VERIFYING_CONTRACT;
  if (!privateKey || !verifyingContract) {
    console.error("ATTESTOR_PRIVATE_KEY (or PRIVATE_KEY) and ATTESTATION_VERIFYING_CONTRACT are required");
    process.exitCode = 1;
  } else {
    startAttestationServer({
      privateKey,
      chainId: Number(process.env.ATTESTATION_CHAIN_ID || 421614),
      verifyingContract,
      token: process.env.ATTESTATION_TOKEN || "",
      host: process.env.ATTESTATION_HOST || "127.0.0.1",
      port: Number(process.env.ATTESTATION_PORT || 8787),
    });
  }
}
