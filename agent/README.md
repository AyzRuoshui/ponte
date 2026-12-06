# Ponte Trade Agent (M4)

The agent turns a Brazilian buyer's natural-language request into a draft purchase order:

```
buyer text
  -> structured RFQ
  -> [NCM recommendation + human confirmation when NCM is missing]
  -> 3 supplier quotes
  -> landed-cost comparison (Brazil import model)
  -> one negotiation round with the lowest landed-cost supplier
  -> draft PO with 30/60/10 milestones and a 10% supplier bond
  -> canonical document bundle (RFQ + quotes + negotiation + PO + milestone states)
```

It is a Node.js service (`node >= 20`). The mock pipeline needs no external services; the attestation service uses `viem` for EIP-712 signing (`npm install --prefix agent`).

## Quick start

From the repository root:

```bash
npm install --prefix agent
node --test agent/test/*.test.mjs
node agent/src/cli.mjs --pretty
```

The second command reads `agent/fixtures/buyer-request.txt`, runs the mock provider, and prints the full RFQ / quotes / ranking / negotiation / PO / bundle JSON. A summary goes to stderr.

Write the result and bundle to files:

```bash
node agent/src/cli.mjs --pretty --out agent/examples/sample-output.json --bundle-out /tmp/bundle.json
node agent/src/verify-bundle.mjs /tmp/bundle.json
```

### Missing NCM: recommend, stop, confirm

With `--rfq-fixture agent/fixtures/rfq-no-ncm.json`, the mock provider returns an RFQ whose NCM is `NOT_INFORMED`. The pipeline stops before quotes and landed cost:

```bash
node agent/src/cli.mjs --rfq-fixture agent/fixtures/rfq-no-ncm.json --out /tmp/await.json
# prints up to three candidates, status AWAITING_NCM_CONFIRMATION

node agent/src/cli.mjs --resume /tmp/await.json --confirm-ncm 9405.11.00 \
  --out /tmp/resume.json --bundle-out /tmp/resume-bundle.json
```

`--resume` reuses the exact RFQ from the first run; it does not re-parse the buyer text. The confirmed code must be one of the proposed candidates. The confirmation record (code, rationale, confidence, evidence, timestamp, `confirmedBy: "human"`) is carried into the PO and the bundle.

## Providers

| Mode | Behavior |
| --- | --- |
| `mock` (default) | Reads deterministic fixtures from `agent/fixtures/`. It does **not** parse the buyer text with heuristics. It exists so the pipeline, landed-cost math, negotiation, and PO can be tested without an LLM. |
| `live` | Calls an OpenAI-compatible `/chat/completions` endpoint. Requires `LLM_BASE_URL` and `LLM_API_KEY`; model defaults to `hy4-flash`. |

**No fallback:** if `live` is selected and the API fails, returns invalid JSON, or lacks credentials, the pipeline throws. It never silently falls back to `mock` or a rule engine.

Live configuration (M3):

```bash
export LLM_MODE=live
export LLM_BASE_URL=https://your-gateway.example/v1
export LLM_API_KEY=...          # never commit
export LLM_MODEL=hy4-flash
export LLM_STREAM=true
export LLM_REASONING_EFFORT=no_think
export LLM_MAX_TOKENS=8000
export LLM_TIMEOUT_MS=180000
export LLM_THINKING=disabled
node agent/src/cli.mjs --input agent/fixtures/buyer-request-ncm.txt --pretty
```

For the full human-confirmation path, use `--input agent/fixtures/buyer-request-no-ncm.txt`, save the `AWAITING_NCM_CONFIRMATION` output, then `--resume <file> --confirm-ncm <candidate>`.

The CLI loads the repository-root `.env` (ignored by git) and lets existing environment variables win. `LLM_JSON_MODE=false` disables `response_format: json_object` if the gateway does not support it. `LLM_THINKING=disabled` (default) and `LLM_REASONING_EFFORT=no_think` turn off `hy4-flash` deep thinking; `LLM_THINKING=none` omits the field for gateways that reject it. `LLM_STREAM=true` uses SSE so a slow upstream does not hit the gateway's 60s non-streaming timeout. `LLM_MAX_TOKENS=8000` leaves room for the JSON answer. These are inference settings, not a rule-engine fallback. The live sample was produced through the user's `winetoken` gateway; see `agent/examples/live-sample-output.json`.

## Landed-cost model

All quote inputs are USD. The calculator converts at `fxUsdBrl` and returns both USD and BRL:

```
CIF = FOB goods + origin charges + freight + insurance
II = CIF * importDutyRate
IPI = (CIF + II) * ipiRate
ICMS base = (CIF + II + IPI + fixed fees) / (1 - icmsRate)
ICMS = ICMS base * icmsRate
AFRMM = freight * fx * afrmmRate
bank spread = CIF * bankSpreadRate
landed total = CIF + II + IPI + ICMS + AFRMM + fixed fees + bank spread
```

The default profile in `agent/fixtures/tax-profile.json` is a **mock** for NCM `9405.11.00` (LED panel): 16% II, 5% IPI, 18% ICMS, 8% AFRMM, Siscomex/THD/handling fees, 2% bank spread, USD/BRL 5.42. It is not tax advice. Real rates and special regimes must be confirmed with a Brazilian customs broker.

Ranking is by **landed unit cost first**; lead time and supplier rating are deterministic tie-breakers. A separate advisory `score` is included for the UI (85% landed price, 10% lead time, 5% rating), but it does not override the landed-cost decision rule.

## Negotiation and PO

One round only. The mock returns a revised quote with a 3% unit discount and a lower deposit. `chooseFinalQuote` accepts the counterquote only if its unit price is strictly lower; otherwise the original quote is kept.

The PO uses:

- 30% deposit / 60% against B/L copy / 10% on arrival;
- 10% supplier performance bond;
- 1–5 milestone math with the last milestone absorbing rounding;
- a canonical JSON terms object, SHA-256 `termsHash`, and `ipfs://` terms URI placeholder;
- `status: "DRAFT"` and `onchain.escrow: null` in the off-chain draft; M4 deployed `DisputeModule` and wired it to the live `TradeEscrow` on Arbitrum Sepolia.

The on-chain `TradeEscrow` stores `termsHash` as an opaque `bytes32`; SHA-256 is fine for the off-chain PO, but the M3 wiring must use the same canonicalization when it compares hashes.

## Document bundle

`buildBundle(result)` creates a canonical JSON bundle with:

- `version: "1.0"` and `createdAt`;
- the exact `rfq`, three `quotes`, `negotiation` and `po`;
- a milestone state snapshot (`PENDING` by default);
- `termsHash` copied from `po.termsHash` and re-checked against `computeTermsHash(po.terms)`;
- `bundleHash = 0x + SHA-256(stableStringify(bundle without bundleHash))`.

The bundle does not invent a second terms hash: `bundle.termsHash` must equal `po.termsHash`, which is the value `TradeEscrow` stores as an opaque `bytes32`. `verifyBundle` recomputes both hashes and reports tampering. `agent/src/verify-bundle.mjs` is the CLI checker used in the milestone report.

## Attestation service (M3-B)

`agent/src/attestation.mjs` implements the same EIP-712 domain and type as `TradeEscrow`:

```
DocumentAttestation(uint256 tradeId, uint256 milestoneIndex, bytes32 bundleHash,
                    uint8 confidence, uint64 expiry, uint256 nonce)
domain: EIP712("Ponte", "1"), chainId, verifyingContract
```

It exposes `signAttestation`, `verifyAttestation`, `recoverAttestationSigner`, and `signBundleAttestation` (reads `bundle.bundleHash`). The HTTP wrapper:

```bash
export ATTESTOR_PRIVATE_KEY=...            # only in .env, never in git
export ATTESTATION_VERIFYING_CONTRACT=0xe87257A688EB7B66908230710945681b5D1ff65d
export ATTESTATION_TOKEN=...               # optional shared secret
node agent/src/attestation-server.mjs
```

Routes: `GET /health`, `POST /sign`, `POST /verify`. If `ATTESTATION_TOKEN` is set, send `x-ponte-token`. The service returns the signer address, signature and digest; it never returns the private key. `test/attestation.test.mjs` covers sign/verify, tampering, wrong signer, deterministic digest and the HTTP routes; `test/Attestation.t.sol` checks the Solidity digest formula.

## Files

```
agent/
├── src/
│   ├── cli.mjs                 # command line entry (NCM stop/resume, bundle output)
│   ├── pipeline.mjs            # RFQ -> NCM gate -> quotes -> rank -> negotiate -> PO -> bundle
│   ├── ncm.mjs                 # NCM normalization, human selection, confirmation record
│   ├── landedCost.mjs          # Brazil import math + ranking
│   ├── po.mjs                  # milestone split, canonical terms hash, PO
│   ├── bundle.mjs              # canonical document bundle + verification
│   ├── verify-bundle.mjs       # bundle CLI verifier
│   ├── attestation.mjs         # EIP-712 signing/verification helpers
│   ├── attestation-server.mjs  # HTTP sign/verify service
│   ├── prompts.mjs             # live LLM prompts and JSON schemas
│   ├── schema.mjs              # runtime validation
│   ├── env.mjs                 # minimal .env loader
│   └── providers/
│       ├── mock.mjs            # fixture provider
│       ├── http.mjs            # streaming OpenAI-compatible provider
│       └── index.mjs           # provider factory, no fallback
├── fixtures/
│   ├── buyer-request.txt
│   ├── buyer-request-ncm.txt
│   ├── buyer-request-no-ncm.txt
│   ├── rfq-no-ncm.json
│   ├── ncm-recommendations.json
│   ├── rfq.json
│   ├── quotes.json
│   ├── negotiation.json
│   └── tax-profile.json
├── examples/
│   ├── sample-output.json      # mock sample
│   ├── live-sample-output.json # M3-A hy4-flash live sample
│   ├── m3b-live-await.json     # M3-B live: no NCM, awaiting human confirmation
│   ├── m3b-live-output.json    # M3-B live: confirmed NCM -> PO + bundle
│   ├── m3b-live-bundle.json    # M3-B canonical bundle (verified)
│   ├── m4-live-await.json      # M4 live: AWAITING_NCM_CONFIRMATION
│   ├── m4-live-output.json     # M4 live: confirmed NCM -> PO + bundle
│   ├── m4-live-bundle.json     # M4 live: canonical bundle
│   └── m4-live-verify.json     # M4 live: verify-bundle output (valid: true)
└── test/                       # 44 node:test tests (M3-B)
```

## Tests

```bash
node --test agent/test/*.test.mjs
```

Coverage includes:

- exact landed-cost fixture values and ICMS gross-up;
- ranking by landed unit cost;
- schema rejection of zero quantity, missing NCM, duplicate quotes, bad MOQ, broken milestone sums;
- NCM normalization, candidate cap/dedupe, stop-before-quotes, human confirmation, out-of-list rejection;
- mock pipeline determinism and terms-hash stability;
- bundle termsHash/bundleHash recomputation, deterministic output and tamper detection;
- EIP-712 sign/verify, tamper rejection, wrong signer, domain separation and HTTP service routes;
- negotiation acceptance only on a strict price drop;
- live provider missing credentials / HTTP 500 / invalid JSON / network failure — all surface, no fallback;
- OpenAI-compatible request shape and markdown-fence stripping.

## M3-B limits

- The mock provider ignores the buyer text; it is a deterministic fixture, not an NL parser.
- No real supplier APIs, no freight forwarder API, no customs API.
- NCM candidates are advisory. The agent never selects one; a human must confirm and a customs broker must validate before filing.
- `DisputeModule` is tested locally but not deployed to Sepolia in this milestone; `script/DeployDisputeModule.s.sol` is ready when a module address is needed.
- The tax profile is a single fixture; multi-NCM and special regimes are later work.
