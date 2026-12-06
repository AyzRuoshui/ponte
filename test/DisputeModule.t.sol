// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MockUSDG} from "../src/MockUSDG.sol";
import {SupplierRegistry} from "../src/SupplierRegistry.sol";
import {TradeEscrow} from "../src/TradeEscrow.sol";
import {DisputeModule} from "../src/DisputeModule.sol";
import {TradeTypes} from "../src/libraries/TradeTypes.sol";

contract DisputeModuleTest is Test {
    MockUSDG internal usdg;
    SupplierRegistry internal registry;
    TradeEscrow internal escrow;
    DisputeModule internal module;

    address internal buyer = makeAddr("buyer");
    address internal supplier = makeAddr("supplier");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal attestor = makeAddr("attestor");
    address internal arbitrator = makeAddr("arbitrator");
    address internal appealArbitrator = makeAddr("appealArbitrator");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant MIN_BOND = 1_000 * 10 ** 6;
    uint256 internal constant SUPPLIER_BOND = 10_000 * 10 ** 6;
    uint256 internal constant TRADE_AMOUNT = 10_000 * 10 ** 6;
    uint64 internal constant CHALLENGE = 1 days;

    function setUp() public {
        usdg = new MockUSDG(address(this));
        registry = new SupplierRegistry(address(this), IERC20(address(usdg)), MIN_BOND);
        escrow = new TradeEscrow(address(this), registry, feeRecipient, attestor, address(usdg));
        module = new DisputeModule(address(escrow), arbitrator, appealArbitrator, CHALLENGE);

        registry.setEscrowOperator(address(escrow), true);
        escrow.setDisputeModule(address(module));

        usdg.mint(buyer, 1_000_000 * 10 ** 6);
        usdg.mint(supplier, SUPPLIER_BOND);

        vm.startPrank(supplier);
        usdg.approve(address(registry), type(uint256).max);
        registry.registerSupplier("ipfs://supplier/profile", SUPPLIER_BOND);
        vm.stopPrank();

        vm.prank(buyer);
        usdg.approve(address(escrow), type(uint256).max);
    }

    function _bps3() internal pure returns (uint16[] memory bps) {
        bps = new uint16[](3);
        bps[0] = 3_000;
        bps[1] = 6_000;
        bps[2] = 1_000;
    }

    function _createFunded() internal returns (uint256 id) {
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: TRADE_AMOUNT,
            milestoneBps: _bps3(),
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("ponte-terms"),
            termsURI: "ipfs://ponte/terms"
        });
        vm.prank(buyer);
        id = escrow.createTrade(params);
        vm.prank(buyer);
        escrow.fundTrade(id);
    }

    function _open(uint256 id, uint256 milestoneIndex) internal {
        vm.prank(buyer);
        module.openDispute(id, milestoneIndex, keccak256("missing documents"));
    }

    function testOpenDisputeFreezesMilestone() public {
        uint256 id = _createFunded();
        _open(id, 0);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.DISPUTED));
        assertTrue(trade.milestones[0].disputed);
        assertTrue(trade.disputedEver);

        DisputeModule.Dispute memory dispute = module.getDispute(id, 0);
        assertEq(dispute.opener, buyer);
        assertEq(dispute.reasonHash, keccak256("missing documents"));
        assertEq(uint8(dispute.state), uint8(DisputeModule.DisputeState.OPEN));
    }

    function testOnlyTradePartyCanOpen() public {
        uint256 id = _createFunded();
        vm.prank(stranger);
        vm.expectRevert(DisputeModule.NotParty.selector);
        module.openDispute(id, 0, keccak256("reason"));
    }

    function testDoubleOpenReverts() public {
        uint256 id = _createFunded();
        _open(id, 0);
        vm.prank(buyer);
        vm.expectRevert(DisputeModule.InvalidStatus.selector);
        module.openDispute(id, 0, keccak256("again"));
    }

    function testProposeThenFinalizeSplitsMilestone() public {
        uint256 id = _createFunded();
        _open(id, 0);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        uint256 supplierBefore = usdg.balanceOf(supplier);

        vm.prank(arbitrator);
        module.proposeResolution(id, 0, 1_800 * 10 ** 6, 1_200 * 10 ** 6, 0, address(0), keccak256("ai-report"));

        vm.expectRevert(DisputeModule.ChallengeNotOver.selector);
        module.finalize(id, 0);

        vm.warp(block.timestamp + CHALLENGE + 1);
        module.finalize(id, 0);

        assertEq(usdg.balanceOf(supplier) - supplierBefore, 1_800 * 10 ** 6);
        assertEq(usdg.balanceOf(buyer) - buyerBefore, 1_200 * 10 ** 6);
        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertTrue(trade.milestones[0].released);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.RESOLVED));
        assertEq(uint8(module.getDispute(id, 0).state), uint8(DisputeModule.DisputeState.RESOLVED));
    }

    function testFinalizeCanRefundFullMilestoneToBuyer() public {
        uint256 id = _createFunded();
        _open(id, 0);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        vm.prank(arbitrator);
        module.proposeResolution(id, 0, 0, 3_000 * 10 ** 6, 0, address(0), keccak256("refund"));
        vm.warp(block.timestamp + CHALLENGE + 1);
        module.finalize(id, 0);

        assertEq(usdg.balanceOf(buyer) - buyerBefore, 3_000 * 10 ** 6);
    }

    function testBondSlashIsAppliedBeforeSplit() public {
        uint256 id = _createFunded();
        _open(id, 0);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        uint256 supplierBefore = usdg.balanceOf(supplier);

        vm.prank(arbitrator);
        module.proposeResolution(
            id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 500 * 10 ** 6, buyer, keccak256("late-delivery")
        );
        vm.warp(block.timestamp + CHALLENGE + 1);
        module.finalize(id, 0);

        assertEq(usdg.balanceOf(supplier) - supplierBefore, 1_500 * 10 ** 6);
        assertEq(usdg.balanceOf(buyer) - buyerBefore, 2_000 * 10 ** 6);
        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(trade.supplierBond, 500 * 10 ** 6);
    }

    function testAppealEscalatesToHumanArbitrator() public {
        uint256 id = _createFunded();
        _open(id, 0);

        vm.prank(arbitrator);
        module.proposeResolution(id, 0, 2_000 * 10 ** 6, 1_000 * 10 ** 6, 0, address(0), keccak256("ai"));

        vm.prank(buyer);
        module.appeal(id, 0);
        assertEq(uint8(module.getDispute(id, 0).state), uint8(DisputeModule.DisputeState.APPEALED));

        vm.expectRevert(DisputeModule.InvalidStatus.selector);
        module.finalize(id, 0);

        vm.prank(arbitrator);
        vm.expectRevert(DisputeModule.NotArbitrator.selector);
        module.resolveAppeal(id, 0, 2_500 * 10 ** 6, 500 * 10 ** 6, 0, address(0), keccak256("bad"));

        uint256 buyerBefore = usdg.balanceOf(buyer);
        vm.prank(appealArbitrator);
        module.resolveAppeal(id, 0, 500 * 10 ** 6, 2_500 * 10 ** 6, 0, address(0), keccak256("human"));
        assertEq(usdg.balanceOf(buyer) - buyerBefore, 2_500 * 10 ** 6);
        assertEq(uint8(module.getDispute(id, 0).state), uint8(DisputeModule.DisputeState.RESOLVED));
    }

    function testProposeRejectsInvalidAmountsAndBond() public {
        uint256 id = _createFunded();
        _open(id, 0);

        vm.startPrank(arbitrator);
        vm.expectRevert(DisputeModule.InvalidSplit.selector);
        module.proposeResolution(id, 0, 1_000 * 10 ** 6, 1_000 * 10 ** 6, 0, address(0), bytes32(0));

        vm.expectRevert(DisputeModule.BondTooHigh.selector);
        module.proposeResolution(id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 20_000 * 10 ** 6, buyer, bytes32(0));

        vm.expectRevert(DisputeModule.ZeroAddress.selector);
        module.proposeResolution(id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 1, address(0), bytes32(0));
        vm.stopPrank();
    }

    function testOnlyArbitratorsCanProposeAndResolveAppeal() public {
        uint256 id = _createFunded();
        _open(id, 0);

        vm.prank(stranger);
        vm.expectRevert(DisputeModule.NotArbitrator.selector);
        module.proposeResolution(id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 0, address(0), bytes32(0));

        vm.prank(arbitrator);
        module.proposeResolution(id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 0, address(0), bytes32(0));
        vm.prank(buyer);
        module.appeal(id, 0);

        vm.prank(stranger);
        vm.expectRevert(DisputeModule.NotArbitrator.selector);
        module.resolveAppeal(id, 0, 1_000 * 10 ** 6, 2_000 * 10 ** 6, 0, address(0), bytes32(0));
    }

    function testAppealAfterChallengeWindowReverts() public {
        uint256 id = _createFunded();
        _open(id, 0);

        vm.prank(arbitrator);
        module.proposeResolution(id, 0, 1_500 * 10 ** 6, 1_500 * 10 ** 6, 0, address(0), bytes32(0));
        vm.warp(block.timestamp + CHALLENGE + 1);

        vm.prank(buyer);
        vm.expectRevert(DisputeModule.ChallengeOver.selector);
        module.appeal(id, 0);
    }
}
