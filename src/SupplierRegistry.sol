// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title SupplierRegistry
 * @notice Supplier profiles and USDG performance bonds.
 * @dev The escrow contract is the only address allowed to lock/unlock/slash bonds.
 *      Bonds are held by this contract; `totalBonds` tracks the sum of all supplier
 *      bonds so the registry can prove solvency on-chain.
 */
contract SupplierRegistry is Ownable2Step, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum SupplierStatus {
        NONE,
        PENDING,
        ACTIVE,
        SUSPENDED,
        BANNED
    }

    struct Supplier {
        string metadataURI;
        uint256 bond;
        uint256 lockedBond;
        uint256 completedTrades;
        uint256 disputedTrades;
        uint256 slashedAmount;
        SupplierStatus status;
        uint64 registeredAt;
        uint64 updatedAt;
    }

    IERC20 public immutable bondToken;
    uint256 public minBond;
    uint256 public totalBonds;
    uint256 public supplierCount;

    mapping(address supplier => Supplier) private _suppliers;
    mapping(address operator => bool) public escrowOperators;

    error ZeroAddress();
    error ZeroAmount();
    error InvalidStatus();
    error AlreadyRegistered();
    error NotRegistered();
    error Unauthorized();
    error BondTooLow(uint256 required, uint256 provided);
    error InsufficientAvailableBond(uint256 available, uint256 requested);
    error InsufficientLockedBond(uint256 locked, uint256 requested);
    error MetadataTooLong();
    error EmptyMetadata();
    error MinBondTooLow();

    event SupplierRegistered(address indexed supplier, uint256 bond, SupplierStatus status, string metadataURI);
    event SupplierStatusChanged(address indexed supplier, SupplierStatus oldStatus, SupplierStatus newStatus);
    event BondToppedUp(address indexed supplier, uint256 amount, uint256 newBond);
    event BondWithdrawn(address indexed supplier, uint256 amount, uint256 newBond);
    event BondLocked(address indexed supplier, uint256 amount, uint256 lockedBond);
    event BondUnlocked(address indexed supplier, uint256 amount, uint256 lockedBond);
    event BondSlashed(address indexed supplier, uint256 amount, address indexed recipient, uint256 remainingBond);
    event TradeRecorded(address indexed supplier, bool completed);
    event EscrowOperatorSet(address indexed operator, bool allowed);
    event MinBondSet(uint256 oldMinBond, uint256 newMinBond);

    modifier onlyEscrowOperator() {
        if (!escrowOperators[msg.sender]) revert Unauthorized();
        _;
    }

    constructor(address initialOwner, IERC20 _bondToken, uint256 _minBond) Ownable(initialOwner) {
        if (address(_bondToken) == address(0)) revert ZeroAddress();
        if (_minBond == 0) revert MinBondTooLow();
        bondToken = _bondToken;
        minBond = _minBond;
    }

    // ---------------------------------------------------------------------
    // Supplier actions
    // ---------------------------------------------------------------------

    function registerSupplier(string calldata metadataURI, uint256 bondAmount) external whenNotPaused nonReentrant {
        if (_suppliers[msg.sender].status != SupplierStatus.NONE) revert AlreadyRegistered();
        if (bondAmount == 0) revert ZeroAmount();
        _validateMetadata(metadataURI);

        bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);

        SupplierStatus status = bondAmount >= minBond ? SupplierStatus.ACTIVE : SupplierStatus.PENDING;
        _suppliers[msg.sender] = Supplier({
            metadataURI: metadataURI,
            bond: bondAmount,
            lockedBond: 0,
            completedTrades: 0,
            disputedTrades: 0,
            slashedAmount: 0,
            status: status,
            registeredAt: uint64(block.timestamp),
            updatedAt: uint64(block.timestamp)
        });
        totalBonds += bondAmount;
        supplierCount += 1;

        emit SupplierRegistered(msg.sender, bondAmount, status, metadataURI);
    }

    function topUpBond(uint256 amount) external whenNotPaused nonReentrant {
        Supplier storage supplier = _suppliers[msg.sender];
        if (supplier.status == SupplierStatus.NONE) revert NotRegistered();
        if (supplier.status == SupplierStatus.BANNED) revert InvalidStatus();
        if (amount == 0) revert ZeroAmount();

        bondToken.safeTransferFrom(msg.sender, address(this), amount);
        supplier.bond += amount;
        supplier.updatedAt = uint64(block.timestamp);
        totalBonds += amount;

        if (supplier.status == SupplierStatus.PENDING && supplier.bond >= minBond) {
            _setStatus(msg.sender, supplier, SupplierStatus.ACTIVE);
        }

        emit BondToppedUp(msg.sender, amount, supplier.bond);
    }

    function withdrawBond(uint256 amount) external whenNotPaused nonReentrant {
        Supplier storage supplier = _suppliers[msg.sender];
        if (supplier.status == SupplierStatus.NONE) revert NotRegistered();
        if (amount == 0) revert ZeroAmount();

        uint256 available = supplier.bond - supplier.lockedBond;
        if (amount > available) revert InsufficientAvailableBond(available, amount);

        supplier.bond -= amount;
        supplier.updatedAt = uint64(block.timestamp);
        totalBonds -= amount;

        if (supplier.status == SupplierStatus.ACTIVE && supplier.bond < minBond) {
            _setStatus(msg.sender, supplier, SupplierStatus.PENDING);
        }

        bondToken.safeTransfer(msg.sender, amount);
        emit BondWithdrawn(msg.sender, amount, supplier.bond);
    }

    // ---------------------------------------------------------------------
    // Escrow operator actions
    // ---------------------------------------------------------------------

    function lockBond(address supplierAddress, uint256 amount) external onlyEscrowOperator {
        if (amount == 0) revert ZeroAmount();
        Supplier storage supplier = _suppliers[supplierAddress];
        if (supplier.status != SupplierStatus.ACTIVE) revert InvalidStatus();

        uint256 available = supplier.bond - supplier.lockedBond;
        if (amount > available) revert InsufficientAvailableBond(available, amount);

        supplier.lockedBond += amount;
        supplier.updatedAt = uint64(block.timestamp);
        emit BondLocked(supplierAddress, amount, supplier.lockedBond);
    }

    function unlockBond(address supplierAddress, uint256 amount) external onlyEscrowOperator {
        if (amount == 0) return;
        Supplier storage supplier = _suppliers[supplierAddress];
        if (amount > supplier.lockedBond) revert InsufficientLockedBond(supplier.lockedBond, amount);

        supplier.lockedBond -= amount;
        supplier.updatedAt = uint64(block.timestamp);
        emit BondUnlocked(supplierAddress, amount, supplier.lockedBond);
    }

    function slashBond(address supplierAddress, uint256 amount, address recipient)
        external
        onlyEscrowOperator
        nonReentrant
    {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();

        Supplier storage supplier = _suppliers[supplierAddress];
        if (amount > supplier.lockedBond) revert InsufficientLockedBond(supplier.lockedBond, amount);

        supplier.bond -= amount;
        supplier.lockedBond -= amount;
        supplier.slashedAmount += amount;
        supplier.updatedAt = uint64(block.timestamp);
        totalBonds -= amount;

        if (supplier.status == SupplierStatus.ACTIVE && supplier.bond < minBond) {
            _setStatus(supplierAddress, supplier, SupplierStatus.PENDING);
        }

        bondToken.safeTransfer(recipient, amount);
        emit BondSlashed(supplierAddress, amount, recipient, supplier.bond);
    }

    function recordTrade(address supplierAddress, bool completed) external onlyEscrowOperator {
        Supplier storage supplier = _suppliers[supplierAddress];
        if (supplier.status == SupplierStatus.NONE) revert NotRegistered();
        if (completed) {
            supplier.completedTrades += 1;
        } else {
            supplier.disputedTrades += 1;
        }
        supplier.updatedAt = uint64(block.timestamp);
        emit TradeRecorded(supplierAddress, completed);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setEscrowOperator(address operator, bool allowed) external onlyOwner {
        if (operator == address(0)) revert ZeroAddress();
        escrowOperators[operator] = allowed;
        emit EscrowOperatorSet(operator, allowed);
    }

    function setMinBond(uint256 newMinBond) external onlyOwner {
        if (newMinBond == 0) revert MinBondTooLow();
        uint256 old = minBond;
        minBond = newMinBond;
        emit MinBondSet(old, newMinBond);
    }

    function setStatus(address supplierAddress, SupplierStatus newStatus) external onlyOwner {
        Supplier storage supplier = _suppliers[supplierAddress];
        if (supplier.status == SupplierStatus.NONE) revert NotRegistered();
        if (newStatus == SupplierStatus.ACTIVE && supplier.bond < minBond) {
            revert BondTooLow(minBond, supplier.bond);
        }
        _setStatus(supplierAddress, supplier, newStatus);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Rescue non-bond tokens accidentally sent to the registry.
    function rescueToken(address token, address to, uint256 amount) external onlyOwner {
        if (token == address(bondToken)) revert Unauthorized();
        if (to == address(0)) revert ZeroAddress();
        IERC20(token).safeTransfer(to, amount);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function getSupplier(address supplierAddress) external view returns (Supplier memory) {
        return _suppliers[supplierAddress];
    }

    function isActive(address supplierAddress) public view returns (bool) {
        Supplier storage supplier = _suppliers[supplierAddress];
        return supplier.status == SupplierStatus.ACTIVE && supplier.bond >= minBond;
    }

    function availableBond(address supplierAddress) external view returns (uint256) {
        Supplier storage supplier = _suppliers[supplierAddress];
        return supplier.bond - supplier.lockedBond;
    }

    /// @notice The registry is solvent when it holds at least all supplier bonds.
    function isSolvent() external view returns (bool) {
        return bondToken.balanceOf(address(this)) >= totalBonds;
    }

    // ---------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------

    function _setStatus(address supplierAddress, Supplier storage supplier, SupplierStatus newStatus) internal {
        SupplierStatus old = supplier.status;
        if (old == newStatus) return;
        supplier.status = newStatus;
        supplier.updatedAt = uint64(block.timestamp);
        emit SupplierStatusChanged(supplierAddress, old, newStatus);
    }

    function _validateMetadata(string calldata metadataURI) internal pure {
        uint256 length = bytes(metadataURI).length;
        if (length == 0) revert EmptyMetadata();
        if (length > 512) revert MetadataTooLong();
    }
}
