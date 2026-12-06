# Ponte Trade Protocol Specification (v1)

Status: M1 draft. Contracts: `TradeEscrow`, `SupplierRegistry`, `MockUSDG`.

## 1. Scope

Ponte settles **one purchase order for physical goods** between a buyer and a supplier:

- one settlement token per trade (a whitelisted 6-decimal stablecoin);
- 1–5 milestones, each with a fixed basis-point share;
- a supplier performance bond locked in `SupplierRegistry`;
- document verification by an EIP-712 attestor (the AI agent);
- a challenge period before release;
- a dispute module that can freeze, split, and slash;
- a refund path if the supplier misses the document deadline.

Out of scope for v1: real customs clearance, freight booking, insurance, fiat/Pix off-ramps, multi-country catalogs, mobile apps, mainnet deployment, and custody of supplier funds beyond the bond.

## 2. Actors

| Actor | On-chain role | Capabilities |
| --- | --- | --- |
| Buyer | `trade.buyer` | Creates a trade, funds it, cancels an unfunded trade, claims an expired refund, submits disputes through the dispute module. |
| Supplier | `trade.supplier`, registered in `SupplierRegistry` | Submits document bundle hashes, receives milestone payments and the returned bond, can cancel an unfunded trade. |
| Attestor | `escrow.attestor` | Signs `DocumentAttestation` payloads. Cannot move funds. |
| Dispute module | `escrow.disputeModule` | Freezes a milestone, resolves a split, slashes part of the supplier bond. |
| Owner | `Ownable2Step` owner | Bounded parameter changes, pause/unpause, token whitelist, attestor/dispute module rotation, rescue of surplus tokens. |
| Anyone | — | Releases a milestone after the challenge period; expires an unfunded trade after its funding deadline. |

## 3. Data model

### 3.1 Trade

```solidity
struct Trade {
    uint256 id;
    address buyer;
    address supplier;
    address token;
    uint256 amount;
    uint256 releasedAmount;
    uint256 supplierBond;
    uint16 supplierBondBps;
    uint64 createdAt;
    uint64 fundingDeadline;
    uint64 docsDeadline;
    bool disputedEver;
    TradeStatus status;
    bytes32 termsHash;
    string termsURI;
    Milestone[] milestones;
}
```

### 3.2 Milestone

```solidity
struct Milestone {
    uint16 bps;                 // share of the PO, sum = 10,000
    uint256 amount;             // precomputed at creation
    bool docsRequired;          // v1: always true
    bool released;
    bool disputed;
    bytes32 bundleHash;         // hash of the document bundle
    bytes32 attestationHash;    // EIP-712 digest, zero before attestation
    uint64 challengeDeadline;   // zero before attestation
}
```

### 3.3 Status

```
CREATED ──fund──► FUNDED ──submit docs──► DOCS_SUBMITTED ──release all──► COMPLETED
   │                 │                          │
   │ cancel          │ claimExpiredRefund       │ freeze
   ▼                 ▼                          ▼
CANCELLED         REFUNDED                   DISPUTED
   │                                            │ resolve
   │ expireUnfunded                             ▼
   ▼                                        RESOLVED ──release rest──► COMPLETED
EXPIRED
```

`DISPUTED` is a trade-level flag. A trade can return to `DOCS_SUBMITTED`/`RESOLVED` after a dispute is resolved, and can still release other milestones. `disputedEver` is monotonic and blocks the ordinary expired-refund path.

## 4. Milestones and rounding

`milestoneBps` must have 1–5 entries, each > 0, summing to exactly 10,000.

For `i < n-1`:

```
amount_i = floor(tradeAmount * bps_i / 10_000)
```

For the last milestone:

```
amount_last = tradeAmount - Σ amount_i
```

This guarantees `Σ amount_i == tradeAmount` and pushes rounding dust into the last milestone. Every computed amount must be > 0, so very small trades with many milestones are rejected rather than producing a zero-value milestone.

## 5. Lifecycle

### 5.1 Create

`createTrade(CreateTradeParams)`:

- `supplier != 0`, `supplier != buyer`;
- token whitelisted and 6 decimals;
- `0 < amount <= maxTradeAmount`;
- `fundingDeadline > now`, `docsDeadline > fundingDeadline`;
- `termsHash != 0`, `termsURI <= 512 bytes`;
- supplier is `ACTIVE` in `SupplierRegistry`;
- milestone shares valid;
- bond = `amount * defaultSupplierBondBps / 10_000`; must be > 0;
- `registry.lockBond(supplier, bond)`;
- store the trade and milestones, status `CREATED`.

The supplier must have enough **available** bond (`bond - lockedBond`), otherwise the registry reverts.

### 5.2 Fund

`fundTrade(tradeId)`:

- caller must be the buyer;
- status must be `CREATED`;
- `now <= fundingDeadline`;
- pulls the full `amount` into the escrow;
- `totalLiabilitiesByToken[token] += amount`;
- status `FUNDED`.

The buyer funds the whole PO up front. Milestone releases happen later; there is no partial funding.

### 5.3 Submit documents

`submitDocuments(tradeId, milestoneIndex, bundleHash, bundleURI)`:

- caller must be the supplier;
- status `FUNDED` or `DOCS_SUBMITTED`;
- `now <= docsDeadline`;
- milestone not released, not disputed, and not already attested (`challengeDeadline == 0`);
- `bundleHash != 0`, `bundleURI <= 512 bytes`;
- stores the bundle hash, clears any previous attestation hash, sets status `DOCS_SUBMITTED`.

Before attestation, the supplier may resubmit a corrected bundle (same milestone) as long as the docs deadline has not passed. After attestation, the bundle is frozen until the challenge window ends.

### 5.4 Attest

`attestDocuments(tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce, signature)`:

- status `FUNDED` or `DOCS_SUBMITTED`;
- milestone not released/disputed, `challengeDeadline == 0`;
- `bundleHash` must equal the submitted hash;
- `minAttestationConfidence <= confidence <= 100`;
- `now <= expiry <= now + 24 hours`;
- digest = EIP-712 `DocumentAttestation(...)`;
- digest not used before;
- recovered signer must equal `attestor`;
- stores the digest, sets `challengeDeadline = now + challengePeriod`;
- status `DOCS_SUBMITTED`.

The caller can be anyone; the signature is the authorization.

### 5.5 Release

`releaseMilestone(tradeId, milestoneIndex)`:

- status `FUNDED`, `DOCS_SUBMITTED`, or `RESOLVED`;
- milestone not released/disputed;
- no open dispute on the trade (status not `DISPUTED`, no milestone flagged disputed);
- `challengeDeadline != 0` and `now >= challengeDeadline`;
- fee = `floor(amount * feeBps / 10_000)`;
- mark released, `releasedAmount += amount`, `totalLiabilitiesByToken -= amount`;
- transfer fee to `feeRecipient` and `amount - fee` to the supplier;
- if all milestones released: status `COMPLETED`, unlock the remaining bond, record a completed trade (only if no dispute ever happened);
- otherwise status becomes `DOCS_SUBMITTED` (or stays `RESOLVED`).

Release is permissionless after the challenge window. The protocol does not auto-release; someone must call it.

### 5.6 Cancel / expire unfunded

- `cancelTrade`: status `CREATED`; buyer or supplier; unlock bond; status `CANCELLED`.
- `expireUnfunded`: status `CREATED`; `now > fundingDeadline`; anyone; unlock bond; status `EXPIRED`.

### 5.7 Expired refund

`claimExpiredRefund(tradeId)`:

- status `FUNDED` or `DOCS_SUBMITTED`;
- `now > docsDeadline + refundGracePeriod`;
- `!disputedEver`;
- remaining = `amount - releasedAmount`; must be > 0;
- transfer remaining to the buyer;
- slash `min(supplierBond, remaining)` from the bond to the buyer;
- unlock the rest of the bond;
- status `REFUNDED`; record a non-completed trade.

The penalty is capped at the remaining amount so the buyer cannot receive more than the unreleased value plus the bond.

## 6. Dispute hooks

The v1 dispute module is a trusted contract. It is the only caller allowed to use these functions.

### 6.1 Freeze

`freezeForDispute(tradeId, milestoneIndex)`:

- trade status `FUNDED`, `DOCS_SUBMITTED`, or `RESOLVED` (an unfunded `CREATED` trade cannot be frozen);
- milestone not released and not already disputed;
- set `milestone.disputed = true`, `trade.status = DISPUTED`;
- on the first dispute, set `disputedEver = true` and record a disputed trade.

Freezing does not move funds. It blocks `releaseMilestone` for the whole trade while any milestone is disputed.

### 6.2 Resolve

`resolveDispute(tradeId, milestoneIndex, supplierAmount, buyerAmount)`:

- trade status `DISPUTED`; milestone disputed;
- `supplierAmount + buyerAmount == milestone.amount`;
- mark the milestone released, `releasedAmount += amount`, reduce liabilities;
- transfer the two shares;
- if all milestones released: `COMPLETED`, unlock the bond;
- otherwise `RESOLVED`.

No protocol fee is charged on a disputed split; the split is the net economic outcome.

### 6.3 Slash bond

`slashSupplierBond(tradeId, amount, recipient)`:

- caller is the dispute module; trade status is `DISPUTED`; `amount > 0`, `recipient != 0`;
- `amount <= trade.supplierBond`;
- reduce `trade.supplierBond`, call `registry.slashBond`;
- the remainder stays locked until completion/refund.

## 7. Supplier registry

- `registerSupplier(metadataURI, bondAmount)`: transfers the bond; `ACTIVE` if `bondAmount >= minBond`, otherwise `PENDING`.
- `topUpBond(amount)`: adds bond; a pending supplier becomes active once it reaches `minBond`.
- `withdrawBond(amount)`: only the available (`bond - lockedBond`) part; an active supplier below `minBond` becomes pending.
- `lockBond / unlockBond / slashBond`: only the escrow operator; `slashBond` reduces both `bond` and `lockedBond` and transfers the tokens to the recipient.
- `recordTrade(supplier, completed)`: increments completed or disputed counters.
- `setStatus`: owner; cannot set `ACTIVE` below `minBond`.
- `isSolvent()`: `bondToken.balanceOf(registry) >= totalBonds`.

## 8. EIP-712

Domain:

```
name: "Ponte"
version: "1"
chainId: block.chainid
verifyingContract: TradeEscrow
```

Type:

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

Type hash:

```
keccak256("DocumentAttestation(uint256 tradeId,uint256 milestoneIndex,bytes32 bundleHash,uint8 confidence,uint64 expiry,uint256 nonce)")
```

Signature: 65-byte `r || s || v` (ECDSA). The contract uses OpenZeppelin `ECDSA.tryRecover` and rejects malleable/zero signatures.

## 9. Authorization matrix

| Function | Buyer | Supplier | Attestor | Dispute module | Anyone | Owner |
| --- | --- | --- | --- | --- | --- | --- |
| `createTrade` | ✓ | — | — | — | — | — |
| `fundTrade` | ✓ | — | — | — | — | — |
| `submitDocuments` | — | ✓ | — | — | — | — |
| `attestDocuments` | — | — | signature | — | ✓ (relay) | — |
| `releaseMilestone` | — | — | — | — | ✓ | — |
| `cancelTrade` | ✓ | ✓ | — | — | — | — |
| `expireUnfunded` | — | — | — | — | ✓ | — |
| `claimExpiredRefund` | — | — | — | — | ✓ | — |
| `freezeForDispute` | — | — | — | ✓ | — | — |
| `resolveDispute` | — | — | — | ✓ | — | — |
| `slashSupplierBond` | — | — | — | ✓ | — | — |
| Parameter setters | — | — | — | — | — | ✓ |

## 10. Invariants

1. `Σ milestones[i].amount == trade.amount` for every trade.
2. `Σ released milestones + remaining == trade.amount`.
3. `totalLiabilitiesByToken[token] == Σ unreleased milestone amounts across all trades in that token`.
4. `token.balanceOf(escrow) >= totalLiabilitiesByToken[token]` at all times.
5. A milestone cannot be released before `challengeDeadline`, while disputed, or if any milestone on the trade is disputed.
6. A released milestone cannot be released again or frozen.
7. `supplierBond` is fully unlocked when a trade reaches `COMPLETED`, `CANCELLED`, `EXPIRED`, or `REFUNDED` (except amounts explicitly slashed).
8. An attestation digest can be used once.
9. A non-attestor signature can never be accepted.
10. A trade with `disputedEver == true` cannot use `claimExpiredRefund`.

## 11. Events

`TradeCreated`, `TradeFunded`, `DocumentsSubmitted`, `DocumentsAttested`, `MilestoneReleased`, `TradeCompleted`, `TradeCancelled`, `TradeExpired`, `Refunded`, `DisputeFrozen`, `DisputeResolved`, `SupplierBondSlashed`, plus parameter events. The frontend and indexer should use these as the source of truth.

## 12. Open items for M2

- `DisputeModule` contract: challenge bond, evidence hash, AI arbiter signature, appeal window.
- Agent policy for document checks and confidence scoring.
- Terms JSON schema and canonical hashing.
- Indexer/subgraph for trade lists and reputation.
- Fee recipient and attestor key management (multisig / HSM).
