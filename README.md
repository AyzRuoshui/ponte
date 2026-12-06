# Ponte Trade

**Ponte Trade** is an AI-assisted, milestone-based trade escrow for Brazilian SMBs importing physical goods from China. It runs on Arbitrum and settles in a 6-decimal stablecoin (USDG on Arbitrum One, `MockUSDG` on Arbitrum Sepolia).

> External name: **Ponte Trade** (Portuguese "ponte" = bridge). The repository and Solidity contracts keep the short name `Ponte`.
>
> Status: **M4 — `DisputeModule` deployed on Arbitrum Sepolia, live demo recorded, submission package complete**. Four contracts are live on Arbitrum Sepolia (addresses below); the module is bound to `TradeEscrow` and verified on Sourcify (`exact_match`). **83 contract tests** and **44 agent tests** pass. Agent runs the mock pipeline or the live `hy4-flash` pipeline (streaming, no rule-engine fallback): RFQ → NCM recommendation/human confirmation when missing → 3 quotes → landed cost → one negotiation round → draft PO → bundle. The demo website was dropped from M4 scope; the demo is a recorded live run.

## Problem

A Brazilian shop owner ordering from a Chinese supplier usually faces:

- supplier discovery over WhatsApp and spreadsheets;
- a 30% deposit paid by wire with little recourse;
- documents (PI, invoice, packing list, bill of lading) checked by hand;
- no portable reputation for either side;
- FX and payment rails that are slow and expensive.

Ponte narrows the scope to one flow: **a purchase order for physical goods, funded in milestones, released against verified documents, with a bonded supplier and a dispute path**.

## How it works

1. The buyer describes the order in natural language. The agent turns it into a structured RFQ.
2. Three supplier agents quote. The agent compares landed cost, asks for one round of negotiation, and produces a purchase order.
3. The buyer and supplier sign the PO terms off-chain. The terms hash goes on-chain.
4. The supplier locks a performance bond (10% of the PO by default) in `SupplierRegistry`.
5. The buyer funds the full PO in the `TradeEscrow`. The default split is **30% deposit / 60% against the bill of lading copy / 10% on arrival confirmation**.
6. For each milestone, the supplier submits a document bundle hash. The AI attestor verifies the documents and signs an EIP-712 `DocumentAttestation`.
7. After a challenge period (1 day by default), anyone can release the milestone. The supplier receives the amount minus a 1% protocol fee.
8. If the buyer challenges, the dispute module freezes the milestone and resolves it by splitting the amount; part of the bond can be slashed.
9. If the supplier misses the document deadline and no dispute was opened, the buyer can reclaim the unreleased amount plus a bond penalty.

## Architecture

```
┌──────────────┐      natural language       ┌──────────────────┐
│  Buyer (BR)  │ ──────────────────────────► │  Ponte Agent     │
└──────┬───────┘                             │  RFQ / compare   │
       │                                     │  docs / attest   │
       │ fund                                └────────┬─────────┘
       ▼                                              │ EIP-712
┌──────────────────┐        lock bond        ┌────────▼─────────┐
│   TradeEscrow    │ ◄─────────────────────► │ SupplierRegistry │
│  milestones      │                         │  bonds / stats   │
│  USDG            │                         └────────▲─────────┘
└──────┬───────────┘                                  │
       │ release / refund                             │ bond
       ▼                                              │
┌──────────────┐                              ┌────────────────┐
│ Supplier (CN)│ ◄──────── documents ──────── │ DisputeModule  │
└──────────────┘                              │  (M4 · live)   │
                                              └────────────────┘
```

On-chain, `TradeEscrow` is the only contract that moves escrowed funds. `SupplierRegistry` holds supplier bonds and only lets the escrow operator lock, unlock, or slash them. The AI attestor is an EIP-712 signer; it cannot move funds by itself.

## Repository layout

```
ponte/
├── src/
│   ├── TradeEscrow.sol          # milestones, attestations, refunds, dispute hooks
│   ├── DisputeModule.sol       # freeze, AI proposal, appeal, split/refund, bond slash
│   ├── SupplierRegistry.sol    # supplier profiles and USDG bonds
│   ├── MockUSDG.sol            # 6-decimal test stablecoin (Sepolia only)
│   └── libraries/TradeTypes.sol
├── test/
│   ├── TradeEscrow.t.sol       # lifecycle, guards, EIP-712, disputes, fuzz
│   ├── DisputeModule.t.sol     # arbitration lifecycle and escrow wiring
│   ├── Attestation.t.sol       # EIP-712 domain/typehash vector
│   ├── SupplierRegistry.t.sol
│   └── MockUSDG.t.sol
├── script/Deploy.s.sol         # Sepolia/local deploy script
├── script/DeployDisputeModule.s.sol
├── agent/
│   ├── src/                    # RFQ, NCM gate, quotes, landed cost, negotiation, PO, bundle, attestation
│   ├── fixtures/               # deterministic mock inputs
│   ├── test/                   # 44 node:test tests
│   └── README.md
├── docs/
│   ├── SPEC.md                 # protocol specification
│   ├── THREAT_MODEL.md         # assets, threats, mitigations
│   ├── M0-M1-REPORT.md         # milestone report
│   ├── M2-REPORT.md
│   ├── M3-REPORT.md
│   ├── M3B-REPORT.md           # NCM gate, dispute module, attestation, bundle
│   ├── M4-REPORT.md            # deployment, live demo, submission package
│   └── demo/
│       ├── ponte-m4-demo.mp4   # 66.8s live-run demo
│       ├── sepolia-overview.html / .png
│       └── sepolia-addresses.png
├── foundry.toml
└── remappings.txt
```

## Contracts

| Contract | Responsibility |
| --- | --- |
| `TradeEscrow` | Creates POs, escrows USDG, verifies EIP-712 document attestations, releases milestones after the challenge window, handles refunds and dispute hooks. |
| `DisputeModule` | Opens disputes, freezes a milestone, proposes an AI split, allows a human appeal, finalizes/refunds, and slashes bonds before resolution. |
| `SupplierRegistry` | Supplier registration, bond top-up/withdraw, per-trade bond locks, slashing, trade counters. |
| `MockUSDG` | Test-only 6-decimal ERC-20 with a 1,000 USDG/hour faucet. Never use on mainnet. |

Key parameters (all bounded by the owner):

| Parameter | Default | Bound |
| --- | --- | --- |
| Protocol fee | 1% | ≤ 5% |
| Supplier bond | 10% of PO | 1–50% |
| Challenge period | 1 day | 1 minute – 30 days |
| Refund grace after docs deadline | 3 days | 1 hour – 30 days |
| Minimum attestation confidence | 80 | 0–100 |
| Max trade amount | 1,000,000 USDG | > 0 |

## Agent (M4)

The agent lives in `agent/` and is a Node.js service. The mock pipeline is fixture-driven; the attestation service uses `viem`.

```bash
npm install --prefix agent
node agent/src/cli.mjs --pretty
node --test agent/test/*.test.mjs
```

It runs `buyer text → structured RFQ → [NCM recommendation + human confirmation] → 3 supplier quotes → landed-cost comparison → one negotiation round → draft PO → canonical bundle` with 30/60/10 milestones and a 10% supplier bond. When the buyer did not provide a usable NCM, the pipeline stops at `AWAITING_NCM_CONFIRMATION`, lists up to three candidates with rationale/evidence, and never selects one itself. `--resume <result> --confirm-ncm <code>` continues with the same RFQ. The default `mock` provider is fixture-driven; `live` uses an OpenAI-compatible endpoint with `hy4-flash` in SSE streaming mode. A live failure is surfaced, never silently replaced by a rule engine. See `agent/README.md` for the landed-cost model, NCM flow, bundle, attestation service and limitations.

## Quick start

Prerequisites: [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`, `anvil`) and Node.js 20+ for the agent.

```bash
git clone https://github.com/AyzRuoshui/ponte.git ponte
cd ponte

# contracts
forge build
forge test
forge coverage --report summary

# agent (mock mode, no API key required)
npm install --prefix agent
node agent/src/cli.mjs --pretty
node --test agent/test/*.test.mjs
```

Expected: `83` contract tests and `44` agent tests pass. Coverage on the original three contracts is about 95% lines / 100% functions for `TradeEscrow` (M3-B `DisputeModule` adds its own suite).

## Deploy to Arbitrum Sepolia

1. Copy `.env.example` to `.env` and fill in `PRIVATE_KEY`, `FEE_RECIPIENT`, `ATTESTOR`.
2. Get Sepolia ETH from an Arbitrum Sepolia faucet. Testnet gas is free; this repo never deploys to mainnet.
3. Run:

```bash
export PATH="$PATH:$HOME/.foundry/bin"
source .env
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --broadcast \
  --slow
```

The script refuses to run unless `block.chainid` is `421614` (Arbitrum Sepolia) or `31337` (local anvil). It deploys `MockUSDG` unless `USDG_ADDRESS` is set, then `SupplierRegistry` and `TradeEscrow`, and registers the escrow as a bond operator. Add `--verify` after setting `ARBISCAN_API_KEY`.

### Live deployment (Arbitrum Sepolia, 421614)

Deployer/owner/attestor for the MVP: `0x02CfA847e11BCd77615F5a948E61926999b1780d`.

| Contract | Address | Deployment tx |
| --- | --- | --- |
| `MockUSDG` | `0xB612Cd7928cE346A3803AC6D04C50361271E85Ca` | [0xdb7e9a…7598](https://sepolia.arbiscan.io/tx/0xdb7e9a7032a2af008241ada5666b54fbf942e53b7748be881790896115df7598) |
| `SupplierRegistry` | `0xe678103b7D8a3d6947FdcafC86fb855FC5e92563` | [0x8d21be…fb43](https://sepolia.arbiscan.io/tx/0x8d21beeb118690a48506a88d78f480e02c7d3e2c3c641322fbbf6fa4b240fb43) |
| `TradeEscrow` | `0xe87257A688EB7B66908230710945681b5D1ff65d` | [0xc81268…e5cc](https://sepolia.arbiscan.io/tx/0xc8126854226523a845483bbb91779a50950f69feca9d36c07da9e0645344e5cc) |
| `DisputeModule` | `0xc7149eB5294708423d345c1e4f2870C0F8C1120c` | [0xd79d65…2d57](https://sepolia.arbiscan.io/tx/0xd79d6591e19f475b4a29f8b1889711d31972adeae12dc3e957d46598e1692d57) |

Operator registration tx: [0x866710…8ae6](https://sepolia.arbiscan.io/tx/0x8667104a8cc56adbd6154debd1811ee236afcd4499acec2633bc502493a28ae6). `setDisputeModule` tx: [0x3b7786…9606](https://sepolia.arbiscan.io/tx/0x3b77866912cb8a6e4f38239c21109d1d70c70ae1d3a7a8df4152228e4e699606). On-chain checks: `MockUSDG.decimals() == 6`, `SupplierRegistry.escrowOperators(TradeEscrow) == true`, `TradeEscrow.registry() == SupplierRegistry`, `TradeEscrow.attestor() == deployer`, `TradeEscrow.feeBps() == 100`, `TradeEscrow.disputeModule() == DisputeModule`, `DisputeModule.owner() == deployer`, `DisputeModule.escrow() == TradeEscrow`, `DisputeModule.challengePeriod() == 86400`.

Source verification (Sourcify, `exact_match` for creation and runtime bytecode): [MockUSDG](https://repo.sourcify.dev/contracts/full_match/421614/0xB612Cd7928cE346A3803AC6D04C50361271E85Ca/) · [SupplierRegistry](https://repo.sourcify.dev/contracts/full_match/421614/0xe678103b7D8a3d6947FdcafC86fb855FC5e92563/) · [TradeEscrow](https://repo.sourcify.dev/contracts/full_match/421614/0xe87257A688EB7B66908230710945681b5D1ff65d/) · [DisputeModule](https://repo.sourcify.dev/contracts/full_match/421614/0xc7149eB5294708423d345c1e4f2870C0F8C1120c/). Full record: [`deployments/arbitrum-sepolia.json`](deployments/arbitrum-sepolia.json).

### Deploy `DisputeModule` (existing escrow)

The script deploys the module and calls `TradeEscrow.setDisputeModule` in the same broadcast. `DISPUTE_ARBITRATOR` and `DISPUTE_APPEAL_ARBITRATOR` default to the broadcaster; `DISPUTE_CHALLENGE_PERIOD` defaults to `86400`.

```bash
source .env
forge script script/DeployDisputeModule.s.sol:DeployDisputeModule \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --broadcast --slow
```

It refuses any chain other than Arbitrum Sepolia (`421614`) or local anvil (`31337`).

## M4 live demo

[![M4 demo](docs/demo/sepolia-addresses.png)](docs/demo/ponte-m4-demo.mp4)

- Video: [`docs/demo/ponte-m4-demo.mp4`](docs/demo/ponte-m4-demo.mp4) — 66.8s, 1280×720, H.264. It is a terminal replay of the recorded live run (output condensed for readability) plus the Sepolia contract overview and the real Sourcify `DisputeModule` page.
- Four-contract overview: [`docs/demo/sepolia-overview.html`](docs/demo/sepolia-overview.html) / [`sepolia-overview.png`](docs/demo/sepolia-overview.png).
- Sourcify proof: [`docs/demo/sourcify-dispute-module.png`](docs/demo/sourcify-dispute-module.png) (`Exact Match`, module address, deploy tx/block).
- Live run artifacts: [`m4-live-await.json`](agent/examples/m4-live-await.json), [`m4-live-output.json`](agent/examples/m4-live-output.json), [`m4-live-bundle.json`](agent/examples/m4-live-bundle.json), [`m4-live-verify.json`](agent/examples/m4-live-verify.json).

Flow shown: missing NCM → `AWAITING_NCM_CONFIRMATION` with three candidates → human confirms `9405.42.00` → three quotes → landed-cost ranking → one accepted negotiation (`Q-LED60-SZ-003-R1`, US$11.50) → `PONTE-PO-20261206-001` (US$5,750, 30/60/10, US$575 bond) → `verify-bundle` returns `valid: true`. The bundle hashes are `termsHash 0x0fc7d46b…0790` and `bundleHash 0xd4b1e7b1…6ef5`.

The recording environment could not render Arbiscan (Cloudflare 403) or Blockscout (503); the video therefore shows the real Sourcify page for the module and a locally rendered four-contract dashboard. It does not fabricate an explorer screenshot. Attestation stays on `127.0.0.1`; no public endpoint is deployed.

## EIP-712 attestation

The attestor signs:

```
DocumentAttestation(
  uint256 tradeId,
  uint256 milestoneIndex,
  bytes32 bundleHash,
  uint8 confidence,
  uint64 expiry,
  uint256 nonce
)
```

Domain: `EIP712("Ponte", "1")`, chainId, verifying contract. The escrow rejects signatures from anyone other than the current `attestor`, expired signatures, signatures valid for more than 24 hours, low confidence, bundle mismatches, and reused digests. The challenge period starts when the attestation is accepted.

The off-chain signer/verifier is `agent/src/attestation.mjs`; `agent/src/attestation-server.mjs` exposes `POST /sign` and `POST /verify` (optional `x-ponte-token`). The service signs the bundle's `bundleHash`; `bundle.termsHash` is independently checked against the PO's canonical terms and is the same bytes32 passed to `TradeEscrow`. `test/Attestation.t.sol` and `agent/test/attestation.test.mjs` pin the domain, typehash and a fixed vector.

## Security notes

- No upgradeable proxy. The rules are immutable; only bounded parameters can change.
- `totalLiabilitiesByToken` tracks escrowed funds. `isSolvent(token)` must stay true; `rescueToken` cannot touch liabilities.
- Supplier bonds are held by `SupplierRegistry`, not by the escrow.
- The attestor is a hot key in the MVP. It can only attest, not move funds. A compromised attestor can start a false challenge period, but the buyer can still dispute before release.
- The dispute module is trusted in v1. It can freeze and split a milestone, and slash a bond. It cannot touch other trades.
- Mainnet is out of scope for the hackathon. Sepolia only.

See `docs/THREAT_MODEL.md` for the full list.

## Milestone reports

- [M0–M1](docs/M0-M1-REPORT.md) — repo, contracts v1, tests, deploy script
- [M2](docs/M2-REPORT.md) — agent RFQ / quotes / landed cost / PO
- [M3](docs/M3-REPORT.md) — attestation / escrow lifecycle
- [M3-B](docs/M3B-REPORT.md) — NCM gate, `DisputeModule`, attestation service, bundle
- [M4](docs/M4-REPORT.md) — Sepolia deployment, live demo, submission package

## Roadmap

| Milestone | Scope | Date |
| --- | --- | --- |
| M0 | Repo, tooling, name check, architecture | Done |
| M1 | Contracts v1, tests, deploy script, docs | Done |
| M2 | Agent RFQ/quote/PO + document pipeline | Done |
| M3 | Agent attestation signing + dispute module | Done |
| M4 | `DisputeModule` Sepolia deploy + live demo + submission package (no frontend) | 2026-12-07 |
| M5 | Post-hackathon hardening: multi-arbitrator, operator runbooks, public testnet | TBD |
| M6 | Security review and production readiness | TBD |
| Submit | HackQuest submission | 2026-12-08 |

## License

MIT.
