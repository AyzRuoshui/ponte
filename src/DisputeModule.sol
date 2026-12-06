// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {TradeTypes} from "./libraries/TradeTypes.sol";

interface ITradeEscrow {
    function getTrade(uint256 tradeId) external view returns (TradeTypes.Trade memory);
    function getMilestone(uint256 tradeId, uint256 milestoneIndex) external view returns (TradeTypes.Milestone memory);
    function freezeForDispute(uint256 tradeId, uint256 milestoneIndex) external;
    function resolveDispute(uint256 tradeId, uint256 milestoneIndex, uint256 supplierAmount, uint256 buyerAmount)
        external;
    function slashSupplierBond(uint256 tradeId, uint256 amount, address recipient) external;
}

/**
 * @title DisputeModule
 * @notice Arbitration flow for a frozen TradeEscrow milestone.
 *
 *         1. Buyer or supplier opens a dispute; the escrow freezes the milestone.
 *         2. The AI arbitrator proposes a supplier/buyer split and optional bond slash.
 *         3. Either party can appeal to the human appeal arbitrator during the challenge window.
 *         4. After the window, anyone finalizes; the escrow pays the split and releases the milestone.
 *
 * @dev The module never holds funds. It only calls the escrow hooks, which are
 *      restricted to the address configured via `TradeEscrow.setDisputeModule`.
 */
contract DisputeModule is Ownable2Step {
    uint64 public constant MIN_CHALLENGE_PERIOD = 1 hours;
    uint64 public constant MAX_CHALLENGE_PERIOD = 30 days;

    ITradeEscrow public immutable escrow;
    address public arbitrator;
    address public appealArbitrator;
    uint64 public challengePeriod;

    enum DisputeState {
        NONE,
        OPEN,
        PROPOSED,
        APPEALED,
        RESOLVED
    }

    struct Proposal {
        uint256 supplierAmount;
        uint256 buyerAmount;
        uint256 bondSlashAmount;
        address bondRecipient;
        bytes32 evidenceHash;
        uint64 proposedAt;
    }

    struct Dispute {
        address opener;
        uint64 openedAt;
        bytes32 reasonHash;
        DisputeState state;
        Proposal proposal;
    }

    mapping(uint256 tradeId => mapping(uint256 milestoneIndex => Dispute)) private _disputes;

    event DisputeOpened(
        uint256 indexed tradeId, uint256 indexed milestoneIndex, address indexed opener, bytes32 reasonHash
    );
    event ResolutionProposed(
        uint256 indexed tradeId,
        uint256 indexed milestoneIndex,
        uint256 supplierAmount,
        uint256 buyerAmount,
        uint256 bondSlashAmount,
        bytes32 evidenceHash
    );
    event DisputeAppealed(uint256 indexed tradeId, uint256 indexed milestoneIndex, address indexed appellant);
    event DisputeFinalized(
        uint256 indexed tradeId,
        uint256 indexed milestoneIndex,
        uint256 supplierAmount,
        uint256 buyerAmount,
        uint256 bondSlashAmount,
        bool viaAppeal
    );
    event ArbitratorSet(address indexed arbitrator);
    event AppealArbitratorSet(address indexed arbitrator);
    event ChallengePeriodSet(uint64 oldPeriod, uint64 newPeriod);

    error ZeroAddress();
    error InvalidParam();
    error InvalidStatus();
    error InvalidMilestone();
    error NotParty();
    error NotArbitrator();
    error AlreadyExists();
    error NoProposal();
    error ChallengeNotOver();
    error ChallengeOver();
    error InvalidSplit();
    error BondTooHigh();
    error InvalidReason();

    modifier onlyArbitrator() {
        if (msg.sender != arbitrator) revert NotArbitrator();
        _;
    }

    modifier onlyAppealArbitrator() {
        if (msg.sender != appealArbitrator) revert NotArbitrator();
        _;
    }

    constructor(address _escrow, address _arbitrator, address _appealArbitrator, uint64 _challengePeriod)
        Ownable(msg.sender)
    {
        if (_escrow == address(0) || _arbitrator == address(0) || _appealArbitrator == address(0)) {
            revert ZeroAddress();
        }
        if (_challengePeriod < MIN_CHALLENGE_PERIOD || _challengePeriod > MAX_CHALLENGE_PERIOD) {
            revert InvalidParam();
        }
        escrow = ITradeEscrow(_escrow);
        arbitrator = _arbitrator;
        appealArbitrator = _appealArbitrator;
        challengePeriod = _challengePeriod;
    }

    // ---------------------------------------------------------------------
    // Dispute lifecycle
    // ---------------------------------------------------------------------

    /// @notice Open a dispute on an unreleased milestone. Only the trade parties may call.
    function openDispute(uint256 tradeId, uint256 milestoneIndex, bytes32 reasonHash) external {
        if (reasonHash == bytes32(0)) revert InvalidReason();

        TradeTypes.Trade memory trade = escrow.getTrade(tradeId);
        if (msg.sender != trade.buyer && msg.sender != trade.supplier) revert NotParty();
        if (
            trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED
                && trade.status != TradeTypes.TradeStatus.RESOLVED
        ) {
            revert InvalidStatus();
        }
        if (milestoneIndex >= trade.milestones.length) revert InvalidMilestone();
        if (trade.milestones[milestoneIndex].released || trade.milestones[milestoneIndex].disputed) {
            revert InvalidStatus();
        }

        Dispute storage dispute = _disputes[tradeId][milestoneIndex];
        if (dispute.state != DisputeState.NONE) revert AlreadyExists();

        dispute.opener = msg.sender;
        dispute.openedAt = uint64(block.timestamp);
        dispute.reasonHash = reasonHash;
        dispute.state = DisputeState.OPEN;

        escrow.freezeForDispute(tradeId, milestoneIndex);
        emit DisputeOpened(tradeId, milestoneIndex, msg.sender, reasonHash);
    }

    /// @notice AI arbitrator proposes a split. The proposal is not executable until the challenge window ends.
    function proposeResolution(
        uint256 tradeId,
        uint256 milestoneIndex,
        uint256 supplierAmount,
        uint256 buyerAmount,
        uint256 bondSlashAmount,
        address bondRecipient,
        bytes32 evidenceHash
    ) external onlyArbitrator {
        Dispute storage dispute = _disputes[tradeId][milestoneIndex];
        if (dispute.state != DisputeState.OPEN && dispute.state != DisputeState.PROPOSED) {
            revert InvalidStatus();
        }

        TradeTypes.Trade memory trade = escrow.getTrade(tradeId);
        TradeTypes.Milestone memory milestone = escrow.getMilestone(tradeId, milestoneIndex);
        _validateSplit(trade, milestone, supplierAmount, buyerAmount, bondSlashAmount, bondRecipient);

        dispute.proposal = Proposal({
            supplierAmount: supplierAmount,
            buyerAmount: buyerAmount,
            bondSlashAmount: bondSlashAmount,
            bondRecipient: bondRecipient,
            evidenceHash: evidenceHash,
            proposedAt: uint64(block.timestamp)
        });
        dispute.state = DisputeState.PROPOSED;

        emit ResolutionProposed(tradeId, milestoneIndex, supplierAmount, buyerAmount, bondSlashAmount, evidenceHash);
    }

    /// @notice A trade party appeals the AI proposal to the human appeal arbitrator.
    function appeal(uint256 tradeId, uint256 milestoneIndex) external {
        Dispute storage dispute = _disputes[tradeId][milestoneIndex];
        if (dispute.state != DisputeState.PROPOSED) revert InvalidStatus();
        if (block.timestamp > uint256(dispute.proposal.proposedAt) + challengePeriod) revert ChallengeOver();

        TradeTypes.Trade memory trade = escrow.getTrade(tradeId);
        if (msg.sender != trade.buyer && msg.sender != trade.supplier) revert NotParty();

        dispute.state = DisputeState.APPEALED;
        emit DisputeAppealed(tradeId, milestoneIndex, msg.sender);
    }

    /// @notice Finalize an unchallenged AI proposal after the challenge window.
    function finalize(uint256 tradeId, uint256 milestoneIndex) external {
        Dispute storage dispute = _disputes[tradeId][milestoneIndex];
        if (dispute.state != DisputeState.PROPOSED) revert InvalidStatus();
        if (block.timestamp < uint256(dispute.proposal.proposedAt) + challengePeriod) {
            revert ChallengeNotOver();
        }
        _execute(tradeId, milestoneIndex, dispute.proposal, false);
        dispute.state = DisputeState.RESOLVED;
    }

    /// @notice Human appeal arbitrator replaces the AI proposal and finalizes immediately.
    function resolveAppeal(
        uint256 tradeId,
        uint256 milestoneIndex,
        uint256 supplierAmount,
        uint256 buyerAmount,
        uint256 bondSlashAmount,
        address bondRecipient,
        bytes32 evidenceHash
    ) external onlyAppealArbitrator {
        Dispute storage dispute = _disputes[tradeId][milestoneIndex];
        if (dispute.state != DisputeState.APPEALED) revert InvalidStatus();

        TradeTypes.Trade memory trade = escrow.getTrade(tradeId);
        TradeTypes.Milestone memory milestone = escrow.getMilestone(tradeId, milestoneIndex);
        _validateSplit(trade, milestone, supplierAmount, buyerAmount, bondSlashAmount, bondRecipient);

        Proposal memory proposal = Proposal({
            supplierAmount: supplierAmount,
            buyerAmount: buyerAmount,
            bondSlashAmount: bondSlashAmount,
            bondRecipient: bondRecipient,
            evidenceHash: evidenceHash,
            proposedAt: uint64(block.timestamp)
        });
        dispute.proposal = proposal;
        _execute(tradeId, milestoneIndex, proposal, true);
        dispute.state = DisputeState.RESOLVED;
    }

    function _validateSplit(
        TradeTypes.Trade memory trade,
        TradeTypes.Milestone memory milestone,
        uint256 supplierAmount,
        uint256 buyerAmount,
        uint256 bondSlashAmount,
        address bondRecipient
    ) internal pure {
        if (supplierAmount + buyerAmount != milestone.amount) revert InvalidSplit();
        if (bondSlashAmount > trade.supplierBond) revert BondTooHigh();
        if (bondSlashAmount > 0 && bondRecipient == address(0)) revert ZeroAddress();
    }

    function _execute(uint256 tradeId, uint256 milestoneIndex, Proposal memory proposal, bool viaAppeal) internal {
        TradeTypes.Trade memory trade = escrow.getTrade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.DISPUTED) revert InvalidStatus();
        if (proposal.bondSlashAmount > trade.supplierBond) revert BondTooHigh();

        if (proposal.bondSlashAmount > 0) {
            escrow.slashSupplierBond(tradeId, proposal.bondSlashAmount, proposal.bondRecipient);
        }
        escrow.resolveDispute(tradeId, milestoneIndex, proposal.supplierAmount, proposal.buyerAmount);

        emit DisputeFinalized(
            tradeId, milestoneIndex, proposal.supplierAmount, proposal.buyerAmount, proposal.bondSlashAmount, viaAppeal
        );
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function getDispute(uint256 tradeId, uint256 milestoneIndex) external view returns (Dispute memory) {
        return _disputes[tradeId][milestoneIndex];
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setArbitrator(address newArbitrator) external onlyOwner {
        if (newArbitrator == address(0)) revert ZeroAddress();
        arbitrator = newArbitrator;
        emit ArbitratorSet(newArbitrator);
    }

    function setAppealArbitrator(address newArbitrator) external onlyOwner {
        if (newArbitrator == address(0)) revert ZeroAddress();
        appealArbitrator = newArbitrator;
        emit AppealArbitratorSet(newArbitrator);
    }

    function setChallengePeriod(uint64 newPeriod) external onlyOwner {
        if (newPeriod < MIN_CHALLENGE_PERIOD || newPeriod > MAX_CHALLENGE_PERIOD) revert InvalidParam();
        uint64 old = challengePeriod;
        challengePeriod = newPeriod;
        emit ChallengePeriodSet(old, newPeriod);
    }
}
