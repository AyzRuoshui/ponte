// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title MockUSDG
 * @notice 6-decimal test stablecoin used on Arbitrum Sepolia. Not the real USDG.
 * @dev The real USDG on Arbitrum One is 0x004b506865409877c9fa29bfb1eba929984b9bbc
 *      (6 decimals). Production deployments should whitelist that token instead.
 */
contract MockUSDG is ERC20, Ownable2Step, Pausable {
    uint256 public constant FAUCET_AMOUNT = 1_000 * 10 ** 6;
    uint256 public constant FAUCET_COOLDOWN = 1 hours;

    mapping(address account => uint256 timestamp) public lastFaucetAt;

    error FaucetCooldown(uint256 availableAt);

    event Faucet(address indexed account, uint256 amount);

    constructor(address initialOwner) ERC20("Mock USDG", "mUSDG") Ownable(initialOwner) {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /// @notice Test-only faucet. One claim per address per hour.
    function faucet() external whenNotPaused {
        uint256 availableAt = lastFaucetAt[msg.sender] + FAUCET_COOLDOWN;
        if (block.timestamp < availableAt) revert FaucetCooldown(availableAt);
        lastFaucetAt[msg.sender] = block.timestamp;
        _mint(msg.sender, FAUCET_AMOUNT);
        emit Faucet(msg.sender, FAUCET_AMOUNT);
    }

    /// @notice Owner mint for local tests / demo funding.
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}
