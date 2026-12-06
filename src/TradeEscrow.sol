// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";

import {SupplierRegistry} from "./SupplierRegistry.sol";
import {TradeTypes} from "./libraries/TradeTypes.sol";

/**
 * @title TradeEscrow
 * @notice Milestone-based USDG escrow for cross-border trade between a buyer and a
 *         bonded supplier. AI document attestations release milestones after a
 *         challenge period; a dispute module can freeze and split a milestone.
 *
 * @dev Design notes:
 *      - Funds are non-custodial in the sense that only code paths can move them.
 *      - No upgradeable proxy: the rules are immutable; parameters are bounded.
 *      - `totalLiabilitiesByToken` must always be <= the token balance. The
 *        `isSolvent` view and the invariant tests check this.
 *      - Supplier bonds are held in SupplierRegistry and locked per trade.
 */
contract TradeEscrow is Ownable2Step, Pausable, ReentrancyGuard, EIP712 {
    using SafeERC20 for IERC20;

    // ---------------------------------------------------------------------
    // Constants & immutables
    // ---------------------------------------------------------------------

    bytes32 public constant DOCUMENT_ATTESTATION_TYPEHASH = keccak256(
        "DocumentAttestation(uint256 tradeId,uint256 milestoneIndex,bytes32 bundleHash,uint8 confidence,uint64 expiry,uint256 nonce)"
    );

    uint16 public constant MAX_FEE_BPS = 500; // 5%
    uint16 public constant MAX_MILESTONES = 5;
    uint64 public constant MAX_CHALLENGE_PERIOD = 30 days;
    uint64 public constant MAX_REFUND_GRACE_PERIOD = 30 days;

    SupplierRegistry public immutable registry;

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------

    address public feeRecipient;
    address public attestor;
    address public disputeModule;

    uint16 public feeBps;
    uint16 public minAttestationConfidence;
    uint16 public defaultSupplierBondBps;
    uint64 public challengePeriod;
    uint64 public refundGracePeriod;
    uint256 public maxTradeAmount;

    uint256 public nextTradeId = 1;

    mapping(address token => bool) public supportedToken;
    mapping(address token => uint256) public totalLiabilitiesByToken;
    mapping(uint256 tradeId => TradeTypes.Trade) private _trades;
    mapping(bytes32 digest => bool) public usedAttestationDigests;

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    error ZeroAddress();
    error ZeroAmount();
    error Unauthorized();
    error TradeNotFound();
    error InvalidParty();
    error InvalidStatus();
    error InvalidMilestones();
    error InvalidDeadline();
    error InvalidParam();
    error AmountTooLarge();
    error TokenNotSupported();
    error TokenNotSixDecimals();
    error SupplierNotActive();
    error NotBuyer();
    error NotSupplier();
    error BundleMismatch();
    error AlreadyReleased();
    error ChallengeNotOver();
    error OpenDispute();
    error LowConfidence();
    error SignatureExpired();
    error SignatureTooLong();
    error InvalidSignature();
    error DigestUsed();
    error FeeTooHigh();
    error InsufficientBalance();

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    event TradeCreated(
        uint256 indexed tradeId,
        address indexed buyer,
        address indexed supplier,
        address token,
        uint256 amount,
        uint256 supplierBond,
        uint256 milestoneCount,
        bytes32 termsHash
    );
    event TradeFunded(uint256 indexed tradeId, uint256 amount);
    event DocumentsSubmitted(
        uint256 indexed tradeId, uint256 indexed milestoneIndex, bytes32 bundleHash, string bundleURI
    );
    event DocumentsAttested(
        uint256 indexed tradeId,
        uint256 indexed milestoneIndex,
        bytes32 bundleHash,
        uint8 confidence,
        uint64 challengeDeadline,
        address indexed attestor,
        bytes32 digest
    );
    event MilestoneReleased(uint256 indexed tradeId, uint256 indexed milestoneIndex, uint256 grossAmount, uint256 fee);
    event TradeCompleted(uint256 indexed tradeId);
    event TradeCancelled(uint256 indexed tradeId);
    event TradeExpired(uint256 indexed tradeId);
    event Refunded(uint256 indexed tradeId, address indexed buyer, uint256 amount, uint256 bondSlashed);
    event DisputeFrozen(uint256 indexed tradeId, uint256 indexed milestoneIndex);
    event DisputeResolved(
        uint256 indexed tradeId, uint256 indexed milestoneIndex, uint256 supplierAmount, uint256 buyerAmount
    );
    event SupplierBondSlashed(
        uint256 indexed tradeId, address indexed supplier, uint256 amount, address indexed recipient
    );

    event FeeRecipientSet(address indexed recipient);
    event AttestorSet(address indexed attestor);
    event DisputeModuleSet(address indexed module);
    event FeeBpsSet(uint16 oldFeeBps, uint16 newFeeBps);
    event MinConfidenceSet(uint16 oldConfidence, uint16 newConfidence);
    event SupplierBondBpsSet(uint16 oldBps, uint16 newBps);
    event ChallengePeriodSet(uint64 oldPeriod, uint64 newPeriod);
    event RefundGracePeriodSet(uint64 oldPeriod, uint64 newPeriod);
    event MaxTradeAmountSet(uint256 oldMax, uint256 newMax);
    event TokenSupportSet(address indexed token, bool supported);

    // ---------------------------------------------------------------------
    // Modifiers
    // ---------------------------------------------------------------------

    modifier onlyDisputeModule() {
        if (msg.sender != disputeModule) revert Unauthorized();
        _;
    }

    // ---------------------------------------------------------------------
    // Constructor
    // ---------------------------------------------------------------------

    constructor(
        address initialOwner,
        SupplierRegistry _registry,
        address _feeRecipient,
        address _attestor,
        address _token
    ) Ownable(initialOwner) EIP712("Ponte", "1") {
        if (address(_registry) == address(0) || _feeRecipient == address(0) || _attestor == address(0)) {
            revert ZeroAddress();
        }
        if (_token == address(0)) revert ZeroAddress();
        if (IERC20Metadata(_token).decimals() != 6) revert TokenNotSixDecimals();

        registry = _registry;
        feeRecipient = _feeRecipient;
        attestor = _attestor;

        feeBps = 100; // 1%
        minAttestationConfidence = 80;
        defaultSupplierBondBps = 1_000; // 10% of trade value
        challengePeriod = 1 days;
        refundGracePeriod = 3 days;
        maxTradeAmount = 1_000_000 * 10 ** 6;

        supportedToken[_token] = true;
        emit TokenSupportSet(_token, true);
    }

    // ---------------------------------------------------------------------
    // Trade lifecycle
    // ---------------------------------------------------------------------

    struct CreateTradeParams {
        address supplier;
        address token;
        uint256 amount;
        uint16[] milestoneBps;
        uint64 fundingDeadline;
        uint64 docsDeadline;
        bytes32 termsHash;
        string termsURI;
    }

    /**
     * @notice Create a purchase order and lock the supplier's performance bond.
     * @param params Purchase order parameters (supplier, token, amount, milestone
     *        basis points, deadlines, terms hash/URI).
     */
    function createTrade(CreateTradeParams calldata params)
        external
        whenNotPaused
        nonReentrant
        returns (uint256 tradeId)
    {
        if (params.supplier == address(0) || params.supplier == msg.sender) revert InvalidParty();
        if (!supportedToken[params.token]) revert TokenNotSupported();
        if (params.amount == 0 || params.amount > maxTradeAmount) revert AmountTooLarge();
        if (params.fundingDeadline <= block.timestamp || params.docsDeadline <= params.fundingDeadline) {
            revert InvalidDeadline();
        }
        if (params.termsHash == bytes32(0)) revert InvalidParam();
        if (bytes(params.termsURI).length > 512) revert InvalidParam();
        if (!registry.isActive(params.supplier)) revert SupplierNotActive();

        uint256[] memory amounts = _previewMilestoneAmounts(params.amount, params.milestoneBps);
        uint256 bondAmount = (params.amount * defaultSupplierBondBps) / 10_000;
        if (bondAmount == 0) revert InvalidParam();

        registry.lockBond(params.supplier, bondAmount);

        tradeId = nextTradeId++;
        TradeTypes.Trade storage trade = _trades[tradeId];
        trade.id = tradeId;
        trade.buyer = msg.sender;
        trade.supplier = params.supplier;
        trade.token = params.token;
        trade.amount = params.amount;
        trade.supplierBond = bondAmount;
        trade.supplierBondBps = defaultSupplierBondBps;
        trade.createdAt = uint64(block.timestamp);
        trade.fundingDeadline = params.fundingDeadline;
        trade.docsDeadline = params.docsDeadline;
        trade.status = TradeTypes.TradeStatus.CREATED;
        trade.termsHash = params.termsHash;
        trade.termsURI = params.termsURI;

        uint256 length = params.milestoneBps.length;
        for (uint256 i; i < length; ++i) {
            trade.milestones
                .push(
                    TradeTypes.Milestone({
                        bps: params.milestoneBps[i],
                        amount: amounts[i],
                        docsRequired: true,
                        released: false,
                        disputed: false,
                        bundleHash: bytes32(0),
                        attestationHash: bytes32(0),
                        challengeDeadline: 0
                    })
                );
        }

        emit TradeCreated(
            tradeId, msg.sender, params.supplier, params.token, params.amount, bondAmount, length, params.termsHash
        );
    }

    /// @notice Fund the full PO amount. Must be called by the buyer before the funding deadline.
    function fundTrade(uint256 tradeId) external whenNotPaused nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.CREATED) revert InvalidStatus();
        if (msg.sender != trade.buyer) revert NotBuyer();
        if (block.timestamp > trade.fundingDeadline) revert InvalidDeadline();

        IERC20(trade.token).safeTransferFrom(msg.sender, address(this), trade.amount);
        trade.status = TradeTypes.TradeStatus.FUNDED;
        totalLiabilitiesByToken[trade.token] += trade.amount;

        emit TradeFunded(tradeId, trade.amount);
    }

    /// @notice Supplier submits the document bundle hash for a milestone.
    function submitDocuments(uint256 tradeId, uint256 milestoneIndex, bytes32 bundleHash, string calldata bundleURI)
        external
        whenNotPaused
    {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED) {
            revert InvalidStatus();
        }
        if (msg.sender != trade.supplier) revert NotSupplier();
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();
        if (block.timestamp > trade.docsDeadline) revert InvalidDeadline();

        TradeTypes.Milestone storage milestone = trade.milestones[milestoneIndex];
        if (milestone.released) revert AlreadyReleased();
        if (milestone.disputed) revert OpenDispute();
        if (milestone.challengeDeadline != 0) revert InvalidStatus();
        if (bundleHash == bytes32(0)) revert InvalidParam();
        if (bytes(bundleURI).length > 512) revert InvalidParam();

        milestone.bundleHash = bundleHash;
        milestone.attestationHash = bytes32(0);
        trade.status = TradeTypes.TradeStatus.DOCS_SUBMITTED;

        emit DocumentsSubmitted(tradeId, milestoneIndex, bundleHash, bundleURI);
    }

    /**
     * @notice Attestor (AI agent) signs the document verification result. Starts the
     *         challenge window; the milestone cannot be released before it ends.
     */
    function attestDocuments(
        uint256 tradeId,
        uint256 milestoneIndex,
        bytes32 bundleHash,
        uint8 confidence,
        uint64 expiry,
        uint256 nonce,
        bytes calldata signature
    ) external whenNotPaused {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED) {
            revert InvalidStatus();
        }
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();

        TradeTypes.Milestone storage milestone = trade.milestones[milestoneIndex];
        if (milestone.released) revert AlreadyReleased();
        if (milestone.disputed) revert OpenDispute();
        if (milestone.bundleHash != bundleHash) revert BundleMismatch();
        if (milestone.challengeDeadline != 0) revert InvalidStatus();
        if (confidence > 100 || confidence < minAttestationConfidence) revert LowConfidence();
        if (expiry < block.timestamp) revert SignatureExpired();
        if (expiry > block.timestamp + 1 days) revert SignatureTooLong();

        bytes32 digest = hashAttestation(tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce);
        if (usedAttestationDigests[digest]) revert DigestUsed();

        (address signer, ECDSA.RecoverError error,) = ECDSA.tryRecover(digest, signature);
        if (error != ECDSA.RecoverError.NoError || signer != attestor) revert InvalidSignature();

        usedAttestationDigests[digest] = true;
        milestone.attestationHash = digest;
        milestone.challengeDeadline = uint64(block.timestamp) + challengePeriod;
        trade.status = TradeTypes.TradeStatus.DOCS_SUBMITTED;

        emit DocumentsAttested(
            tradeId, milestoneIndex, bundleHash, confidence, milestone.challengeDeadline, signer, digest
        );
    }

    /// @notice Release a milestone after its challenge window, unless a dispute is open.
    function releaseMilestone(uint256 tradeId, uint256 milestoneIndex) external whenNotPaused nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (
            trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED
                && trade.status != TradeTypes.TradeStatus.RESOLVED
        ) {
            revert InvalidStatus();
        }
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();

        TradeTypes.Milestone storage milestone = trade.milestones[milestoneIndex];
        if (milestone.released) revert AlreadyReleased();
        if (milestone.disputed) revert OpenDispute();
        if (_hasOpenDispute(trade)) revert OpenDispute();
        if (milestone.challengeDeadline == 0 || block.timestamp < milestone.challengeDeadline) {
            revert ChallengeNotOver();
        }

        uint256 gross = milestone.amount;
        uint256 fee = (gross * feeBps) / 10_000;
        uint256 net = gross - fee;

        milestone.released = true;
        trade.releasedAmount += gross;
        totalLiabilitiesByToken[trade.token] -= gross;

        if (fee > 0) {
            IERC20(trade.token).safeTransfer(feeRecipient, fee);
        }
        IERC20(trade.token).safeTransfer(trade.supplier, net);

        if (trade.releasedAmount == trade.amount) {
            trade.status = TradeTypes.TradeStatus.COMPLETED;
            _releaseBond(trade);
            if (!trade.disputedEver) {
                registry.recordTrade(trade.supplier, true);
            }
            emit TradeCompleted(tradeId);
        } else if (trade.status != TradeTypes.TradeStatus.RESOLVED) {
            trade.status = TradeTypes.TradeStatus.DOCS_SUBMITTED;
        }

        emit MilestoneReleased(tradeId, milestoneIndex, gross, fee);
    }

    /// @notice Cancel an unfunded trade. Either party may cancel.
    function cancelTrade(uint256 tradeId) external whenNotPaused nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.CREATED) revert InvalidStatus();
        if (msg.sender != trade.buyer && msg.sender != trade.supplier) revert Unauthorized();

        trade.status = TradeTypes.TradeStatus.CANCELLED;
        _releaseBond(trade);

        emit TradeCancelled(tradeId);
    }

    /// @notice Mark an unfunded trade as expired after its funding deadline. Anyone may call.
    function expireUnfunded(uint256 tradeId) external whenNotPaused nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.CREATED) revert InvalidStatus();
        if (block.timestamp <= trade.fundingDeadline) revert InvalidDeadline();

        trade.status = TradeTypes.TradeStatus.EXPIRED;
        _releaseBond(trade);

        emit TradeExpired(tradeId);
    }

    /**
     * @notice Buyer reclaims the unreleased amount if the supplier misses the docs
     *         deadline and no dispute was ever opened. A portion of the bond is
     *         slashed to the buyer, capped at the remaining amount.
     */
    function claimExpiredRefund(uint256 tradeId) external whenNotPaused nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED) {
            revert InvalidStatus();
        }
        if (block.timestamp <= uint256(trade.docsDeadline) + refundGracePeriod) revert InvalidDeadline();
        if (trade.disputedEver) revert OpenDispute();

        uint256 remaining = trade.amount - trade.releasedAmount;
        if (remaining == 0) revert ZeroAmount();

        trade.releasedAmount = trade.amount;
        trade.status = TradeTypes.TradeStatus.REFUNDED;
        totalLiabilitiesByToken[trade.token] -= remaining;

        IERC20(trade.token).safeTransfer(trade.buyer, remaining);

        uint256 bond = trade.supplierBond;
        uint256 slashAmount = bond < remaining ? bond : remaining;
        trade.supplierBond = 0;

        if (slashAmount > 0) {
            registry.slashBond(trade.supplier, slashAmount, trade.buyer);
        }
        uint256 unlockAmount = bond - slashAmount;
        if (unlockAmount > 0) {
            registry.unlockBond(trade.supplier, unlockAmount);
        }
        registry.recordTrade(trade.supplier, false);

        emit Refunded(tradeId, trade.buyer, remaining, slashAmount);
    }

    // ---------------------------------------------------------------------
    // Dispute hooks (called by DisputeModule)
    // ---------------------------------------------------------------------

    /// @notice Freeze a milestone while a dispute is open.
    function freezeForDispute(uint256 tradeId, uint256 milestoneIndex) external onlyDisputeModule nonReentrant {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (
            trade.status != TradeTypes.TradeStatus.FUNDED && trade.status != TradeTypes.TradeStatus.DOCS_SUBMITTED
                && trade.status != TradeTypes.TradeStatus.RESOLVED
        ) {
            revert InvalidStatus();
        }
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();

        TradeTypes.Milestone storage milestone = trade.milestones[milestoneIndex];
        if (milestone.released) revert AlreadyReleased();
        if (milestone.disputed) revert InvalidStatus();

        if (!trade.disputedEver) {
            trade.disputedEver = true;
            registry.recordTrade(trade.supplier, false);
        }
        milestone.disputed = true;
        trade.status = TradeTypes.TradeStatus.DISPUTED;

        emit DisputeFrozen(tradeId, milestoneIndex);
    }

    /// @notice Resolve a frozen milestone: split its amount between supplier and buyer.
    function resolveDispute(uint256 tradeId, uint256 milestoneIndex, uint256 supplierAmount, uint256 buyerAmount)
        external
        onlyDisputeModule
        nonReentrant
    {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.DISPUTED) revert InvalidStatus();
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();

        TradeTypes.Milestone storage milestone = trade.milestones[milestoneIndex];
        if (!milestone.disputed) revert InvalidStatus();
        if (supplierAmount + buyerAmount != milestone.amount) revert InvalidParam();

        milestone.disputed = false;
        milestone.released = true;
        trade.releasedAmount += milestone.amount;
        totalLiabilitiesByToken[trade.token] -= milestone.amount;

        if (supplierAmount > 0) {
            IERC20(trade.token).safeTransfer(trade.supplier, supplierAmount);
        }
        if (buyerAmount > 0) {
            IERC20(trade.token).safeTransfer(trade.buyer, buyerAmount);
        }

        if (trade.releasedAmount == trade.amount) {
            trade.status = TradeTypes.TradeStatus.COMPLETED;
            _releaseBond(trade);
            if (!trade.disputedEver) {
                registry.recordTrade(trade.supplier, true);
            }
        } else {
            trade.status = TradeTypes.TradeStatus.RESOLVED;
        }

        emit DisputeResolved(tradeId, milestoneIndex, supplierAmount, buyerAmount);
    }

    /// @notice Slash part of the supplier bond during a dispute. The remaining bond
    ///         stays locked until the trade completes or is refunded.
    function slashSupplierBond(uint256 tradeId, uint256 amount, address recipient)
        external
        onlyDisputeModule
        nonReentrant
    {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();

        TradeTypes.Trade storage trade = _trade(tradeId);
        if (trade.status != TradeTypes.TradeStatus.DISPUTED) revert InvalidStatus();
        if (amount > trade.supplierBond) revert InvalidParam();
        trade.supplierBond -= amount;

        registry.slashBond(trade.supplier, amount, recipient);

        emit SupplierBondSlashed(tradeId, trade.supplier, amount, recipient);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function getTrade(uint256 tradeId) external view returns (TradeTypes.Trade memory) {
        return _trade(tradeId);
    }

    function getMilestones(uint256 tradeId) external view returns (TradeTypes.Milestone[] memory) {
        return _trade(tradeId).milestones;
    }

    function getMilestone(uint256 tradeId, uint256 milestoneIndex) external view returns (TradeTypes.Milestone memory) {
        TradeTypes.Trade storage trade = _trade(tradeId);
        if (milestoneIndex >= trade.milestones.length) revert InvalidParam();
        return trade.milestones[milestoneIndex];
    }

    function getTradeCount() external view returns (uint256) {
        return nextTradeId - 1;
    }

    function previewMilestoneAmounts(uint256 amount, uint16[] calldata milestoneBps)
        external
        pure
        returns (uint256[] memory)
    {
        return _previewMilestoneAmounts(amount, milestoneBps);
    }

    function hashAttestation(
        uint256 tradeId,
        uint256 milestoneIndex,
        bytes32 bundleHash,
        uint8 confidence,
        uint64 expiry,
        uint256 nonce
    ) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    DOCUMENT_ATTESTATION_TYPEHASH, tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce
                )
            )
        );
    }

    function isSolvent(address token) external view returns (bool) {
        return IERC20(token).balanceOf(address(this)) >= totalLiabilitiesByToken[token];
    }

    function hasOpenDispute(uint256 tradeId) external view returns (bool) {
        return _hasOpenDispute(_trade(tradeId));
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setFeeRecipient(address newFeeRecipient) external onlyOwner {
        if (newFeeRecipient == address(0)) revert ZeroAddress();
        feeRecipient = newFeeRecipient;
        emit FeeRecipientSet(newFeeRecipient);
    }

    function setAttestor(address newAttestor) external onlyOwner {
        if (newAttestor == address(0)) revert ZeroAddress();
        attestor = newAttestor;
        emit AttestorSet(newAttestor);
    }

    function setDisputeModule(address newDisputeModule) external onlyOwner {
        disputeModule = newDisputeModule;
        emit DisputeModuleSet(newDisputeModule);
    }

    function setFeeBps(uint16 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh();
        uint16 old = feeBps;
        feeBps = newFeeBps;
        emit FeeBpsSet(old, newFeeBps);
    }

    function setMinAttestationConfidence(uint16 newConfidence) external onlyOwner {
        if (newConfidence > 100) revert InvalidParam();
        uint16 old = minAttestationConfidence;
        minAttestationConfidence = newConfidence;
        emit MinConfidenceSet(old, newConfidence);
    }

    function setDefaultSupplierBondBps(uint16 newBps) external onlyOwner {
        if (newBps == 0 || newBps > 5_000) revert InvalidParam();
        uint16 old = defaultSupplierBondBps;
        defaultSupplierBondBps = newBps;
        emit SupplierBondBpsSet(old, newBps);
    }

    function setChallengePeriod(uint64 newPeriod) external onlyOwner {
        if (newPeriod < 1 minutes || newPeriod > MAX_CHALLENGE_PERIOD) revert InvalidParam();
        uint64 old = challengePeriod;
        challengePeriod = newPeriod;
        emit ChallengePeriodSet(old, newPeriod);
    }

    function setRefundGracePeriod(uint64 newPeriod) external onlyOwner {
        if (newPeriod < 1 hours || newPeriod > MAX_REFUND_GRACE_PERIOD) revert InvalidParam();
        uint64 old = refundGracePeriod;
        refundGracePeriod = newPeriod;
        emit RefundGracePeriodSet(old, newPeriod);
    }

    function setMaxTradeAmount(uint256 newMax) external onlyOwner {
        if (newMax == 0) revert InvalidParam();
        uint256 old = maxTradeAmount;
        maxTradeAmount = newMax;
        emit MaxTradeAmountSet(old, newMax);
    }

    function setSupportedToken(address token, bool supported) external onlyOwner {
        if (token == address(0)) revert ZeroAddress();
        if (supported && IERC20Metadata(token).decimals() != 6) revert TokenNotSixDecimals();
        supportedToken[token] = supported;
        emit TokenSupportSet(token, supported);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Rescue tokens above the escrow's liabilities.
    function rescueToken(address token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        uint256 balance = IERC20(token).balanceOf(address(this));
        uint256 liabilities = totalLiabilitiesByToken[token];
        if (amount > balance - liabilities) revert InsufficientBalance();
        IERC20(token).safeTransfer(to, amount);
    }

    // ---------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------

    function _trade(uint256 tradeId) internal view returns (TradeTypes.Trade storage trade) {
        trade = _trades[tradeId];
        if (trade.id == 0) revert TradeNotFound();
    }

    function _previewMilestoneAmounts(uint256 amount, uint16[] calldata milestoneBps)
        internal
        pure
        returns (uint256[] memory amounts)
    {
        uint256 length = milestoneBps.length;
        if (amount == 0 || length == 0 || length > MAX_MILESTONES) revert InvalidMilestones();

        uint256 sumBps;
        for (uint256 i; i < length; ++i) {
            if (milestoneBps[i] == 0) revert InvalidMilestones();
            sumBps += milestoneBps[i];
        }
        if (sumBps != 10_000) revert InvalidMilestones();

        amounts = new uint256[](length);
        uint256 allocated;
        for (uint256 i; i < length; ++i) {
            uint256 milestoneAmount = i == length - 1 ? amount - allocated : (amount * milestoneBps[i]) / 10_000;
            if (milestoneAmount == 0) revert InvalidMilestones();
            amounts[i] = milestoneAmount;
            allocated += milestoneAmount;
        }
    }

    function _hasOpenDispute(TradeTypes.Trade storage trade) internal view returns (bool) {
        if (trade.status == TradeTypes.TradeStatus.DISPUTED) return true;
        uint256 length = trade.milestones.length;
        for (uint256 i; i < length; ++i) {
            if (trade.milestones[i].disputed) return true;
        }
        return false;
    }

    function _releaseBond(TradeTypes.Trade storage trade) internal {
        uint256 amount = trade.supplierBond;
        if (amount == 0) return;
        trade.supplierBond = 0;
        registry.unlockBond(trade.supplier, amount);
    }
}
