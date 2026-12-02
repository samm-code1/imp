// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";

import {PoCBase} from "./PoCBase.t.sol";
import {CapsHookReceiver} from "src/hooks/modules/abstract/CapsHookReceiver.sol";
import {NominalCapsHookReceiver} from "src/hooks/modules/NominalCapsHookReceiver.sol";
import {ActionLib} from "src/hooks/lib/ActionLib.sol";
import {IPool} from "src/pool/interfaces/IPool.sol";

/// @notice Proofs for checklist items that map onto this codebase, beyond the zero-price finding.
contract ChecklistMatchesPoC is PoCBase {
    /// @dev Checklist "Collateral-Token Liquidity Lock" / "liquidity dependent withdrawal":
    ///      a healthy borrower's collateral is escrowed as pool shares and can only be withdrawn by
    ///      redeeming those shares, which is capped by `_idleLiquidity`. A third party can borrow all
    ///      idle liquidity, after which the collateral holder cannot withdraw anything, with no time
    ///      bound and no alternative exit.
    function test_collateralLockedByFullUtilisation() public {
        _supply(alice, usdcPool, 100_000e6);

        // Bob posts 10k USDC as collateral. This mints escrowed pool shares to the pool.
        usdc.mint(bob, 20_000e6);
        _depositCollateral(bob, usdcPool, 10_000e6);
        assertEq(usdcPool.collateralOf(bob), 10_000e6);

        // Carol posts WETH and borrows every accounted unit of USDC idle liquidity.
        weth.mint(carol, 100e18);
        _depositCollateral(carol, wethPool, 100e18);
        _borrow(carol, usdcPool, 110_000e6);
        assertEq(usdcPool.idleLiquidity(), 0);

        // Bob is healthy, has no debt, and his collateral is still worth 10k, but cannot exit.
        assertEq(_health(bob), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert();
        lendingCore.withdrawCollateral(IPool(address(usdcPool)), 10_000e6, 0, bob, bob);

        // Even a one-unit withdrawal is impossible.
        vm.prank(bob);
        vm.expectRevert();
        lendingCore.withdrawCollateral(IPool(address(usdcPool)), 1, 0, bob, bob);

        // Carol unwinding (repaying) is the only thing that restores Bob's exit.
        _repay(carol, usdcPool, 1_000e6);
        _withdrawCollateral(bob, usdcPool, 1_000e6);
        assertEq(usdcPool.collateralOf(bob), 9_000e6);
        assertEq(usdc.balanceOf(bob), 11_000e6);
    }

    /// @dev Checklist "Invariant violation due to inconsistent cap enforcement" + "Are cumulative
    ///      sums affected by rounding up": the supply/borrow caps are only checked on AFTER hooks of
    ///      deposits and borrows. Debt keeps accruing interest afterwards, so `totalDebt` (and
    ///      `totalAssets` for the supply cap) silently crosses the configured limit with no hook, and
    ///      the pool then rejects all further borrows until the debt is repaid down again.
    function test_borrowCapExceededByAccruedInterest() public {
        NominalCapsHookReceiver capsImpl = new NominalCapsHookReceiver();
        NominalCapsHookReceiver caps = NominalCapsHookReceiver(Clones.clone(address(capsImpl)));
        NominalCapsHookReceiver.PoolCapConfig[] memory initialCaps = new NominalCapsHookReceiver.PoolCapConfig[](0);
        caps.initialize(operator, operator, initialCaps);

        uint256 borrowCap = 15_000e6;
        vm.prank(operator);
        caps.addCap(address(usdcPool), CapsHookReceiver.CapType.Borrow, borrowCap);

        // Only the borrow AFTER hook is routed to the caps receiver.
        vm.startPrank(operator);
        usdcPool.setHookReceiver(address(caps));
        usdcPool.setHookBitmaps(0, uint256(1) << ActionLib.POOL_BORROW);
        vm.stopPrank();

        _supply(alice, usdcPool, 100_000e6);
        _depositCollateral(bob, wethPool, 10e18);
        _borrow(bob, usdcPool, borrowCap);
        assertLe(usdcPool.totalDebt(), borrowCap);

        // One year of accrued interest, with no pool operation firing the hook.
        _skip(365 days);

        uint256 debtAfterInterest = usdcPool.totalDebt();
        assertGt(debtAfterInterest, borrowCap);

        // The cap is now violated, and every further borrow reverts on the post-state check.
        vm.prank(bob);
        vm.expectRevert();
        lendingCore.borrow(IPool(address(usdcPool)), 1, bob, bob);
    }

    /// @dev Checklist "Funds trapped due to a missing settlement path" / "Missing fund recovery":
    ///      the pool accounts for idle liquidity as a stored number, not `balanceOf`. Underlying sent
    ///      directly to the pool is never counted in `totalAssets`/`idleLiquidity` and is not
    ///      withdrawable by any share holder; there is no sweep. It stays in the pool forever (only
    ///      a flash loan, which must be repaid in the same transaction, can move it).
    function test_donatedUnderlyingIsPermanentlyStranded() public {
        _supply(alice, usdcPool, 100_000e6);

        uint256 donated = 1_000e6;
        usdc.mint(address(this), donated);
        usdc.transfer(address(usdcPool), donated);

        // The donation changes the balance but not the accounting.
        assertEq(usdc.balanceOf(address(usdcPool)), 101_000e6);
        assertEq(usdcPool.totalAssets(), 100_000e6);
        assertEq(usdcPool.idleLiquidity(), 100_000e6);

        // Alice can only redeem her accounted assets; the donation stays behind.
        vm.prank(alice);
        usdcPool.redeem(100_000e6, alice, alice);

        assertEq(usdcPool.totalAssets(), 0);
        assertEq(usdcPool.totalSupply(), 0);
        assertEq(usdc.balanceOf(address(usdcPool)), donated);
    }
}
