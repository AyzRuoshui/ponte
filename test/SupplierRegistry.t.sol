// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MockUSDG} from "../src/MockUSDG.sol";
import {SupplierRegistry} from "../src/SupplierRegistry.sol";

contract SupplierRegistryTest is Test {
    MockUSDG internal usdg;
    SupplierRegistry internal registry;

    address internal supplier = makeAddr("supplier");
    address internal operator = makeAddr("operator");
    address internal buyer = makeAddr("buyer");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant MIN_BOND = 1_000 * 10 ** 6;

    function setUp() public {
        usdg = new MockUSDG(address(this));
        registry = new SupplierRegistry(address(this), IERC20(address(usdg)), MIN_BOND);
        registry.setEscrowOperator(operator, true);

        usdg.mint(supplier, 10_000 * 10 ** 6);
        vm.prank(supplier);
        usdg.approve(address(registry), type(uint256).max);
    }

    function _register(uint256 bondAmount) internal {
        vm.prank(supplier);
        registry.registerSupplier("ipfs://supplier", bondAmount);
    }

    function testRegisterWithMinBondBecomesActive() public {
        _register(MIN_BOND);

        SupplierRegistry.Supplier memory profile = registry.getSupplier(supplier);
        assertEq(uint8(profile.status), uint8(SupplierRegistry.SupplierStatus.ACTIVE));
        assertEq(profile.bond, MIN_BOND);
        assertEq(profile.metadataURI, "ipfs://supplier");
        assertEq(registry.totalBonds(), MIN_BOND);
        assertEq(registry.supplierCount(), 1);
        assertTrue(registry.isActive(supplier));
        assertTrue(registry.isSolvent());
    }

    function testRegisterBelowMinStaysPendingUntilTopUp() public {
        _register(500 * 10 ** 6);
        assertEq(uint8(registry.getSupplier(supplier).status), uint8(SupplierRegistry.SupplierStatus.PENDING));
        assertFalse(registry.isActive(supplier));

        vm.prank(supplier);
        registry.topUpBond(600 * 10 ** 6);

        assertEq(uint8(registry.getSupplier(supplier).status), uint8(SupplierRegistry.SupplierStatus.ACTIVE));
        assertEq(registry.getSupplier(supplier).bond, 1_100 * 10 ** 6);
    }

    function testDuplicateRegistrationReverts() public {
        _register(MIN_BOND);

        vm.prank(supplier);
        vm.expectRevert(SupplierRegistry.AlreadyRegistered.selector);
        registry.registerSupplier("ipfs://again", MIN_BOND);
    }

    function testWithdrawOnlyAvailableBond() public {
        _register(2_000 * 10 ** 6);

        vm.prank(operator);
        registry.lockBond(supplier, 1_500 * 10 ** 6);

        vm.prank(supplier);
        vm.expectRevert(
            abi.encodeWithSelector(SupplierRegistry.InsufficientAvailableBond.selector, 500 * 10 ** 6, 600 * 10 ** 6)
        );
        registry.withdrawBond(600 * 10 ** 6);

        vm.prank(supplier);
        registry.withdrawBond(500 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).bond, 1_500 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).lockedBond, 1_500 * 10 ** 6);
    }

    function testLockUnlockAndSlash() public {
        _register(2_000 * 10 ** 6);

        vm.prank(operator);
        registry.lockBond(supplier, 1_000 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).lockedBond, 1_000 * 10 ** 6);
        assertEq(registry.availableBond(supplier), 1_000 * 10 ** 6);

        vm.prank(operator);
        registry.unlockBond(supplier, 400 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).lockedBond, 600 * 10 ** 6);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        vm.prank(operator);
        registry.slashBond(supplier, 600 * 10 ** 6, buyer);

        SupplierRegistry.Supplier memory profile = registry.getSupplier(supplier);
        assertEq(profile.bond, 1_400 * 10 ** 6);
        assertEq(profile.lockedBond, 0);
        assertEq(profile.slashedAmount, 600 * 10 ** 6);
        assertEq(usdg.balanceOf(buyer), buyerBefore + 600 * 10 ** 6);
        assertEq(registry.totalBonds(), 1_400 * 10 ** 6);
    }

    function testOnlyOperatorCanLock() public {
        _register(MIN_BOND);

        vm.prank(stranger);
        vm.expectRevert(SupplierRegistry.Unauthorized.selector);
        registry.lockBond(supplier, 1);
    }

    function testCannotLockBeyondAvailable() public {
        _register(MIN_BOND);

        vm.prank(operator);
        vm.expectRevert(
            abi.encodeWithSelector(SupplierRegistry.InsufficientAvailableBond.selector, MIN_BOND, MIN_BOND + 1)
        );
        registry.lockBond(supplier, MIN_BOND + 1);
    }

    function testRecordTrade() public {
        _register(MIN_BOND);

        vm.prank(operator);
        registry.recordTrade(supplier, true);
        vm.prank(operator);
        registry.recordTrade(supplier, false);

        SupplierRegistry.Supplier memory profile = registry.getSupplier(supplier);
        assertEq(profile.completedTrades, 1);
        assertEq(profile.disputedTrades, 1);
    }

    function testSetStatusRequiresBondForActive() public {
        _register(500 * 10 ** 6);

        vm.expectRevert(abi.encodeWithSelector(SupplierRegistry.BondTooLow.selector, MIN_BOND, 500 * 10 ** 6));
        registry.setStatus(supplier, SupplierRegistry.SupplierStatus.ACTIVE);
    }

    function testPauseBlocksRegistrationButNotSettlement() public {
        _register(MIN_BOND);
        registry.pause();

        vm.prank(supplier);
        vm.expectRevert();
        registry.withdrawBond(1);

        // Lock/unlock are not pausable so existing trades can settle.
        vm.prank(operator);
        registry.lockBond(supplier, 100 * 10 ** 6);
        vm.prank(operator);
        registry.unlockBond(supplier, 100 * 10 ** 6);
    }

    function testRescueOnlyNonBondToken() public {
        MockUSDG other = new MockUSDG(address(this));
        other.mint(address(registry), 50 * 10 ** 6);

        registry.rescueToken(address(other), buyer, 50 * 10 ** 6);
        assertEq(other.balanceOf(buyer), 50 * 10 ** 6);

        vm.expectRevert(SupplierRegistry.Unauthorized.selector);
        registry.rescueToken(address(usdg), buyer, 1);
    }
}
