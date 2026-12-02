// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {console2} from "forge-std/console2.sol";

import {PoCBase} from "./PoCBase.t.sol";
import {ComposedIRM} from "src/pool/irm/ComposedIRM.sol";
import {MultiInterestDebtToken} from "src/pool/debt/MultiInterestDebtToken.sol";
import {IPool} from "src/pool/interfaces/IPool.sol";

/// @notice Same-pool bad-debt first-exit.
///
///         A liquidation that seizes the whole collateral and then writes off the
///         remaining debt devalues the seized shares by the same write-off, which
///         can make the liquidation unprofitable (`Write-off devalues seized
///         shares`, S129). A liquidator can avoid that cost by splitting the
///         liquidation: seize everything except a residue that satisfies the dust
///         rule (so the write-off is skipped, S128), redeem the seized shares at
///         the pre-write-off price, then seize the residue and trigger the
///         write-off. The devaluation then falls on the remaining suppliers.
contract SamePoolFirstExitPoC is PoCBase {
    address internal dave = makeAddr("dave");

    function setUp() public override {
        super.setUp();

        // Make interest accrue fast so the same-pool loan goes deeply underwater.
        address irmAddr = MultiInterestDebtToken(usdcPool.debtToken()).getSupportedIrmIds()[0];
        vm.prank(operator);
        ComposedIRM(irmAddr).setBorrowRate(ComposedIRM.BorrowRateType.FIXED, abi.encode(uint256(10e18)));

        usdc.mint(alice, 100_000e6);
        usdc.mint(dave, 100_000e6);
        usdc.mint(bob, 10_000e6);

        _supply(alice, usdcPool, 100_000e6);
        _supply(dave, usdcPool, 100_000e6);

        // Same pool for collateral and debt.
        _depositCollateral(bob, usdcPool, 10_000e6);
        _borrow(bob, usdcPool, 8_500e6);

        // 1,000% APR for half a year => debt grows ~148x, collateral only ~4.76%
        // of the pool, so the loan is deeply underwater and a write-off is huge.
        _skip(182.5 days);
    }

    function test_singleCallFullLiquidationIsUnprofitable() public {
        assertTrue(_isLiquidatable(bob));

        uint256 colAmount = usdcPool.collateralOf(bob);
        uint256 repay = _repayFor(colAmount);
        uint256 carolBefore = usdc.balanceOf(carol);
        uint256 daveBefore = usdcPool.convertToAssets(usdcPool.balanceOf(dave));

        _liquidate(carol, bob, IPool(address(usdcPool)), colAmount, IPool(address(usdcPool)), repay);

        uint256 carolAfter = usdc.balanceOf(carol) + usdcPool.convertToAssets(usdcPool.balanceOf(carol));
        uint256 daveAfter = usdcPool.convertToAssets(usdcPool.balanceOf(dave));

        console2.log("single-call: carol before", carolBefore);
        console2.log("single-call: carol after", carolAfter);
        console2.log("single-call: dave before", daveBefore);
        console2.log("single-call: dave after", daveAfter);

        assertEq(usdcPool.debtOf(bob), 0, "all debt closed");
        assertLt(carolAfter, carolBefore, "full liquidation loses for the liquidator");
    }

    function test_splitLiquidationProfitsAndShiftsLossToSuppliers() public {
        uint256 snap = vm.snapshot();

        // --- baseline: one full liquidation + write-off ---
        uint256 colAmount = usdcPool.collateralOf(bob);
        uint256 carolBefore = usdc.balanceOf(carol);

        _liquidate(carol, bob, IPool(address(usdcPool)), colAmount, IPool(address(usdcPool)), _repayFor(colAmount));
        uint256 carolSingle =
            usdc.balanceOf(carol) + usdcPool.convertToAssets(usdcPool.balanceOf(carol));
        uint256 daveSingle = usdcPool.convertToAssets(usdcPool.balanceOf(dave));

        vm.revertTo(snap);

        // --- split: seize all but a dust-satisfying residue, redeem, then finish ---
        colAmount = usdcPool.collateralOf(bob);
        // Leave at least minLeftoverValue (10e18 oracle units => 10e6 base units).
        uint256 residue = 11e6;
        uint256 seize1 = colAmount - residue;
        uint256 repay1 = _repayFor(seize1);

        _liquidate(carol, bob, IPool(address(usdcPool)), seize1, IPool(address(usdcPool)), repay1);

        // The residue keeps the write-off from firing.
        assertEq(usdcPool.debtOf(bob) > 0, true, "write-off must be skipped");

        uint256 seizedShares = usdcPool.balanceOf(carol);
        vm.prank(carol);
        usdcPool.redeem(seizedShares, carol, carol);

        // Finish: seize the residue, which empties the collateral and writes off debt.
        uint256 col2 = usdcPool.collateralOf(bob);
        _liquidate(carol, bob, IPool(address(usdcPool)), col2, IPool(address(usdcPool)), _repayFor(col2));

        uint256 carolSplit =
            usdc.balanceOf(carol) + usdcPool.convertToAssets(usdcPool.balanceOf(carol));
        uint256 daveSplit = usdcPool.convertToAssets(usdcPool.balanceOf(dave));

        console2.log("single: carol", carolSingle);
        console2.log("split : carol", carolSplit);
        console2.log("single: dave ", daveSingle);
        console2.log("split : dave ", daveSplit);

        assertEq(usdcPool.debtOf(bob), 0, "write-off");
        assertLt(carolSingle, carolBefore, "single call loses");
        assertGt(carolSplit, carolBefore, "split is profitable");
        assertGt(carolSplit, carolSingle, "split beats single call");
        assertLt(daveSplit, daveSingle, "supplier bears the shifted loss");

        uint256 carolGain = carolSplit - carolSingle;
        uint256 daveLoss = daveSingle - daveSplit;
        console2.log("carol gain from splitting", carolGain);
        console2.log("dave extra loss         ", daveLoss);
        assertGt(carolGain, daveLoss, "the other supplier Alice absorbs the remainder");
    }

    function _repayFor(uint256 seize) internal view returns (uint256) {
        // Health is far below BONUS_RAMP_END_HEALTH, so the max bonus applies.
        assertLe(_health(bob), BONUS_RAMP_END_HEALTH);
        uint256 denom = 1e4 + USDC_MAX_BONUS;
        return (seize * 1e4 + denom - 1) / denom + 1;
    }
}
