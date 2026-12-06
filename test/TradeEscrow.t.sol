// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

import {MockUSDG} from "../src/MockUSDG.sol";
import {SupplierRegistry} from "../src/SupplierRegistry.sol";
import {TradeEscrow} from "../src/TradeEscrow.sol";
import {TradeTypes} from "../src/libraries/TradeTypes.sol";

contract TradeEscrowTest is Test {
    MockUSDG internal usdg;
    SupplierRegistry internal registry;
    TradeEscrow internal escrow;

    address internal buyer = makeAddr("buyer");
    address internal supplier = makeAddr("supplier");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal disputeModule = makeAddr("disputeModule");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant ATTESTOR_PK = 0xA11CE;
    address internal attestor;

    uint256 internal constant MIN_BOND = 1_000 * 10 ** 6;
    uint256 internal constant SUPPLIER_BOND = 10_000 * 10 ** 6;
    uint256 internal constant DEFAULT_AMOUNT = 10_000 * 10 ** 6;

    function setUp() public {
        attestor = vm.addr(ATTESTOR_PK);

        usdg = new MockUSDG(address(this));
        registry = new SupplierRegistry(address(this), IERC20(address(usdg)), MIN_BOND);
        escrow = new TradeEscrow(address(this), registry, feeRecipient, attestor, address(usdg));

        registry.setEscrowOperator(address(escrow), true);
        escrow.setDisputeModule(disputeModule);

        usdg.mint(buyer, 1_000_000 * 10 ** 6);
        usdg.mint(supplier, SUPPLIER_BOND);

        vm.startPrank(supplier);
        usdg.approve(address(registry), type(uint256).max);
        registry.registerSupplier("ipfs://supplier/profile", SUPPLIER_BOND);
        vm.stopPrank();

        vm.prank(buyer);
        usdg.approve(address(escrow), type(uint256).max);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _bps3() internal pure returns (uint16[] memory bps) {
        bps = new uint16[](3);
        bps[0] = 3_000;
        bps[1] = 6_000;
        bps[2] = 1_000;
    }

    function _createTrade(uint256 amount, uint16[] memory bps) internal returns (uint256 id) {
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: amount,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("ponte-terms"),
            termsURI: "ipfs://ponte/terms"
        });
        vm.prank(buyer);
        id = escrow.createTrade(params);
    }

    function _createDefaultTrade() internal returns (uint256) {
        return _createTrade(DEFAULT_AMOUNT, _bps3());
    }

    function _sign(
        uint256 tradeId,
        uint256 milestoneIndex,
        bytes32 bundleHash,
        uint8 confidence,
        uint64 expiry,
        uint256 nonce
    ) internal view returns (bytes memory) {
        bytes32 digest = escrow.hashAttestation(tradeId, milestoneIndex, bundleHash, confidence, expiry, nonce);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ATTESTOR_PK, digest);
        return abi.encodePacked(r, s, v);
    }

    function _submitAndAttest(uint256 tradeId, uint256 milestoneIndex, bytes32 bundleHash) internal {
        vm.prank(supplier);
        escrow.submitDocuments(tradeId, milestoneIndex, bundleHash, "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(tradeId, milestoneIndex, bundleHash, 95, expiry, milestoneIndex + 1);
        vm.prank(stranger);
        escrow.attestDocuments(tradeId, milestoneIndex, bundleHash, 95, expiry, milestoneIndex + 1, signature);
    }

    // ---------------------------------------------------------------------
    // Create
    // ---------------------------------------------------------------------

    function testCreateTradeLocksBondAndStoresMilestones() public {
        uint256 id = _createDefaultTrade();
        TradeTypes.Trade memory trade = escrow.getTrade(id);

        assertEq(id, 1);
        assertEq(trade.buyer, buyer);
        assertEq(trade.supplier, supplier);
        assertEq(trade.amount, DEFAULT_AMOUNT);
        assertEq(trade.supplierBond, 1_000 * 10 ** 6);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.CREATED));
        assertEq(trade.milestones.length, 3);
        assertEq(trade.milestones[0].amount, 3_000 * 10 ** 6);
        assertEq(trade.milestones[1].amount, 6_000 * 10 ** 6);
        assertEq(trade.milestones[2].amount, 1_000 * 10 ** 6);

        SupplierRegistry.Supplier memory profile = registry.getSupplier(supplier);
        assertEq(profile.lockedBond, 1_000 * 10 ** 6);
    }

    function testPreviewMilestoneAmountsRoundsLastMilestone() public view {
        uint256[] memory amounts = escrow.previewMilestoneAmounts(1_000 * 10 ** 6 + 1, _bps3());
        assertEq(amounts[0] + amounts[1] + amounts[2], 1_000 * 10 ** 6 + 1);
    }

    function testCreateRejectsInvalidMilestones() public {
        uint16[] memory bps = new uint16[](2);
        bps[0] = 5_000;
        bps[1] = 4_000;

        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidMilestones.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsInactiveSupplier() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: stranger,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.SupplierNotActive.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsExpiredDeadlines() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidDeadline.selector);
        escrow.createTrade(params);
    }

    // ---------------------------------------------------------------------
    // Happy path
    // ---------------------------------------------------------------------

    function testFullLifecycleReleasesAllMilestonesAndFees() public {
        uint256 id = _createDefaultTrade();

        vm.prank(buyer);
        escrow.fundTrade(id);
        assertEq(usdg.balanceOf(address(escrow)), DEFAULT_AMOUNT);
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), DEFAULT_AMOUNT);
        assertTrue(escrow.isSolvent(address(usdg)));

        uint256 supplierBefore = usdg.balanceOf(supplier);

        _submitAndAttest(id, 0, keccak256("bundle-0"));
        vm.expectRevert(TradeEscrow.ChallengeNotOver.selector);
        escrow.releaseMilestone(id, 0);

        vm.warp(block.timestamp + 1 days + 1);
        escrow.releaseMilestone(id, 0);

        assertEq(usdg.balanceOf(supplier), supplierBefore + 2_970 * 10 ** 6);
        assertEq(usdg.balanceOf(feeRecipient), 30 * 10 ** 6);

        _submitAndAttest(id, 1, keccak256("bundle-1"));
        vm.warp(block.timestamp + 1 days + 1);
        escrow.releaseMilestone(id, 1);

        _submitAndAttest(id, 2, keccak256("bundle-2"));
        vm.warp(block.timestamp + 1 days + 1);
        escrow.releaseMilestone(id, 2);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.COMPLETED));
        assertEq(trade.releasedAmount, DEFAULT_AMOUNT);
        assertEq(usdg.balanceOf(address(escrow)), 0);
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), 0);
        assertTrue(escrow.isSolvent(address(usdg)));

        SupplierRegistry.Supplier memory profile = registry.getSupplier(supplier);
        assertEq(profile.lockedBond, 0);
        assertEq(profile.completedTrades, 1);
    }

    function testCannotReleaseTwice() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        _submitAndAttest(id, 0, keccak256("bundle-0"));
        vm.warp(block.timestamp + 1 days + 1);
        escrow.releaseMilestone(id, 0);

        vm.expectRevert(TradeEscrow.AlreadyReleased.selector);
        escrow.releaseMilestone(id, 0);
    }

    function testCannotReleaseWithoutAttestation() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(supplier);
        escrow.submitDocuments(id, 0, keccak256("bundle-0"), "ipfs://bundle");

        vm.expectRevert(TradeEscrow.ChallengeNotOver.selector);
        escrow.releaseMilestone(id, 0);
    }

    // ---------------------------------------------------------------------
    // Attestation
    // ---------------------------------------------------------------------

    function testAttestationRejectsWrongSigner() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle-0");
        vm.prank(supplier);
        escrow.submitDocuments(id, 0, bundleHash, "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes32 digest = escrow.hashAttestation(id, 0, bundleHash, 95, expiry, 42);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xB0B, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        vm.expectRevert(TradeEscrow.InvalidSignature.selector);
        escrow.attestDocuments(id, 0, bundleHash, 95, expiry, 42, signature);
    }

    function testAttestationRejectsBundleMismatch() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(supplier);
        escrow.submitDocuments(id, 0, keccak256("bundle-0"), "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(id, 0, keccak256("other-bundle"), 95, expiry, 7);

        vm.expectRevert(TradeEscrow.BundleMismatch.selector);
        escrow.attestDocuments(id, 0, keccak256("other-bundle"), 95, expiry, 7, signature);
    }

    function testAttestationRejectsLowConfidence() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle-0");
        vm.prank(supplier);
        escrow.submitDocuments(id, 0, bundleHash, "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(id, 0, bundleHash, 79, expiry, 7);

        vm.expectRevert(TradeEscrow.LowConfidence.selector);
        escrow.attestDocuments(id, 0, bundleHash, 79, expiry, 7, signature);
    }

    function testAttestationRejectsExpiredSignature() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle-0");
        vm.prank(supplier);
        escrow.submitDocuments(id, 0, bundleHash, "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp - 1);
        bytes memory signature = _sign(id, 0, bundleHash, 95, expiry, 7);

        vm.expectRevert(TradeEscrow.SignatureExpired.selector);
        escrow.attestDocuments(id, 0, bundleHash, 95, expiry, 7, signature);
    }

    function testAttestationRejectsTooLongExpiry() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle-0");
        vm.prank(supplier);
        escrow.submitDocuments(id, 0, bundleHash, "ipfs://bundle");

        uint64 expiry = uint64(block.timestamp + 2 days);
        bytes memory signature = _sign(id, 0, bundleHash, 95, expiry, 7);

        vm.expectRevert(TradeEscrow.SignatureTooLong.selector);
        escrow.attestDocuments(id, 0, bundleHash, 95, expiry, 7, signature);
    }

    // ---------------------------------------------------------------------
    // Cancel / expire / refund
    // ---------------------------------------------------------------------

    function testCancelBeforeFundingUnlocksBond() public {
        uint256 id = _createDefaultTrade();

        vm.prank(buyer);
        escrow.cancelTrade(id);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.CANCELLED));
        assertEq(registry.getSupplier(supplier).lockedBond, 0);
    }

    function testExpireUnfundedUnlocksBond() public {
        uint256 id = _createDefaultTrade();
        vm.warp(block.timestamp + 1 days + 1);

        escrow.expireUnfunded(id);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.EXPIRED));
        assertEq(registry.getSupplier(supplier).lockedBond, 0);
    }

    function testClaimExpiredRefundReturnsFundsAndSlashesBond() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        vm.warp(block.timestamp + 30 days + 3 days + 1);

        vm.prank(stranger);
        escrow.claimExpiredRefund(id);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.REFUNDED));
        // Buyer gets the full escrow back plus the 10% bond (capped at remaining).
        assertEq(usdg.balanceOf(buyer), buyerBefore + DEFAULT_AMOUNT + 1_000 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).bond, SUPPLIER_BOND - 1_000 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).lockedBond, 0);
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), 0);
    }

    // ---------------------------------------------------------------------
    // Dispute hooks
    // ---------------------------------------------------------------------

    function testFreezeAndResolveDisputeSplitsMilestone() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        TradeTypes.Trade memory frozen = escrow.getTrade(id);
        assertEq(uint8(frozen.status), uint8(TradeTypes.TradeStatus.DISPUTED));
        assertTrue(frozen.milestones[0].disputed);
        assertTrue(frozen.disputedEver);

        uint256 supplierBefore = usdg.balanceOf(supplier);
        uint256 buyerBefore = usdg.balanceOf(buyer);

        vm.prank(disputeModule);
        escrow.resolveDispute(id, 0, 1_000 * 10 ** 6, 2_000 * 10 ** 6);

        assertEq(usdg.balanceOf(supplier), supplierBefore + 1_000 * 10 ** 6);
        assertEq(usdg.balanceOf(buyer), buyerBefore + 2_000 * 10 ** 6);

        TradeTypes.Trade memory resolved = escrow.getTrade(id);
        assertEq(uint8(resolved.status), uint8(TradeTypes.TradeStatus.RESOLVED));
        assertEq(resolved.releasedAmount, 3_000 * 10 ** 6);
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), DEFAULT_AMOUNT - 3_000 * 10 ** 6);
    }

    function testOnlyDisputeModuleCanFreeze() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(stranger);
        vm.expectRevert(TradeEscrow.Unauthorized.selector);
        escrow.freezeForDispute(id, 0);
    }

    function testSlashSupplierBondDuringDispute() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        uint256 buyerBefore = usdg.balanceOf(buyer);
        vm.prank(disputeModule);
        escrow.slashSupplierBond(id, 500 * 10 ** 6, buyer);

        assertEq(usdg.balanceOf(buyer), buyerBefore + 500 * 10 ** 6);
        assertEq(escrow.getTrade(id).supplierBond, 500 * 10 ** 6);
        assertEq(registry.getSupplier(supplier).lockedBond, 500 * 10 ** 6);
    }

    // ---------------------------------------------------------------------
    // Pause / access
    // ---------------------------------------------------------------------

    function testPauseBlocksNewTradesAndFunding() public {
        escrow.pause();

        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert();
        escrow.createTrade(params);
    }

    // ---------------------------------------------------------------------
    // Fuzz
    // ---------------------------------------------------------------------

    function testFuzzPreviewAmountsSumToTotal(uint256 amount) public view {
        amount = bound(amount, 10_000, 1_000_000 * 10 ** 6);
        uint256[] memory amounts = escrow.previewMilestoneAmounts(amount, _bps3());
        assertEq(amounts[0] + amounts[1] + amounts[2], amount);
        assertGt(amounts[0], 0);
        assertGt(amounts[1], 0);
        assertGt(amounts[2], 0);
    }

    function testFuzzFullLifecycle(uint256 amount, uint16 bps0, uint16 bps1) public {
        amount = bound(amount, 10_000 * 10 ** 6, 90_000 * 10 ** 6);
        bps0 = uint16(bound(bps0, 1, 9_998));
        bps1 = uint16(bound(bps1, 1, 9_998));
        if (uint256(bps0) + uint256(bps1) >= 10_000) return;
        uint16 bps2 = uint16(10_000 - uint256(bps0) - uint256(bps1));

        uint16[] memory bps = new uint16[](3);
        bps[0] = bps0;
        bps[1] = bps1;
        bps[2] = bps2;

        uint256 id = _createTrade(amount, bps);
        vm.prank(buyer);
        escrow.fundTrade(id);

        uint256 supplierBefore = usdg.balanceOf(supplier);
        uint256 feeBefore = usdg.balanceOf(feeRecipient);

        uint256 expectedFee;
        TradeTypes.Milestone[] memory milestones = escrow.getMilestones(id);
        for (uint256 i; i < milestones.length; ++i) {
            expectedFee += (milestones[i].amount * 100) / 10_000;
        }

        for (uint256 i; i < 3; ++i) {
            _submitAndAttest(id, i, keccak256(abi.encode("bundle", i)));
            vm.warp(block.timestamp + 1 days + 1);
            escrow.releaseMilestone(id, i);
        }

        assertEq(usdg.balanceOf(supplier), supplierBefore + amount - expectedFee);
        assertEq(usdg.balanceOf(feeRecipient), feeBefore + expectedFee);
        assertEq(uint8(escrow.getTrade(id).status), uint8(TradeTypes.TradeStatus.COMPLETED));
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), 0);
    }

    // ---------------------------------------------------------------------
    // Create guards
    // ---------------------------------------------------------------------

    function testCreateRejectsUnsupportedToken() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(0xdead),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.TokenNotSupported.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsTooLargeAmount() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: 1_000_001 * 10 ** 6,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.AmountTooLarge.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsSelfTrade() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: buyer,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidParty.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsZeroTermsHash() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: bytes32(0),
            termsURI: "ipfs://terms"
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsLongTermsURI() public {
        uint16[] memory bps = _bps3();
        TradeEscrow.CreateTradeParams memory params = TradeEscrow.CreateTradeParams({
            supplier: supplier,
            token: address(usdg),
            amount: DEFAULT_AMOUNT,
            milestoneBps: bps,
            fundingDeadline: uint64(block.timestamp + 1 days),
            docsDeadline: uint64(block.timestamp + 30 days),
            termsHash: keccak256("terms"),
            termsURI: new string(513)
        });

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.createTrade(params);
    }

    function testCreateRejectsTinyBondAmount() public {
        uint16[] memory bps = new uint16[](1);
        bps[0] = 10_000;

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.createTrade(
            TradeEscrow.CreateTradeParams({
                supplier: supplier,
                token: address(usdg),
                amount: 1,
                milestoneBps: bps,
                fundingDeadline: uint64(block.timestamp + 1 days),
                docsDeadline: uint64(block.timestamp + 30 days),
                termsHash: keccak256("terms"),
                termsURI: "ipfs://terms"
            })
        );
    }

    // ---------------------------------------------------------------------
    // Funding guards
    // ---------------------------------------------------------------------

    function testFundRejectsNonBuyer() public {
        uint256 id = _createDefaultTrade();

        vm.prank(stranger);
        vm.expectRevert(TradeEscrow.NotBuyer.selector);
        escrow.fundTrade(id);
    }

    function testFundRejectsAfterDeadline() public {
        uint256 id = _createDefaultTrade();
        vm.warp(block.timestamp + 1 days + 1);

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidDeadline.selector);
        escrow.fundTrade(id);
    }

    function testFundRejectsDoubleFunding() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.fundTrade(id);
    }

    function testCancelFundedTradeReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(buyer);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.cancelTrade(id);
    }

    function testExpireFundedTradeReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.warp(block.timestamp + 1 days + 1);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.expireUnfunded(id);
    }

    function testExpireBeforeDeadlineReverts() public {
        uint256 id = _createDefaultTrade();

        vm.expectRevert(TradeEscrow.InvalidDeadline.selector);
        escrow.expireUnfunded(id);
    }

    // ---------------------------------------------------------------------
    // Document guards
    // ---------------------------------------------------------------------

    function testSubmitBeforeFundingReverts() public {
        uint256 id = _createDefaultTrade();

        vm.prank(supplier);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.submitDocuments(id, 0, keccak256("bundle"), "ipfs://bundle");
    }

    function testSubmitRejectsNonSupplier() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(stranger);
        vm.expectRevert(TradeEscrow.NotSupplier.selector);
        escrow.submitDocuments(id, 0, keccak256("bundle"), "ipfs://bundle");
    }

    function testSubmitRejectsUnknownMilestone() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(supplier);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.submitDocuments(id, 3, keccak256("bundle"), "ipfs://bundle");
    }

    function testSubmitRejectsAfterDocsDeadline() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.warp(block.timestamp + 30 days + 1);
        vm.prank(supplier);
        vm.expectRevert(TradeEscrow.InvalidDeadline.selector);
        escrow.submitDocuments(id, 0, keccak256("bundle"), "ipfs://bundle");
    }

    function testSubmitAfterAttestationReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);
        _submitAndAttest(id, 0, keccak256("bundle"));

        vm.prank(supplier);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.submitDocuments(id, 0, keccak256("bundle"), "ipfs://bundle");
    }

    function testAttestWithoutSubmitReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle");
        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(id, 0, bundleHash, 95, expiry, 9);

        vm.expectRevert(TradeEscrow.BundleMismatch.selector);
        escrow.attestDocuments(id, 0, bundleHash, 95, expiry, 9, signature);
    }

    function testAttestUnknownMilestoneReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle");
        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(id, 3, bundleHash, 95, expiry, 9);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.attestDocuments(id, 3, bundleHash, 95, expiry, 9, signature);
    }

    function testAttestTwiceReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        bytes32 bundleHash = keccak256("bundle");
        _submitAndAttest(id, 0, bundleHash);

        uint64 expiry = uint64(block.timestamp + 1 hours);
        bytes memory signature = _sign(id, 0, bundleHash, 95, expiry, 10);

        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.attestDocuments(id, 0, bundleHash, 95, expiry, 10, signature);
    }

    // ---------------------------------------------------------------------
    // Dispute guards
    // ---------------------------------------------------------------------

    function testFreezeUnfundedTradeReverts() public {
        uint256 id = _createDefaultTrade();

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.freezeForDispute(id, 0);
    }

    function testSlashOutsideDisputeReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.slashSupplierBond(id, 1, buyer);
    }

    function testFreezeTwiceReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.freezeForDispute(id, 0);
    }

    function testResolveNotDisputedReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidStatus.selector);
        escrow.resolveDispute(id, 0, 1, 1);
    }

    function testResolveWrongSplitReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);
        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.resolveDispute(id, 0, 1_000 * 10 ** 6, 2_001 * 10 ** 6);
    }

    function testSlashBondValidation() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);
        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.ZeroAmount.selector);
        escrow.slashSupplierBond(id, 0, buyer);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.ZeroAddress.selector);
        escrow.slashSupplierBond(id, 1, address(0));

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.slashSupplierBond(id, 1_001 * 10 ** 6, buyer);
    }

    function testResolveSingleMilestoneCompletesTrade() public {
        uint16[] memory bps = new uint16[](1);
        bps[0] = 10_000;
        uint256 id = _createTrade(DEFAULT_AMOUNT, bps);

        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.prank(disputeModule);
        escrow.freezeForDispute(id, 0);

        vm.prank(disputeModule);
        escrow.resolveDispute(id, 0, 7_000 * 10 ** 6, 3_000 * 10 ** 6);

        TradeTypes.Trade memory trade = escrow.getTrade(id);
        assertEq(uint8(trade.status), uint8(TradeTypes.TradeStatus.COMPLETED));
        assertEq(trade.releasedAmount, DEFAULT_AMOUNT);
        assertEq(trade.supplierBond, 0);
        assertEq(registry.getSupplier(supplier).lockedBond, 0);
        assertEq(escrow.totalLiabilitiesByToken(address(usdg)), 0);
    }

    function testFreezeReleasedMilestoneReverts() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        _submitAndAttest(id, 0, keccak256("bundle-0"));
        vm.warp(block.timestamp + 1 days + 1);
        escrow.releaseMilestone(id, 0);

        vm.prank(disputeModule);
        vm.expectRevert(TradeEscrow.AlreadyReleased.selector);
        escrow.freezeForDispute(id, 0);
    }

    // ---------------------------------------------------------------------
    // Admin / views / rescue
    // ---------------------------------------------------------------------

    function testAdminSettersAndViews() public {
        assertEq(escrow.feeBps(), 100);
        assertEq(escrow.minAttestationConfidence(), 80);
        assertEq(escrow.defaultSupplierBondBps(), 1_000);
        assertEq(escrow.challengePeriod(), 1 days);
        assertEq(escrow.refundGracePeriod(), 3 days);
        assertEq(escrow.maxTradeAmount(), 1_000_000 * 10 ** 6);
        assertEq(escrow.owner(), address(this));
        assertEq(address(escrow.registry()), address(registry));

        escrow.setFeeRecipient(stranger);
        assertEq(escrow.feeRecipient(), stranger);

        escrow.setAttestor(stranger);
        assertEq(escrow.attestor(), stranger);

        escrow.setDisputeModule(stranger);
        assertEq(escrow.disputeModule(), stranger);

        escrow.setFeeBps(250);
        assertEq(escrow.feeBps(), 250);

        escrow.setMinAttestationConfidence(90);
        assertEq(escrow.minAttestationConfidence(), 90);

        escrow.setDefaultSupplierBondBps(500);
        assertEq(escrow.defaultSupplierBondBps(), 500);

        escrow.setChallengePeriod(2 days);
        assertEq(escrow.challengePeriod(), 2 days);

        escrow.setRefundGracePeriod(5 days);
        assertEq(escrow.refundGracePeriod(), 5 days);

        escrow.setMaxTradeAmount(2_000_000 * 10 ** 6);
        assertEq(escrow.maxTradeAmount(), 2_000_000 * 10 ** 6);

        escrow.setSupportedToken(address(usdg), false);
        assertFalse(escrow.supportedToken(address(usdg)));
        escrow.setSupportedToken(address(usdg), true);
        assertTrue(escrow.supportedToken(address(usdg)));

        escrow.pause();
        assertTrue(escrow.paused());
        escrow.unpause();
        assertFalse(escrow.paused());

        assertEq(escrow.getTradeCount(), 0);
        uint256 id = _createDefaultTrade();
        assertEq(escrow.getTradeCount(), 1);
        assertEq(escrow.getMilestone(id, 0).amount, 3_000 * 10 ** 6);
        assertFalse(escrow.hasOpenDispute(id));
        assertTrue(escrow.isSolvent(address(usdg)));
        assertTrue(
            escrow.hashAttestation(id, 0, keccak256("bundle"), 95, uint64(block.timestamp + 1 hours), 1) != bytes32(0)
        );
    }

    function testAdminBounds() public {
        vm.expectRevert(TradeEscrow.FeeTooHigh.selector);
        escrow.setFeeBps(501);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setMinAttestationConfidence(101);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setDefaultSupplierBondBps(0);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setDefaultSupplierBondBps(5_001);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setChallengePeriod(59);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setChallengePeriod(31 days);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setRefundGracePeriod(59 minutes);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setRefundGracePeriod(31 days);

        vm.expectRevert(TradeEscrow.InvalidParam.selector);
        escrow.setMaxTradeAmount(0);

        vm.expectRevert(TradeEscrow.ZeroAddress.selector);
        escrow.setFeeRecipient(address(0));

        vm.expectRevert(TradeEscrow.ZeroAddress.selector);
        escrow.setAttestor(address(0));

        vm.expectRevert(TradeEscrow.ZeroAddress.selector);
        escrow.setSupportedToken(address(0), true);
    }

    function testSetSupportedTokenRejectsNonSixDecimals() public {
        EighteenDecimalsToken bad = new EighteenDecimalsToken();

        vm.expectRevert(TradeEscrow.TokenNotSixDecimals.selector);
        escrow.setSupportedToken(address(bad), true);
    }

    function testRescueTokensAboveLiabilities() public {
        usdg.mint(address(escrow), 100 * 10 ** 6);

        escrow.rescueToken(address(usdg), stranger, 100 * 10 ** 6);
        assertEq(usdg.balanceOf(stranger), 100 * 10 ** 6);
    }

    function testRescueCannotTouchEscrowedFunds() public {
        uint256 id = _createDefaultTrade();
        vm.prank(buyer);
        escrow.fundTrade(id);

        vm.expectRevert(TradeEscrow.InsufficientBalance.selector);
        escrow.rescueToken(address(usdg), stranger, 1);
    }

    function testRescueNonSupportedToken() public {
        MockUSDG other = new MockUSDG(address(this));
        other.mint(address(escrow), 10 * 10 ** 6);

        escrow.rescueToken(address(other), stranger, 10 * 10 ** 6);
        assertEq(other.balanceOf(stranger), 10 * 10 ** 6);
    }
}

contract EighteenDecimalsToken is ERC20 {
    constructor() ERC20("Bad Token", "BAD") {}
}
