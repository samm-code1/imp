# Phase 3 — hunting the open "Areas of concern"

Method: for each §2 "Areas of concern (review targets, not known issues)" line in
`context/Onlend_Context_File_final.md`, I traced every reachable path and looked for a contradiction between the
documented behaviour and the code. A statement the code contradicts decides nothing, so a code/doc contradiction is
the best place for a new issue.

## Cleared (defended — do not submit)

1. **Escrow coverage (`CollateralisableBorrowablePool`).**
   `pool.balanceOf(pool) == collateralToken.totalSupply() + donations` on every path:
   deposit mints both by `shares`; withdraw burns both by `shares`; seize burns the violator's and transfers the
   escrow's by `shares`. Direct ERC-4626 deposits only add surplus. Matches
   `invariant_PoolShareBalanceMatchesCollateralBackingAndDonations`.

2. **Rounding in `seizeCollateral` / `collateralOf`.**
   `collateralOf(b) = floor(b·(A+V)/(S+V))`; `previewWithdraw(collateralOf(b)) = ceil(floor(b·k)/k) <= b`.
   Residual shares always price to `floor(residual·k) = 0`, so the violator only keeps zero-value dust. The opposite
   direction (`previewRedeem(previewWithdraw(x)) > x`) gives the liquidator at most ~`k` asset units, bounded by the
   `1e6` virtual offset; not material for 6–18 decimal tokens.

3. **Scaled-debt conversions.** `index` only grows (`calcBorrowIndex >= prev`), so `toScaledRepayment(balanceOf)`
   exactly clears to zero; repaying less than `balanceOf` cannot clear (floor always drops below `scaled`); bucket
   totals move by the same integer as the account, so `totalScaledDebt == sum(scaledBalanceOf)` holds.

4. **IRM migration interest.** Debt is restated at the *updated* indices, so no accrued interest is avoided; rounding
   only rounds *up* (S146). Bucket changes are value-neutral up to that rounding.

5. **Ordering.** Every entry point accrues before converting/reading and updates rates after; `mint`/`burn`/`sync`/
   `updateBorrowRates` require `_lastUpdateTs == block.timestamp`. No path reorders them.

6. **`AdaptiveCurveBorrowRate` arithmetic.** `err ∈ [-1e18, 1e18]`, `coefficient ∈ [~1e16, 0.99e18]` for negative
   `err`, so the curve multiplier never goes negative; `wExp` clips at `WEXP_UPPER_BOUND`; `isValid` bounds
   `targetRateMax·curveMultiplier <= 10e18`. No reachable revert/overflow found for valid params.

7. **Fee-share pricing.** Both fees convert against `totalAssets - fees`; the post-booking price is exactly the
   pre-booking entitled price when the floors are exact, and above it otherwise. `fees <= accrued <= totalDebt <=
   totalAssets`, so `assets` cannot underflow. Pending and booked shares use the identical `_feeShares` formula.

8. **`IndexYieldAdapter` ring buffer / binary search.** `end = min(count, ceilDiv(window, MIN_SPACING)+1)`; the
   newest checkpoint at or before `cutoff` has index `<= ceilDiv`, which is inside `[1, end-1]`. `low == end` only
   when the searched window has no qualifying checkpoint. No overwritten/unrecorded slot is read.

9. **Projected `loanAfter` vs settlement.** `previewWithdraw` rounds shares up, so actual remaining collateral is
   `<=` the engine's projection; the target-health upper bound is therefore still honoured (actual health lower).
   The only gap is the dust rule, and it is bounded by the ~`k` rounding unit (below).

10. **Hook-data layout.** `WhitelistHookReceiver` position 0/1 matches every `ActionLib` encoding
    (`LC_DEPOSIT_COLLATERAL`, `LC_BORROW`, `LC_LIQUIDATE`, `POOL_DEPOSIT_COLLATERAL`, `POOL_BORROW`, `POOL_DEPOSIT`,
    `POOL_MINT`, `POOL_SEIZE_COLLATERAL`, `POOL_TRANSFER`). No mismatch found.

## Remaining candidates (verify before submitting)

### C1 — Fees are booked on interest that is then written off (Low/Medium, medium confidence)

`src/pool/abstract/Borrowable.sol:513-524`. `_writeOffDebt` calls `_accrueInterest()` *first*, so operator/Onlend fee
shares are minted on the interest of the debt that is burned in the same call. Fee recipients therefore hold shares
backed partly by depositors' remaining principal, even though the interest they were paid on is never collected. The
fee shares do bear the write-off pro rata, but for a default small relative to the pool they keep most of the fee.

- Not in §6 (which lists fee rounding, forfeited fee shares, and retention+fixed > 100%, not fees on defaulted
  interest).
- Risk: `_writeOffDebt`'s own NatSpec says "Interest is accrued first, so retention up to now is booked against the
  debt it accrued on before that debt is removed", and §2.5 says fees "bear write-off losses like any other share".
  A judge may treat this as the accepted design.
- PoC sketch: seed a two-borrower pool, accrue interest, write off one borrower, compare a depositor's redeemable
  assets with `fixedFeeBps=0` vs `fixedFeeBps>0`.

### C2 — `_checkDust` can be defeated by the seize rounding (Low/Info, low confidence)

`TargetHealthLiquidationEngine._checkDust` (`:545-555`) values the projected `remainingCols`, but
`CollateralisableBorrowablePool._seizeCollateral` burns `previewWithdraw(seized)` shares, so the *actual* remaining
collateral is up to ~`k` units lower. A liquidation the engine approved as leaving `minLeftoverValue` can leave
slightly less, and if it leaves zero, `LendingCore` treats it as a full-collateral seizure and writes off the
remaining debt. This is the rounding-assisted version of S176 ("small liquidations can also lower health through
rounding") / S180, so it will probably be grouped as known. Only worth pursuing if the rounding can be made
*repeatable* for a material amount, which the `1e6` virtual offset prevents.

### C3 — Write-off loop couples unrelated pools (Info, low confidence)

`src/lending-core/LendingCore.sol:443-454`. A liquidation that leaves the violator with no collateral writes off
**every** borrow in one loop. If any one pool's `writeOffDebt` reverts (issuer freeze on that pool's token, a paused
`POOL_WRITE_OFF_DEBT` hook, a failing IRM), the whole liquidation reverts — including the repayments/seizures in the
other pools. Root causes are covered by S110 (issuer freezing intended), S149 (failing modules) and S181 (reverting
hooks), so this is likely deduplicated, not new.

## Recommended next step (highest expected value)

The static pass is saturated. The remaining gaps are *properties*, not hand-readable bugs. Write targeted property
tests (they are cheap with the existing harnesses) for:

1. `getLoanHealth(loanAfter(depositCollateral)) >= getLoanHealth(loanBefore)` and `>= after repay`, fuzzing
   same-pool collateral+borrow and share price below one. This is the §2.1/§2.7 invariant `LendingCore` depends on.
2. `seize` entitlement: `receivedValue <= repayValue * (1 + bonus)` fuzzed over `health`, `bonus`, `assetDecimals`,
   and zero-amount/absent-pool requests.
3. Escrow and `totalScaledDebt == sum(scaledBalanceOf)` fuzzed through write-off + seize + sync sequences (the
   existing invariant suites skip the same-pool write-off price-below-one path in part).
4. Fee-share pricing: depositor redeemable value before/after `accrueInterest` with fuzzed `fixedFee`/`splitFee`/
   `retention`, including `assets -> 0`.
