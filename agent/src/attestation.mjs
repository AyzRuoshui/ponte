// Off-chain EIP-712 attestation helpers for Ponte Trade.
//
// The on-chain verifier in `TradeEscrow` uses the exact same domain, typehash
// and field order. Keeping this module dependency-light and explicit makes the
// signing service auditable and easy to cross-check against Solidity tests.

import { privateKeyToAccount } from "viem/accounts";
import { hashTypedData, recoverTypedDataAddress, verifyTypedData } from "viem";

export const ATTESTATION_DOMAIN_NAME = "Ponte";
export const ATTESTATION_DOMAIN_VERSION = "1";
export const ATTESTATION_PRIMARY_TYPE = "DocumentAttestation";

export const ATTESTATION_TYPES = Object.freeze({
  DocumentAttestation: Object.freeze([
    { name: "tradeId", type: "uint256" },
    { name: "milestoneIndex", type: "uint256" },
    { name: "bundleHash", type: "bytes32" },
    { name: "confidence", type: "uint8" },
    { name: "expiry", type: "uint64" },
    { name: "nonce", type: "uint256" },
  ]),
});

const UINT256_MAX = (1n << 256n) - 1n;
const UINT64_MAX = (1n << 64n) - 1n;

function parseBigInt(value, name) {
  if (typeof value === "bigint") {
    if (value < 0n || value > UINT256_MAX) throw new Error(`${name} out of uint256 range`);
    return value;
  }
  if (typeof value === "number") {
    if (!Number.isSafeInteger(value) || value < 0) throw new Error(`${name} must be a non-negative safe integer`);
    return BigInt(value);
  }
  if (typeof value === "string" && /^(0x[0-9a-fA-F]+|[0-9]+)$/.test(value.trim())) {
    const parsed = BigInt(value.trim());
    if (parsed < 0n || parsed > UINT256_MAX) throw new Error(`${name} out of uint256 range`);
    return parsed;
  }
  throw new Error(`${name} must be an integer, decimal string or 0x string`);
}

function parseAddress(value, name) {
  if (typeof value !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(value)) {
    throw new Error(`${name} must be a 20-byte hex address`);
  }
  return value;
}

function parseBytes32(value, name) {
  if (typeof value !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(value)) {
    throw new Error(`${name} must be a 32-byte hex string`);
  }
  return value;
}

/** Build the EIP-712 domain used by TradeEscrow. */
export function attestationDomain({ chainId, verifyingContract }) {
  const parsedChainId = Number(chainId);
  if (!Number.isSafeInteger(parsedChainId) || parsedChainId <= 0) {
    throw new Error("chainId must be a positive integer");
  }
  return Object.freeze({
    name: ATTESTATION_DOMAIN_NAME,
    version: ATTESTATION_DOMAIN_VERSION,
    chainId: parsedChainId,
    verifyingContract: parseAddress(verifyingContract, "verifyingContract"),
  });
}

/** Normalize and validate an attestation payload. */
export function buildAttestation(input) {
  if (!input || typeof input !== "object") throw new Error("attestation payload is required");

  const tradeId = parseBigInt(input.tradeId, "tradeId");
  const milestoneIndex = parseBigInt(input.milestoneIndex, "milestoneIndex");
  const bundleHash = parseBytes32(input.bundleHash, "bundleHash");
  const confidence = Number(input.confidence);
  const expiry = parseBigInt(input.expiry, "expiry");
  const nonce = parseBigInt(input.nonce, "nonce");

  if (!Number.isInteger(confidence) || confidence < 0 || confidence > 100) {
    throw new Error("confidence must be an integer between 0 and 100");
  }
  if (expiry <= 0n || expiry > UINT64_MAX) throw new Error("expiry must be a positive uint64");
  if (milestoneIndex > UINT256_MAX) throw new Error("milestoneIndex out of range");

  return Object.freeze({ tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce });
}

/** JSON-safe representation: all uint256/uint64 values become decimal strings. */
export function serializeAttestation(attestation) {
  return {
    tradeId: attestation.tradeId.toString(),
    milestoneIndex: attestation.milestoneIndex.toString(),
    bundleHash: attestation.bundleHash,
    confidence: attestation.confidence,
    expiry: attestation.expiry.toString(),
    nonce: attestation.nonce.toString(),
  };
}

export function attestationDigest(attestation, domain) {
  return hashTypedData({
    domain,
    types: ATTESTATION_TYPES,
    primaryType: ATTESTATION_PRIMARY_TYPE,
    message: attestation,
  });
}

/**
 * Sign an attestation with a local private key.
 * The private key is never returned or logged by this module.
 */
export async function signAttestation({ privateKey, attestation, domain }) {
  const normalized = buildAttestation(attestation);
  const account = privateKeyToAccount(privateKey);
  const signature = await account.signTypedData({
    domain,
    types: ATTESTATION_TYPES,
    primaryType: ATTESTATION_PRIMARY_TYPE,
    message: normalized,
  });
  return {
    signer: account.address,
    signature,
    digest: attestationDigest(normalized, domain),
    domain,
    attestation: serializeAttestation(normalized),
  };
}

/** Recover the signer address from a signature. */
export async function recoverAttestationSigner({ signature, attestation, domain }) {
  if (typeof signature !== "string" || !/^0x[0-9a-fA-F]{130}$/.test(signature)) {
    throw new Error("signature must be a 65-byte hex string");
  }
  return recoverTypedDataAddress({
    domain,
    types: ATTESTATION_TYPES,
    primaryType: ATTESTATION_PRIMARY_TYPE,
    message: buildAttestation(attestation),
    signature,
  });
}

/** Verify a signature against an expected signer. */
export async function verifyAttestation({ signature, attestation, domain, expectedSigner }) {
  const signer = await recoverAttestationSigner({ signature, attestation, domain });
  return signer.toLowerCase() === parseAddress(expectedSigner, "expectedSigner").toLowerCase();
}

/** Convenience helper for a bundle object that already carries `bundleHash`. */
export async function signBundleAttestation({
  privateKey,
  bundle,
  bundleHash,
  tradeId,
  milestoneIndex,
  confidence,
  expiry,
  nonce,
  chainId,
  verifyingContract,
}) {
  const hash = bundleHash ?? bundle?.bundleHash;
  if (!hash) throw new Error("bundleHash is required (pass bundle.bundleHash or bundleHash)");
  const domain = attestationDomain({ chainId, verifyingContract });
  const attestation = buildAttestation({
    tradeId,
    milestoneIndex,
    bundleHash: hash,
    confidence,
    expiry,
    nonce,
  });
  return signAttestation({ privateKey, attestation, domain });
}
