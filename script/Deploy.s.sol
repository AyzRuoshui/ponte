// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MockUSDG} from "../src/MockUSDG.sol";
import {SupplierRegistry} from "../src/SupplierRegistry.sol";
import {TradeEscrow} from "../src/TradeEscrow.sol";

/**
 * @notice Deploy Ponte v1 to Arbitrum Sepolia (or a local anvil chain).
 *
 * Required env:
 *   PRIVATE_KEY    deployer private key (testnet only)
 *   FEE_RECIPIENT  address that receives the 1% protocol fee
 *   ATTESTOR       address of the AI attestor signer
 *
 * Optional env:
 *   USDG_ADDRESS   use an existing 6-decimal token instead of deploying MockUSDG
 *   MIN_BOND       minimum supplier bond, default 1,000e6
 *   DISPUTE_MODULE dispute module address, default zero (disputes disabled)
 *   OWNER          owner address, default deployer
 *
 * The script refuses to run on any chain other than Arbitrum Sepolia (421614)
 * or a local anvil chain (31337). This is deliberate: mainnet is out of scope.
 */
contract Deploy is Script {
    uint256 internal constant ARBITRUM_SEPOLIA = 421_614;
    uint256 internal constant ANVIL = 31337;

    function run() external returns (MockUSDG mock, SupplierRegistry registry, TradeEscrow escrow) {
        require(block.chainid == ARBITRUM_SEPOLIA || block.chainid == ANVIL, "Ponte: Sepolia/local only");

        uint256 deployerPk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPk);
        address owner = vm.envOr("OWNER", deployer);
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        address attestor = vm.envAddress("ATTESTOR");
        address usdgAddress = vm.envOr("USDG_ADDRESS", address(0));
        uint256 minBond = vm.envOr("MIN_BOND", uint256(1_000 * 10 ** 6));
        address disputeModule = vm.envOr("DISPUTE_MODULE", address(0));

        vm.startBroadcast(deployerPk);

        address token = usdgAddress;
        if (token == address(0)) {
            mock = new MockUSDG(deployer);
            token = address(mock);
        }

        registry = new SupplierRegistry(owner, IERC20(token), minBond);
        escrow = new TradeEscrow(owner, registry, feeRecipient, attestor, token);

        if (owner == deployer) {
            registry.setEscrowOperator(address(escrow), true);
            if (disputeModule != address(0)) {
                escrow.setDisputeModule(disputeModule);
            }
        }

        vm.stopBroadcast();

        console2.log("Ponte deployment");
        console2.log("  chainId       ", block.chainid);
        console2.log("  deployer      ", deployer);
        console2.log("  owner         ", owner);
        console2.log("  token         ", token);
        console2.log("  registry      ", address(registry));
        console2.log("  escrow        ", address(escrow));
        if (address(mock) != address(0)) {
            console2.log("  mockUSDG      ", address(mock));
        }
        if (owner != deployer) {
            console2.log("  NOTE: owner must call registry.setEscrowOperator(escrow, true)");
            console2.log("  NOTE: owner must call escrow.setDisputeModule(disputeModule) if used");
        }
    }
}
