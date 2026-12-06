import test from "node:test";
import assert from "node:assert/strict";
import { once } from "node:events";

import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";

import {
  attestationDigest,
  attestationDomain,
  buildAttestation,
  recoverAttestationSigner,
  serializeAttestation,
  signAttestation,
  signBundleAttestation,
  verifyAttestation,
} from "../src/attestation.mjs";
import { createAttestationServer } from "../src/attestation-server.mjs";

const VERIFYING_CONTRACT = "0x00000000000000000000000000000000000000A1";
const BUNDLE_HASH = `0x${"11".repeat(32)}`;

function domain(chainId = 421614) {
  return attestationDomain({ chainId, verifyingContract: VERIFYING_CONTRACT });
}

function payload(overrides = {}) {
  return buildAttestation({
    tradeId: "1",
    milestoneIndex: "0",
    bundleHash: BUNDLE_HASH,
    confidence: 91,
    expiry: "2000000000",
    nonce: "7",
    ...overrides,
  });
}

test("signAttestation produces a 65-byte signature that verifies", async () => {
  const privateKey = generatePrivateKey();
  const signer = privateKeyToAccount(privateKey).address;
  const signed = await signAttestation({ privateKey, attestation: payload(), domain: domain() });

  assert.equal(signed.signer, signer);
  assert.match(signed.signature, /^0x[0-9a-f]{130}$/);
  assert.match(signed.digest, /^0x[0-9a-f]{64}$/);
  assert.deepEqual(signed.attestation, serializeAttestation(payload()));
  assert.equal(
    await verifyAttestation({
      signature: signed.signature,
      attestation: payload(),
      domain: domain(),
      expectedSigner: signer,
    }),
    true,
  );
});

test("tampered payload and wrong expected signer do not verify", async () => {
  const privateKey = generatePrivateKey();
  const signed = await signAttestation({ privateKey, attestation: payload(), domain: domain() });

  assert.equal(
    await verifyAttestation({
      signature: signed.signature,
      attestation: payload({ confidence: 92 }),
      domain: domain(),
      expectedSigner: signed.signer,
    }),
    false,
  );
  assert.equal(
    await verifyAttestation({
      signature: signed.signature,
      attestation: payload(),
      domain: domain(),
      expectedSigner: "0x00000000000000000000000000000000000000B2",
    }),
    false,
  );
});

test("recoverAttestationSigner returns the signer and rejects malformed signatures", async () => {
  const privateKey = generatePrivateKey();
  const signed = await signAttestation({ privateKey, attestation: payload(), domain: domain() });

  assert.equal(
    await recoverAttestationSigner({
      signature: signed.signature,
      attestation: payload(),
      domain: domain(),
    }),
    signed.signer,
  );
  await assert.rejects(
    () => recoverAttestationSigner({ signature: "0x1234", attestation: payload(), domain: domain() }),
    /65-byte/,
  );
});

test("buildAttestation validates confidence, bundle hash and domain", () => {
  assert.throws(() => payload({ confidence: 101 }), /confidence/);
  assert.throws(() => payload({ confidence: -1 }), /confidence/);
  assert.throws(() => payload({ bundleHash: "0x1234" }), /bundleHash/);
  assert.throws(() => payload({ expiry: "0" }), /expiry/);
  assert.throws(() => attestationDomain({ chainId: 0, verifyingContract: VERIFYING_CONTRACT }), /chainId/);
});

test("attestationDigest is deterministic and domain-separated", async () => {
  const message = payload();
  const first = attestationDigest(message, domain());
  const second = attestationDigest(message, domain());
  const otherChain = attestationDigest(message, domain(421613));

  assert.equal(first, second);
  assert.notEqual(first, otherChain);
});

test("signBundleAttestation reads bundleHash from the bundle", async () => {
  const privateKey = generatePrivateKey();
  const signed = await signBundleAttestation({
    privateKey,
    bundle: { bundleHash: BUNDLE_HASH },
    tradeId: 1,
    milestoneIndex: 0,
    confidence: 85,
    expiry: 2_000_000_000,
    nonce: 1,
    chainId: 421614,
    verifyingContract: VERIFYING_CONTRACT,
  });
  assert.equal(signed.attestation.bundleHash, BUNDLE_HASH);
  assert.equal(
    await verifyAttestation({
      signature: signed.signature,
      attestation: payload({ confidence: 85, nonce: "1" }),
      domain: domain(),
      expectedSigner: signed.signer,
    }),
    true,
  );
});

test("attestation HTTP service signs, verifies and enforces its token", async () => {
  const privateKey = generatePrivateKey();
  const server = createAttestationServer({
    privateKey,
    chainId: 421614,
    verifyingContract: VERIFYING_CONTRACT,
    token: "test-token",
    host: "127.0.0.1",
    port: 0,
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const { port } = server.address();
  const base = `http://127.0.0.1:${port}`;

  try {
    const health = await fetch(`${base}/health`).then((response) => response.json());
    assert.equal(health.ok, true);
    assert.equal(health.signer, privateKeyToAccount(privateKey).address);

    const unauthorized = await fetch(`${base}/sign`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(serializeAttestation(payload())),
    });
    assert.equal(unauthorized.status, 401);

    const headers = { "content-type": "application/json", "x-ponte-token": "test-token" };
    const signed = await fetch(`${base}/sign`, {
      method: "POST",
      headers,
      body: JSON.stringify(serializeAttestation(payload())),
    }).then((response) => response.json());
    assert.equal(signed.ok, true);

    const verified = await fetch(`${base}/verify`, {
      method: "POST",
      headers,
      body: JSON.stringify({
        signature: signed.signature,
        attestation: signed.attestation,
        expectedSigner: signed.signer,
      }),
    }).then((response) => response.json());
    assert.equal(verified.ok, true);
    assert.equal(verified.valid, true);
    assert.equal(verified.recovered, signed.signer);
  } finally {
    server.close();
  }
});

test("documented EIP-712 vector matches the standard encoding", () => {
  const digest = attestationDigest(payload(), domain(421614));
  assert.equal(digest, "0xf7b17ed7275ee8cb040ab1355ee4bf58c8e365638a3c3c0f5ca1eeadae07bf85");
});
