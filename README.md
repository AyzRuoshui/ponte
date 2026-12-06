# Ponte Trade

**Ponte Trade** is an AI-assisted, milestone-based trade escrow for Brazilian SMBs importing physical goods from China. It runs on Arbitrum and settles in a 6-decimal stablecoin (USDG on Arbitrum One, `MockUSDG` on Arbitrum Sepolia).

> External name: **Ponte Trade** (Portuguese "ponte" = bridge). The repository and Solidity contracts keep the short name `Ponte`.
>
> Status: **M2 — agent core**. Contracts v1: 72 tests. Agent: 22 tests, mock RFQ → 3 quotes → landed cost → one negotiation round → draft PO. A dedicated Sepolia deploy wallet has been generated and is awaiting testnet ETH; no contract has been deployed yet. Frontend and demo are M4 work.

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
┌──────────────┐                              ┌───────┴────────┐
│ Supplier (CN)│ ◄──────── documents ──────── │ DisputeModule  │
└──────────────┘                              │  (M2)          │
                                              └────────────────┘
```

On-chain, `TradeEscrow` is the only contract that moves escrowed funds. `SupplierRegistry` holds supplier bonds and only lets the escrow operator lock, unlock, or slash them. The AI attestor is an EIP-712 signer; it cannot move funds by itself.

## Repository layout

```
ponte/
├── src/
│   ├── TradeEscrow.sol          # milestones, attestations, refunds, dispute hooks
│   ├── SupplierRegistry.sol    # supplier profiles and USDG bonds
│   ├── MockUSDG.sol            # 6-decimal test stablecoin (Sepolia only)
│   └── libraries/TradeTypes.sol
├── test/
│   ├── TradeEscrow.t.sol       # lifecycle, guards, EIP-712, disputes, fuzz
│   ├── SupplierRegistry.t.sol
│   └── MockUSDG.t.sol
├── script/Deploy.s.sol         # Sepolia/local deploy script
├── agent/
│   ├── src/                    # RFQ, quotes, landed cost, negotiation, PO
│   ├── fixtures/               # deterministic mock inputs
│   ├── test/                   # 22 node:test tests
│   └── README.md
├── docs/
│   ├── SPEC.md                 # protocol specification
│   ├── THREAT_MODEL.md         # assets, threats, mitigations
│   └── M0-M1-REPORT.md         # milestone report
├── foundry.toml
└── remappings.txt
```

## Contracts

| Contract | Responsibility |
| --- | --- |
| `TradeEscrow` | Creates POs, escrows USDG, verifies EIP-712 document attestations, releases milestones after the challenge window, handles refunds and dispute hooks. |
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

## Agent (M2)

The M2 agent lives in `agent/` and is a zero-dependency Node.js service:

```bash
node agent/src/cli.mjs --pretty
node --test agent/test/*.test.mjs
```

It runs `buyer text → structured RFQ → 3 supplier quotes → landed-cost comparison → one negotiation round → draft PO` with 30/60/10 milestones and a 10% supplier bond. The default `mock` provider is fixture-driven; `live` uses an OpenAI-compatible endpoint with `deepseek-v4.1-flash`. A live failure is surfaced, never silently replaced by a rule engine. See `agent/README.md` for the landed-cost model, fixtures, and limitations.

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
node agent/src/cli.mjs --pretty
node --test agent/test/*.test.mjs
```

Expected: `72` contract tests and `22` agent tests pass. Coverage on the three contracts is about 95% lines / 100% functions for `TradeEscrow`.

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
  --verify
```

The script refuses to run unless `block.chainid` is `421614` (Arbitrum Sepolia) or `31337` (local anvil). It deploys `MockUSDG` unless `USDG_ADDRESS` is set, then `SupplierRegistry` and `TradeEscrow`, and registers the escrow as a bond operator.

After deployment, record the addresses here and in the HackQuest submission:

```
Arbitrum Sepolia (421614)
  MockUSDG:        TBD
  SupplierRegistry: TBD
  TradeEscrow:      TBD
```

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

## Security notes

- No upgradeable proxy. The rules are immutable; only bounded parameters can change.
- `totalLiabilitiesByToken` tracks escrowed funds. `isSolvent(token)` must stay true; `rescueToken` cannot touch liabilities.
- Supplier bonds are held by `SupplierRegistry`, not by the escrow.
- The attestor is a hot key in the MVP. It can only attest, not move funds. A compromised attestor can start a false challenge period, but the buyer can still dispute before release.
- The dispute module is trusted in v1. It can freeze and split a milestone, and slash a bond. It cannot touch other trades.
- Mainnet is out of scope for the hackathon. Sepolia only.

See `docs/THREAT_MODEL.md` for the full list.

## Roadmap

| Milestone | Scope | Date |
| --- | --- | --- |
| M0 | Repo, tooling, name check, architecture | 2026-12-08 |
| M1 | Contracts v1, tests, deploy script, docs | 2026-12-24 |
| M2 | Agent RFQ/quote/PO + document pipeline | 2027-01-07 |
| M3 | Agent attestation signing + dispute module | 2027-01-21 |
| M4 | Frontend + demo deployment on own server | 2027-02-04 |
| M5 | End-to-end demo, video, README polish | 2027-02-14 |
| M6 | Security review, submission package | 2027-02-24 |
| Submit | HackQuest submission | 2027-02-25 |

## License

MIT.
