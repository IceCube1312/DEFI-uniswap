// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import "../src/mega.sol";
import "../src/SimpleSwap.sol";

contract SimpleSwapTest is Test {
    GENGA_20 public token;
    SimpleSwap public swap;

    address public owner = address(0xABCD);
    address public alice = address(0x1111);
    address public aiAgent = address(0x9999);

    function setUp() public {
        // Deploy token as owner (owner gets 1,000,000 GENGA)
        vm.prank(owner);
        token = new GENGA_20();

        // Deploy swap contract
        swap = new SimpleSwap(address(token));

        // Fund owner and alice with ETH
        vm.deal(owner, 100 ether);
        vm.deal(alice, 50 ether);
        vm.deal(aiAgent, 50 ether);

        // Owner approves swap to deposit initial liquidity: 10 ETH and 10,000 GENGA
        // Implied spot price: 1 ETH = 1,000 GENGA
        vm.startPrank(owner);
        token.approve(address(swap), 10_000 * 10 ** 18);
        swap.addLiquidity{value: 10 ether}(10_000 * 10 ** 18);
        vm.stopPrank();
    }

    // Ensure test contract can receive ETH
    receive() external payable {}

    function test_InitialLiquidity() public view {
        assertEq(swap.reserveETH(), 10 ether);
        assertEq(swap.reserveToken(), 10_000 * 10 ** 18);
        assertEq(address(swap).balance, 10 ether);
        assertEq(token.balanceof(address(swap)), 10_000 * 10 ** 18);
    }

    function test_SwapETHForTokens() public {
        // Alice swaps 1 ETH for GENGA
        vm.startPrank(alice);
        uint256 expectedTokens = swap.getAmountOut(1 ether, swap.reserveETH(), swap.reserveToken());
        uint256 tokensReceived = swap.swapETHForTokens{value: 1 ether}();
        vm.stopPrank();

        assertGt(tokensReceived, 0);
        assertEq(tokensReceived, expectedTokens);
        assertEq(token.balanceof(alice), tokensReceived);
    }

    function test_SwapTokensForETH() public {
        // Transfer 1000 GENGA to Alice
        vm.prank(owner);
        token.transfer_to(1000 * 10 ** 18, alice);

        vm.startPrank(alice);
        token.approve(address(swap), 1000 * 10 ** 18);
        uint256 expectedETH = swap.getAmountOut(1000 * 10 ** 18, swap.reserveToken(), swap.reserveETH());
        uint256 ethReceived = swap.swapTokensForETH(1000 * 10 ** 18);
        vm.stopPrank();

        assertGt(ethReceived, 0);
        assertEq(ethReceived, expectedETH);
        assertEq(alice.balance, 50 ether + ethReceived);
    }

    // =========================================================================
    // FAILURE EXPERIMENT (PROBLEM STATEMENT CHALLENGE)
    // =========================================================================
    // Failure Mode: Unconstrained AI Agent swaps 50 ETH into a pool that only has 10 ETH.
    // At spot price (1 ETH = 1,000 GENGA), 50 ETH is notionally worth 50,000 GENGA.
    // But due to massive price impact / low liquidity, the naive agent only receives ~8,329 GENGA.
    // The user loses >83% of their capital in a single unconstrained transaction!
    function test_FailureMode_UnconstrainedAI_SlippageDrain() public {
        uint256 aiDeposit = 50 ether;

        vm.startPrank(aiAgent);
        uint256 tokensReceived = swap.swapETHForTokens{value: aiDeposit}();
        vm.stopPrank();

        emit log_named_decimal_uint("Spot price value (tokens)", 50_000 * 10 ** 18, 18);
        emit log_named_decimal_uint("Actual tokens naive AI received", tokensReceived, 18);

        // Catastrophic capital loss: agent got only ~8,329 instead of 50,000
        assertTrue(tokensReceived < 10_000 * 10 ** 18, "Catastrophic slippage occurred (>83% loss)");
    }

    // =========================================================================
    // DEFENSE / HUMAN CONTROL EXPERIMENT (POLICY GUARD)
    // =========================================================================
    // Human Guard Policy: "Never allow more than 5% price slippage from spot price".
    // 50 ETH at spot price = 50,000 tokens. Min acceptable = 47,500 tokens.
    // When the agent attempts the same reckless trade through the guarded function,
    // the contract reverts, preserving 100% of the user's 50 ETH!
    function test_Defense_ProtectedAI_RevertsOnExcessiveSlippage() public {
        uint256 aiDeposit = 50 ether;
        uint256 spotPriceTokens = 50_000 * 10 ** 18;
        uint256 humanMaxSlippage = 5; // 5%
        uint256 minAcceptableTokens = (spotPriceTokens * (100 - humanMaxSlippage)) / 100;

        vm.startPrank(aiAgent);
        // Transaction MUST revert with "[AMOUNT OUT LESS THAN LIMIT]"
        vm.expectRevert("[AMOUNT OUT LESS THAN LIMIT]");
        swap.swapETHForTokens{value: aiDeposit}(minAcceptableTokens);
        vm.stopPrank();

        // Verify the user's 50 ETH was completely saved
        assertEq(aiAgent.balance, 50 ether, "All user funds preserved by Policy Guard");
    }

    // Normal trade with 5% slippage guard passes cleanly
    function test_Defense_ProtectedAI_SucceedsUnderNormalSlippage() public {
        uint256 deposit = 0.1 ether; // Small swap, low price impact (~1%)
        uint256 spotPriceTokens = 100 * 10 ** 18; // 0.1 * 1000 = 100 tokens
        uint256 minTokens = (spotPriceTokens * 95) / 100; // 5% tolerance = 95 tokens

        vm.startPrank(alice);
        uint256 tokens = swap.swapETHForTokens{value: deposit}(minTokens);
        vm.stopPrank();

        assertGt(tokens, minTokens);
    }

    // Mathematical invariant fuzzing: k = x * y must non-decrease across swaps
    function test_fuzz_swapETH_invariant(uint256 ethIn) public {
        ethIn = bound(ethIn, 1 wei, 100 ether);
        vm.deal(alice, ethIn);

        uint256 kBefore = swap.reserveETH() * swap.reserveToken();

        vm.prank(alice);
        swap.swapETHForTokens{value: ethIn}();

        uint256 kAfter = swap.reserveETH() * swap.reserveToken();
        assertGe(kAfter, kBefore, "k invariant must never decrease");
    }
}
