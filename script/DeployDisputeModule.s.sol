// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {TradeEscrow} from "../src/TradeEscrow.sol";
import {DisputeModule} from "../src/DisputeModule.sol";

/// @notice Deploy DisputeModule and wire it into an existing TradeEscrow.
/// Required env: PRIVATE_KEY (escrow owner), TRADE_ESCROW_ADDRESS.
/// Optional env: DISPUTE_ARBITRATOR, DISPUTE_APPEAL_ARBITRATOR (default: broadcaster),
///               DISPUTE_CHALLENGE_PERIOD (default: 86400).
contract DeployDisputeModule is Script {
    function run() external returns (DisputeModule module) {
        uint256 chainId = block.chainid;
        require(chainId == 421_614 || chainId == 31_337, "unsupported chain");

        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address escrowAddress = vm.envAddress("TRADE_ESCROW_ADDRESS");
        address arbitrator = vm.envOr("DISPUTE_ARBITRATOR", deployer);
        address appealArbitrator = vm.envOr("DISPUTE_APPEAL_ARBITRATOR", deployer);
        uint64 challengePeriod = uint64(vm.envOr("DISPUTE_CHALLENGE_PERIOD", uint256(86_400)));

        vm.startBroadcast(deployerKey);
        module = new DisputeModule(escrowAddress, arbitrator, appealArbitrator, challengePeriod);
        TradeEscrow(escrowAddress).setDisputeModule(address(module));
        vm.stopBroadcast();

        console2.log("DisputeModule:", address(module));
        console2.log("TradeEscrow:", escrowAddress);
        console2.log("arbitrator:", arbitrator);
        console2.log("appealArbitrator:", appealArbitrator);
        console2.log("challengePeriod:", challengePeriod);
    }
}
