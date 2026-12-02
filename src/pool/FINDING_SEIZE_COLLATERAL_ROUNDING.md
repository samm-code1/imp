# Finding Report: Seizing 1 Base Unit of Collateral Transfers a Whole Share When Share Price Exceeds 1

**Severity Assessment:** Low (under normal 5%–20% APYs; Medium only if share price appreciates to beat gas costs)

---

### `title`
Liquidators can seize an entire pool share for 1 base unit of repayment when a `CollateralisableBorrowablePool` share price exceeds 1

---

### `summary`
`CollateralisableBorrowablePool._seizeCollateral()` converts a requested asset amount into ERC-4626 shares by rounding up (`previewWithdraw`), and transfers those whole shares to the liquidator while reporting only the requested asset amount back to `LendingCore`. `TargetHealthLiquidationEngine` prices and projects remaining collateral using that small requested asset amount instead of the value of the transferred share. When a share is worth multiple base units ($k > 1$), a liquidator can repeatedly repay 1 base unit to extract 1 full share worth $\lfloor k \rfloor$ base units, harming the borrower and forcing pool depositors to absorb artificial bad debt.

---

### `description`
`Onlend__onlend-contracts/src/pool/CollateralisableBorrowablePool.sol`, `_seizeCollateral()`, lines 230–249.

```solidity
    function _seizeCollateral(address violator, uint256 assets, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        if (assets == 0) revert InvalidCollateralArgs();

        _accrueInterest();

        uint256 shares = previewWithdraw(assets);

        _collateralToken.burn(violator, shares);
        ERC20Upgradeable._transfer(address(this), receiver, shares);

        _updateInterestRates();

        return (assets, shares);
    }
```

`BorrowableCollateralToken.collateralBalanceOf()` (`BorrowableCollateralToken.sol`, lines 46–48) reports a borrower's collateral in underlying units as `floor(b * k)`, where `b` is the share balance and `k = (totalAssets() + 1e6) / (totalSupply() + 1e6)`.

When `TargetHealthLiquidationEngine` (`TargetHealthLiquidationEngine.sol`, lines 493–554, 597–621) processes a seizure request `reqCols`, it approves `col.amount` in asset units, checks `_checkEntitlement()` on `col.amount`, and projects `remainingCols[i].amount = colAmount - col.amount` for `_checkTargetHealth()` and `_checkDust()`. `LendingCore.liquidate()` (`LendingCore.sol`, lines 430–436) passes `col.amount` to `seizeCollateral()` and never compares `convertToAssets(sharesSeized)` against `col.amount`.

Because `previewWithdraw(assets)` uses `ShareMath.toShares(..., Math.Rounding.Ceil)` and ERC-20 shares are indivisible integers, requesting `assets = 1` when `k > 1` computes `ceil(1 / k) = 1` whole share. `CollateralisableBorrowablePool._seizeCollateral()` transfers 1 whole share worth `floor(k)` asset units to `receiver`, yet returns `(1, 1)` to `LendingCore`. The pool should either round `shares` down (`Floor`) when converting from `assets`, or reconcile the actual asset value of `sharesSeized` in `TargetHealthLiquidationEngine` / `LendingCore`.

---

### `impact`
For every call with `assets = 1` on a `CollateralisableBorrowablePool` with share price `k`, the liquidator pays for 1 base unit of debt and receives 1 share worth `floor(k)` base units—a net leak of `floor(k) - 1` base units per call.

With a worked example at `k = 1e6` (1 share = 1.00 USDC on a 6-decimal pool), a borrower holding 1,000 shares (1,000 USDC) and owing 600 USDC loses all 1,000 shares across 1,000 calls while the liquidator repays only 0.001 USDC (`1,000` base units). On the final call, `TargetHealthLiquidationEngine` still projects `999.999` USDC of collateral remaining, while `LendingCore.liquidate()` (`LendingCore.sol`, lines 444–454) re-reads `loanOf(violator)`, finds zero collateral shares left, and writes off the remaining 599.999 USDC of debt onto pool depositors via `writeOffDebt()`.

**Limits:**
1. **Economic / Gas Bound:** Each transaction leaks at most `< 1` share (`floor(k) - 1` base units). At normal lending APYs (5%–20%), `k` stays between `1.05` and `2.72` for 1–5 years, leaking `0`–`1` base unit per call (`$0.000001` on USDC), which is unprofitable against gas. Exploiting this profitably requires `k` to appreciate far enough that `USD(floor(k) - 1)` exceeds the gas cost of `LendingCore.liquidate()` (for example, `k >= 10,000` on a 6-decimal pool on a low-gas L2, or `k >= 100` on an 8-decimal WBTC pool).
2. **Dust Rule Bound:** `_checkDust()` allows draining down to `colAmount >= minLeftoverValue + 1`; draining the final share with `assets = 1` additionally requires `b * (k - 1) >= minLeftoverValue` (otherwise the remaining tail must be swept via `type(uint256).max`).

---

### `attack_path`
**Preconditions:**
1. The lending app uses `TargetHealthLiquidationEngine` and lists a `CollateralisableBorrowablePool` whose share price `k = (totalAssets() + 1e6) / (totalSupply() + 1e6)` has appreciated above `1` (e.g., `k = 1e6`, so `convertToAssets(1) = 1e6`).
2. A violator has a liquidatable loan (`health < 1e18`) with `b = 1,000` shares (`1,000e6` asset units) in that pool and `600e6` units of borrow debt.
3. The violator's position is large enough that `b * (k - 1) >= minLeftoverValue`, and `socialiseBadDebt` is enabled on `LendingCore` (for the final write-off).

**Steps:**
1. The liquidator calls `LendingCore.liquidate(violator, [{colPool, 1}], [{debtPool, 1}])`.
2. `TargetHealthLiquidationEngine` evaluates `reqCols = 1` against `reqBors = 1`, passes `_checkEntitlement()`, sets `remainingCols = colAmount - 1`, and passes `_checkTargetHealth()` and `_checkDust()`.
3. `LendingCore` pulls `1` base unit of `debtPool` from the liquidator and calls `colPool.seizeCollateral(violator, 1, liquidator)`.
4. `CollateralisableBorrowablePool._seizeCollateral()` computes `previewWithdraw(1) = ceil(1 / 1e6) = 1` whole share, burns `1` collateral token from `violator`, transfers `1` pool share (worth `1e6` base units) to the liquidator, and returns `(1, 1)`.
5. The liquidator repeats steps 1–4 `1,000` times, paying `1,000` base units (`0.001 USDC`) in total and seizing all `1,000` shares (`1,000 USDC`).
6. On the 1,000th call, `LendingCore` re-reads `loanOf(violator)`, observes `collaterals.length == 0`, and calls `writeOffDebt()` on the remaining `599,999,000` base units (`599.999 USDC`), socializing the unbacked debt onto pool depositors.

---

### `recommendation`
Do not allow `seizeCollateral()` to transfer shares worth more than the `assets` approved by the liquidation engine. Two clean fixes exist:

1. **In `CollateralisableBorrowablePool._seizeCollateral()` (round shares down and reject zero-share seizures):**
```diff
-        uint256 shares = previewWithdraw(assets);
+        uint256 shares = convertToShares(assets);
+        if (shares == 0) revert InvalidCollateralArgs();
```
And in `TargetHealthLiquidationEngine._checkEntitlement()` / `LendingCore.liquidate()`, either verify `convertToAssets(sharesSeized) <= col.amount` or compute entitlement from the actual `assetsSeized` returned by the pool (returning `convertToAssets(shares)` from `_seizeCollateral` and validating it after Loop 2).

**Trade-off:** Rounding `shares` down (`Floor`) means seizures of less than `1` share (`assets < k`) revert with `InvalidCollateralArgs()`, and up to `< 1` share of requested `assets` stays unseized on partial liquidations. Full-position seizures (`type(uint256).max`) may leave up to `1` dust share on the violator if `colAmount` is not an exact multiple of `k` unless `type(uint256).max` paths explicitly seize `balanceOf(violator)` shares.

---

### `proof_of_concept`


---

### `assumptions_and_uncertainties`
- Assumes `k` has appreciated via borrow interest accrual to a level where `USD(floor(k) - 1)` exceeds single-transaction gas costs. At normal lending APYs (5%–20%), `k` remains near `1.0`–`2.7` over 1–5 years, making repeated `assets = 1` calls unprofitable.
- Distinct from `S128` in the engagement context, which describes 1-share residue left behind by same-pool `repay` rounding rather than `previewWithdraw(1)` transferring `floor(k)` asset value for 1 base unit of repayment.

