// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {PoCBase} from "./PoCBase.t.sol";

/// @notice Proofs for the zero-price oracle failure: the consumer fails open.
contract ZeroPricePoC is PoCBase {
    /// @dev A zero price on the *debt* asset makes the loan look infinitely healthy, so borrowing is unbounded.
    function test_debtPriceZeroUnboundedBorrow() public {
        _supply(alice, usdcPool, 100_000e6);
        _depositCollateral(bob, wethPool, 10e18);
        _borrow(bob, usdcPool, 15_000e6);

        // The USDC feed reports 0 for a block (a documented, permitted output of AggregatorV3Node/VaultSharePriceNode).
        _setPrice(usdcPool, 0);

        // Bob's USDC collateral (none) and debt are now priced at zero, so effectiveBorrow == 0.
        assertEq(_health(bob), type(uint256).max);
        assertFalse(_isLiquidatable(bob));

        // Bob borrows the whole pool even though his $20k of WETH backs only ~$16k.
        _borrow(bob, usdcPool, 85_000e6);
        assertEq(usdc.balanceOf(bob), 100_000e6);
        assertEq(usdcPool.debtOf(bob), 100_000e6);
        // Still unliquidatable at the zero price.
        assertFalse(_isLiquidatable(bob));

        // Price recovers: the loan is 100k debt against 20k of collateral.
        _setPrice(usdcPool, USDC_PRICE);
        assertTrue(_isLiquidatable(bob));
    }

    /// @dev A zero price on the *collateral* asset lets anyone seize all of it for one base unit of debt.
    function test_collateralPriceZeroFreeSeizure() public {
        _supply(alice, usdcPool, 100_000e6);
        _depositCollateral(bob, wethPool, 10e18);
        _borrow(bob, usdcPool, 15_000e6);

        _setPrice(wethPool, 0);
        assertTrue(_isLiquidatable(bob));

        // Carol repays 1 base unit (0.000001 USDC) and seizes 10 WETH (~$20,000).
        _liquidate(carol, bob, wethPool, 10e18, usdcPool, 1);

        assertEq(weth.balanceOf(carol), 10e18);
        assertEq(weth.balanceOf(bob), 990e18);
        // The rest of the debt is written off because the loan now holds no collateral.
        assertEq(usdcPool.debtOf(bob), 0);
    }
}
