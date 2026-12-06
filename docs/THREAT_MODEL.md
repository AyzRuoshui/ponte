# Ponte Trade Threat Model (v1)

Scope: `TradeEscrow`, `SupplierRegistry`, `MockUSDG`, the deploy script, and the off-chain attestor key. The frontend and AI agent are M2+ and are covered only where they touch on-chain authority.

## 1. Assets

| Asset | Where it lives | Who can move it |
| --- | --- | --- |
| Escrowed stablecoin | `TradeEscrow` | Code paths only: release, refund, dispute resolution |
| Supplier bonds | `SupplierRegistry` | Supplier withdraws available bond; escrow operator locks/unlocks/slashes |
| Attestor signing key | Off-chain (env/HSM) | AI attestor service |
| Dispute module key | Off-chain / contract | Dispute resolver |
| Owner key | Off-chain | Parameter changes, pause, whitelist, rescue |
| Reputation counters | `SupplierRegistry` | Escrow operator only |

## 2. Trust assumptions

1. The settlement token is a well-behaved 6-decimal ERC-20. `MockUSDG` is test-only. Real USDG could have issuer freeze/blacklist powers.
2. The attestor key is a hot key in the MVP. It is not expected to be compromise-resistant; it is expected to be rotated if leaked.
3. The dispute module is trusted in v1. It can freeze and split milestones, and slash bonds, but cannot touch unrelated trades.
4. The owner is a single key in the MVP. Production should move to a multisig with a timelock.
5. Buyers and suppliers are responsible for the off-chain PO terms; the chain stores only a hash and URI.
6. Arbitrum Sepolia is the only deployment target. Mainnet is out of scope.

## 3. Threats and mitigations

### 3.1 Reentrancy

**Threat:** A malicious token or recipient re-enters `releaseMilestone`, `resolveDispute`, or `claimExpiredRefund` to double-spend.

**Mitigation:** `nonReentrant` on all fund-moving functions; checks-effects-interactions ordering (state updated before `safeTransfer`); `SafeERC20`; token whitelist restricts arbitrary tokens. `SupplierRegistry.slashBond` is also `nonReentrant`.

**Residual:** A malicious whitelisted token could still reenter through hooks if the owner whitelists it. Only 6-decimal, reviewed tokens should be whitelisted.

### 3.2 Signature replay

**Threat:** Reuse a valid `DocumentAttestation` on another trade, milestone, chain, or after a rotation.

**Mitigation:** EIP-712 domain includes chainId and verifying contract; type hash includes `tradeId`, `milestoneIndex`, `bundleHash`, `confidence`, `expiry`, and `nonce`; `usedAttestationDigests[digest]` blocks reuse; `challengeDeadline != 0` blocks a second attestation on the same milestone; expiry is at most 24 hours.

**Residual:** A compromised attestor can sign a fresh attestation for a different bundle; the buyer's challenge window is the backstop.

### 3.3 Forged attestation

**Threat:** An attacker submits a signature from a non-attestor key.

**Mitigation:** `ECDSA.tryRecover` and `signer == attestor`; low-confidence, expired, over-long, bundle-mismatched signatures are rejected before state changes.

**Residual:** ECDSA malleability is handled by OZ `tryRecover`; no custom signature parsing.

### 3.4 Attestor key compromise

**Threat:** A leaked attestor key attests low-quality or fraudulent documents, starting the challenge window.

**Mitigation:** The attestor cannot move funds. The buyer can dispute during the challenge period; the owner can rotate `attestor`; previously used digests remain used.

**Residual:** If the buyer is asleep and the dispute module does not act, a fraudulent milestone can be released after the challenge period. The 1-day window is a trade-off; it can be raised to 30 days.

### 3.5 Dispute module compromise

**Threat:** A malicious dispute module freezes milestones and splits them to itself or an accomplice, or slashes bonds arbitrarily.

**Mitigation:** The module can only act on a funded trade (`FUNDED`, `DOCS_SUBMITTED`, or `RESOLVED`); `resolveDispute` must split exactly `milestone.amount`; slashing is capped at `trade.supplierBond` and only allowed while the trade is `DISPUTED`; the module cannot move funds outside the trade's buyer/supplier; `setDisputeModule` is owner-only.

**Residual:** A malicious module can still grief a trade by freezing it indefinitely or splitting 100% to the wrong party. v1 trusts the module. M2 should add a challenge bond and an appeal path.

### 3.6 Owner key compromise

**Threat:** Owner pauses the protocol, changes the attestor/dispute module, whitelists a malicious token, raises fees to 5%, or rescues surplus tokens.

**Mitigation:** All parameters are bounded (`feeBps <= 500`, challenge period 1 minute–30 days, bond 1–50%, confidence ≤ 100, max trade > 0); `rescueToken` cannot touch `totalLiabilitiesByToken`; `Ownable2Step` prevents accidental ownership transfer; no upgradeable proxy.

**Residual:** A compromised owner can still grief by pausing or rotating the attestor. Production should use a multisig + timelock.

### 3.7 Supplier default

**Threat:** Supplier takes the deposit and never ships, or ships wrong goods.

**Mitigation:** The buyer funds milestones, not the full amount to the supplier. The 30% deposit is the supplier's maximum early exposure. The supplier posts a 10% bond. `claimExpiredRefund` returns the unreleased amount and slashes up to the remaining amount from the bond. The dispute module can split a milestone and slash the bond.

**Residual:** The bond may be smaller than the buyer's actual loss (customs, freight, lost margin). The 10% bond is a signal, not full insurance. Future versions could add cargo insurance or a mutual guarantee pool.

### 3.8 Buyer false dispute / griefing

**Threat:** A buyer freezes a legitimate milestone to delay payment.

**Mitigation:** Freezing requires the dispute module, not the buyer directly. The module should require evidence and a challenge bond in M2. The supplier's bond is not slashed until the module resolves.

**Residual:** In v1, the dispute module is trusted; a colluding module could freeze indefinitely.

### 3.9 Document fraud

**Threat:** Supplier submits a forged bill of lading or invoice; the AI attestor signs it.

**Mitigation:** Bundle hash binds the exact document set; attestation confidence threshold; buyer challenge window; dispute module can split/slash; off-chain evidence URI for appeal.

**Residual:** The MVP does not verify documents with carriers or customs. The AI checks consistency, not authenticity. This is the largest product risk and must be stated in the demo.

### 3.10 Stablecoin freeze / blacklist

**Threat:** The issuer freezes the escrow or a party, or pauses transfers.

**Mitigation:** None on-chain. The contract cannot override issuer controls. Use a reviewed stablecoin; document the risk.

**Residual:** A freeze can lock a trade; the dispute module cannot move frozen tokens. This is inherent to regulated stablecoins.

### 3.11 Token decimals / fee-on-transfer

**Threat:** A non-6-decimal token or fee-on-transfer token breaks accounting.

**Mitigation:** Constructor and `setSupportedToken` require `decimals() == 6`; `SafeERC20` used; `totalLiabilitiesByToken` assumes the received amount equals the transferred amount.

**Residual:** A fee-on-transfer 6-decimal token would under-collateralize the escrow. Only standard tokens should be whitelisted. The invariant `balance >= liabilities` would catch it after the fact, but not prevent it.

### 3.12 Rounding / dust

**Threat:** Integer division leaves dust or creates a zero-value milestone.

**Mitigation:** Last milestone absorbs the remainder; every computed amount must be > 0; `Σ amounts == trade.amount`; fuzz tests cover arbitrary amounts and splits.

**Residual:** Per-milestone fee rounding can leave a few wei of fee in the escrow; it is accounted as surplus, not liabilities.

### 3.13 Refund abuse

**Threat:** Buyer claims an expired refund after the supplier shipped, or after a dispute.

**Mitigation:** Refund only after `docsDeadline + refundGracePeriod`; `!disputedEver`; only unreleased amount; bond penalty capped at remaining; status must be `FUNDED` or `DOCS_SUBMITTED`.

**Residual:** If the supplier shipped but missed the document deadline and never opened a dispute, the buyer can still refund. The supplier should submit documents or open a dispute before the deadline.

### 3.14 Front-running / MEV

**Threat:** Someone observes a release/attestation and front-runs it.

**Mitigation:** Release is permissionless and sends funds to fixed addresses; front-running does not change the recipient. Attestation requires the attestor signature; copying it only starts the challenge window earlier. Funding pulls from the buyer only.

**Residual:** An attacker can trigger release earlier than the parties planned, but the destination is fixed. No profit beyond gas.

### 3.15 Gas griefing / unbounded loops

**Threat:** A trade with too many milestones or a huge supplier list causes out-of-gas.

**Mitigation:** `MAX_MILESTONES = 5`; `_hasOpenDispute` loops at most 5; no unbounded supplier iteration; `getTrade` returns a bounded struct.

**Residual:** Off-chain indexers should paginate events, not call `getTrade` for every trade.

### 3.16 Pause

**Threat:** Owner pauses and blocks new trades, funding, submissions, releases, refunds.

**Mitigation:** Pause is deliberate for emergencies. `cancelTrade`, `expireUnfunded`, `claimExpiredRefund`, and `releaseMilestone` are pausable in v1, so a pause can delay settlement. `freezeForDispute`, `resolveDispute`, and `slashSupplierBond` are **not** pausable, so disputes can still resolve.

**Residual:** A pause can trap funds until unpause. Production should use a timelock and a clear incident runbook. Consider making `claimExpiredRefund` and `releaseMilestone` non-pausable in v2.

### 3.17 Registry insolvency / bond double-lock

**Threat:** Registry holds less than `totalBonds`, or the same bond is locked twice.

**Mitigation:** `lockBond` checks `amount <= bond - lockedBond`; `unlockBond` checks `amount <= lockedBond`; `slashBond` reduces both; `totalBonds` tracks the sum; `isSolvent()` view; invariant tests.

**Residual:** A fee-on-transfer bond token could break `totalBonds`. Only standard tokens should be used.

### 3.18 Deploy script / key handling

**Threat:** Deployer key leaks, wrong chain, wrong owner.

**Mitigation:** Script refuses any chain other than 421614/31337; `.env` ignored by git; `.env.example` has no secrets; owner defaults to deployer; testnet only.

**Residual:** The deployer key is a hot key. Use a dedicated testnet key with minimal funds; never reuse a mainnet key.

## 4. Residual risk summary

| Risk | Severity | Status |
| --- | --- | --- |
| AI attestor accepts forged documents | High | Buyer challenge + dispute module; no carrier verification in MVP |
| Dispute module collusion | High | Trusted in v1; M2 challenge bond/appeal |
| Owner key compromise | Medium | Bounded params, no proxy; multisig later |
| Stablecoin freeze | Medium | Inherent; document in UI |
| Fee-on-transfer token | Medium | Whitelist only reviewed tokens |
| Supplier bond < buyer loss | Medium | 10% signal; insurance later |
| Pause traps funds | Low | Disputes still resolve; timelock later |

## 5. Test evidence

- 72 tests, including full lifecycle, all guards, EIP-712 wrong signer/expiry/confidence/bundle mismatch, dispute freeze/resolve/slash, expired refund, pause, rescue, and two fuzz tests.
- `forge coverage`: `TradeEscrow` ~97% lines, 100% functions; total ~95% lines.
- Invariants are asserted in tests (`totalLiabilitiesByToken == 0` after completion/refund; `isSolvent` true). A stateful invariant suite is M2 work.
