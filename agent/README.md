# Ponte Trade Agent (M2)

The M2 agent turns a Brazilian buyer's natural-language request into a draft purchase order:

```
buyer text
  -> structured RFQ
  -> 3 supplier quotes
  -> landed-cost comparison (Brazil import model)
  -> one negotiation round with the lowest landed-cost supplier
  -> draft PO with 30/60/10 milestones and a 10% supplier bond
```

It is a zero-dependency Node.js service (`node >= 20`). There is no build step and no `npm install` required for the mock pipeline.

## Quick start

From the repository root:

```bash
node --test agent/test/*.test.mjs
node agent/src/cli.mjs --pretty
```

The second command reads `agent/fixtures/buyer-request.txt`, runs the mock provider, and prints the full RFQ / quotes / ranking / negotiation / PO JSON. A summary goes to stderr.

Write the result to a file:

```bash
node agent/src/cli.mjs --pretty --out agent/examples/sample-output.json
```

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
- `status: "DRAFT"` and `onchain.escrow: null` until M3/M4 wiring.

The on-chain `TradeEscrow` stores `termsHash` as an opaque `bytes32`; SHA-256 is fine for the off-chain PO, but the M3 wiring must use the same canonicalization when it compares hashes.

## Files

```
agent/
├── src/
│   ├── cli.mjs                 # command line entry
│   ├── pipeline.mjs            # RFQ -> quotes -> rank -> negotiate -> PO
│   ├── landedCost.mjs          # Brazil import math + ranking
│   ├── po.mjs                  # milestone split, terms hash, PO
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
│   ├── rfq.json
│   ├── quotes.json
│   ├── negotiation.json
│   └── tax-profile.json
├── examples/
│   ├── sample-output.json      # mock sample
│   └── live-sample-output.json # hy4-flash live sample
└── test/                       # 23 node:test tests
```

## Tests

```bash
node --test agent/test/*.test.mjs
```

Coverage includes:

- exact landed-cost fixture values and ICMS gross-up;
- ranking by landed unit cost;
- schema rejection of zero quantity, missing NCM, duplicate quotes, bad MOQ, broken milestone sums;
- mock pipeline determinism and terms-hash stability;
- negotiation acceptance only on a strict price drop;
- live provider missing credentials / HTTP 500 / invalid JSON / network failure — all surface, no fallback;
- OpenAI-compatible request shape and markdown-fence stripping.

## M2 limits

- The mock provider ignores the buyer text; it is a deterministic fixture, not an NL parser.
- No real supplier APIs, no freight Forwarder API, no customs API.
- No on-chain transactions. M3 adds the `DisputeModule` and attestation signing; M4 adds the frontend and Sepolia deployment.
- The tax profile is a single fixture; multi-NCM and special regimes are later work.
