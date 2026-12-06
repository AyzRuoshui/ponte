// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title TradeTypes
 * @notice Shared data structures for the Ponte trade escrow.
 * @dev Kept in a library so SupplierRegistry, TradeEscrow and the dispute module
 *      can share the exact same layout without circular imports.
 */
library TradeTypes {
    enum TradeStatus {
        NONE,
        CREATED,
        FUNDED,
        DOCS_SUBMITTED,
        COMPLETED,
        CANCELLED,
        DISPUTED,
        RESOLVED,
        EXPIRED,
        REFUNDED
    }

    struct Milestone {
        uint16 bps;
        uint256 amount;
        bool docsRequired;
        bool released;
        bool disputed;
        bytes32 bundleHash;
        bytes32 attestationHash;
        uint64 challengeDeadline;
    }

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
}
