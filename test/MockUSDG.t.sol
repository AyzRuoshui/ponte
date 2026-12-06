// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {MockUSDG} from "../src/MockUSDG.sol";

contract MockUSDGTest is Test {
    MockUSDG internal token;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        vm.warp(1 days);
        token = new MockUSDG(address(this));
    }

    function testMetadata() public view {
        assertEq(token.name(), "Mock USDG");
        assertEq(token.symbol(), "mUSDG");
        assertEq(token.decimals(), 6);
    }

    function testFaucetMintsAndEnforcesCooldown() public {
        vm.prank(alice);
        token.faucet();
        assertEq(token.balanceOf(alice), 1_000 * 10 ** 6);
        assertEq(token.lastFaucetAt(alice), block.timestamp);

        vm.prank(alice);
        vm.expectRevert();
        token.faucet();

        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        token.faucet();
        assertEq(token.balanceOf(alice), 2_000 * 10 ** 6);
    }

    function testOwnerMint() public {
        token.mint(bob, 42 * 10 ** 6);
        assertEq(token.balanceOf(bob), 42 * 10 ** 6);

        vm.prank(alice);
        vm.expectRevert();
        token.mint(alice, 1);
    }

    function testPauseBlocksFaucet() public {
        token.pause();

        vm.prank(alice);
        vm.expectRevert();
        token.faucet();
    }

    function testOnlyOwnerCanPause() public {
        vm.prank(alice);
        vm.expectRevert();
        token.pause();
    }
}
