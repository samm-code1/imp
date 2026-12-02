# Onlend — Phase 2: core-path findings (LendingCore → engine → pools)

Scope: `LendingCore` (`borrow`/`withdrawCollateral`/`liquidate`), `FactorLoanEvaluator`,
`TargetHealthLiquidationEngine`, `Borrowable` / `CollateralisableBorrowablePool`,
`MultiInterestDebtToken`, plus the oracle consumer. Read "backwards" from the end of
`LendingCore.liquidate`, `TargetHealthLiquidationEngine.liquidate` and the pool internals.

New PoC added: `test/poc/ManufacturedBadDebtPoC.t.sol` (passes).

---

## F-1 (High) — A liquidator can manufacture *avoidable* bad debt and socialise it

Code:
- `TargetHealthLiquidationEngine.liquidate`, partial branch: `src/liquidation/TargetHealthLiquidationEngine.sol:325-331`
- `_checkDust` skipped when all collateral is seized: `:330`, `:545-555`
- `LendingCore.liquidate` writes off **every** remaining borrow when the loan holds no collateral:
  `src/lending-core/LendingCore.sol:443-454`
- entitlement only requires `repay >= seizeValue / (1 + bonus)`: `TargetHealthLiquidationEngine.sol:494-512`

Why it is wrong: the engine accepts a request that seizes **all** collateral for the *minimum*
repayment `C / (1 + bonus)`, even when `C > D`. Because the loan is left with debt and no
collateral, the dust rule is skipped (`noCollateralLeft`) and `LendingCore` then writes that debt
off. The liquidator therefore maximises profit by repaying *less* than the debt and pushing the
rest onto depositors, even though the collateral covered the whole debt.

PoC (`test/poc/ManufacturedBadDebtPoC.t.sol`):
- 0.54 WETH collateral, borrow 800 USDC at $2000 → health 1.08.
- WETH falls to $1600 → collateral $864, debt $800, health 0.864 (liquidatable), **raw collateral
  still > debt**.
- Liquidator repays 790 USDC, seizes all 0.54 WETH, and `BadDebtSocialised(…, 10e6)` fires.
- Pool `totalAssets` drops by exactly the written-off 10 USDC; liquidator nets $74 vs $64 on a full
  repayment.

Root cause: the `noCollateralLeft` exemption from `_checkDust` lets a liquidator stop repaying
wherever they like; `LendingCore` then treats “no collateral” as licence to erase the debt. The
`_checkTargetHealth` check cannot catch it because the projected loan has zero collateral ⇒ health 0
⇒ always `<= target`.

Suggested fix: only allow the all-collateral seizure to trigger a write-off for the *genuine*
shortfall (`D - C`), or require the liquidator to repay `min(D, C)` when seizing all collateral
(i.e. clamp the seizure by the debt actually repaid), or move the socialisation decision out of the
liquidator's transaction.

---

## F-2 (High / config-dependent) — The documented `collateralFactor * (1 + maxBonus) < 1` invariant is not enforced anywhere

Code:
- `FactorLoanEvaluator._checkCollateralFactor` allows up to `1e4` (100%): `FactorLoanEvaluator.sol:285-287`
- `TargetHealthLiquidationEngine._checkBonusRange` only checks `minBonus <= maxBonus`; `maxBonus` can
  be up to `65535` (>600%): `TargetHealthLiquidationEngine.sol:468-470`
- Both contracts are independent clones with independent admins; nothing cross-checks them.

The engine's own NatSpec (`TargetHealthLiquidationEngine.sol:55-64`) states the invariant must hold
or “anyone can extract it by borrowing to their limit and liquidating themselves once the loan tips
over, which may take no more than accrued interest, repeatably and at any size.” That is exactly the
self-liquidation extraction path, and it is a *configuration foot-gun* with no guard rail. A
deployment with `collateralFactor = 1e4` and any non-zero bonus is unsafe out of the box.

Suggested fix: validate at configuration time (e.g. the factory / an integration check when wiring
evaluator+engine), cap `maxBonus`, and/or require `collateralFactor * (1 + maxBonus) <= 1e4` in the
deployment flow. At minimum document the required relationship per pool.

---

## F-3 (Critical, already known) — Zero price is a valid answer and flows straight into health / liquidation

- `OracleConsumer._oracleValue` has no zero/sanity check: `src/oracle-consumer/abstract/OracleConsumer.sol:74-77`
- `AggregatorV3Node.process` returns a zero answer as a zero price: `AggregatorV3Node.sol:27-41`
- `VaultSharePriceNode` / `ReducerNode` can also produce 0: `VaultSharePriceNode.sol:38-50`,
  `ReducerNode.sol:98-153`
- `FactorLoanEvaluator.getLoanHealth` returns `max` when `effectiveBorrow == 0`: `FactorLoanEvaluator.sol:258`

Re-verify `test/poc/ZeroPricePoC.t.sol` still passes. Fix: fail closed on `price == 0` (and on a
future `updatedAt`), unless an explicit constant/allow-zero node is used.

---

## F-4 (Medium) — Oracle freshness / unit guarantees are opt-in and inconsistent

- `StalenessCircuitBreakerNode` returns the fallback parent **without checking its staleness**:
  `StalenessCircuitBreakerNode.sol:34-36`
- `PriceDeviationCircuitBreakerNode` returns its fallback unchecked: `PriceDeviationCircuitBreakerNode.sol:44-46`
- `AggregatorV3Node` passes a future `updatedAt` through, so `block.timestamp - tolerance <= timestamp`
  treats it as fresh forever: `AggregatorV3Node.sol:23-24`
- `SequencerUptimeNode` underflows on a future `startedAt` (temporary DoS): `SequencerUptimeNode.sol:51`
- `NodeOracle.getPrice` only checks the node exists, not that the result is fresh or non-zero:
  `NodeOracle.sol:85-90`
- `assetDecimals` is operator-supplied and never checked against `IERC20Metadata(pool.asset()).decimals()`:
  `NodeOracle.setNodeId` `:76-82`, `_setNodeId` `:127-131`; used in `OracleConsumer._oracleValue`.

Answer to “no stale checks?”: there is **no mandatory** staleness check — it must be composed into
the node graph, and even then the fallback branch is unchecked. That is a trust/configuration issue
that can mis-price health and liquidations.

---

## F-5 (Medium) — A broken / deprecated IRM can brick repays, liquidations and write-offs

- `MultiInterestDebtToken._updateBorrowRates` calls `IIRM.borrowRate` / `retentionRate` for **every**
  supported IRM, deprecated included: `MultiInterestDebtToken.sol:491-503`; each pool op calls it via
  `Borrowable._updateInterestRates`: `Borrowable.sol:595-600`
- `removeIrm` requires `totalScaledDebt == 0`, so an IRM with debt can never be removed: `:230-243`
- `_syncAccount` keeps an account on a deprecated IRM forever when no active IRM applies: `:452-479`
  (this is the annotation at `:465`; it is real).
- Consequence: an external/upgraded borrow-rate module that reverts makes `repay`, `liquidate`, and
  `writeOffDebt` revert for the whole pool, and the IRM cannot be removed while it holds debt. That
  is a permanent DoS on the only escape paths.

---

## F-6 (Medium/Low) — `BasePool._lendingCore` is immutable and completely unvalidated

`src/pool/abstract/BasePool.sol:69` sets `_lendingCore = lendingCore_` with:
- no zero-address check,
- no `ILendingCore` ERC-165 check,
- no setter / recovery path,
- no event.

A typo or wrong binding at `initialize` permanently bricks the pool: only `lendingCore` can call the
pool entry points, and no one can change the address again. Since pools hold user funds and have no
sweep/rescue, this is a one-way operational risk. `LendingCore.addPool` also does not verify
`pool.lendingCore() == address(this)`, so a pool bound to a different core can be listed and will
reject every routed action.

Suggested: validate non-zero + ERC-165 at init, emit an event, and/or check the two-way binding in
`_addPool`.

---

## F-7 (Low/Medium) — Permissionless dust collateral can brick an account if any listed pool is not configured

- `depositCollateral` is permissionless and credits any `onBehalfOf`: `LendingCore.sol:307-329`
- `loanOf` includes any pool with a non-zero `collateralOf`: `:539-552`
- `FactorLoanEvaluator._getPoolFactorsStorage` / `NodeOracle.getPrice` / engine `_getCollateralBonusStorage`
  revert for unknown pools: `FactorLoanEvaluator.sol:280-283`, `NodeOracle.sol:85-90`, `TargetHealthLiquidationEngine.sol:460-463`

If a listed pool is missing its evaluator factors or oracle node (deployment-order mistake), anyone
can deposit 1 wei of that pool's asset to any account; `loanOf` then reverts inside the evaluator, so
that account's `borrow` / `withdrawCollateral` / `liquidate` all revert until the operator fixes the
config (and it can be re-dusted). The deployment ordering is documented, but it is fragile.

---

## F-8 (Low) — `_checkTargetHealth` never requires the liquidation to *improve* health

`TargetHealthLiquidationEngine._checkTargetHealth` only reverts when `healthAfter > target`
(`:531-535`). A liquidation that lowers health (seizes collateral whose bonus is worth more than the
debt cleared) is accepted, and a seizure that leaves zero collateral passes trivially (health 0 ⇐
target). Combined with F-1 this is what lets the liquidator take everything. The docs acknowledge
health-reducing liquidations below the `cf*(1+bonus) < 1` line; the code should at least reject a
seizure that leaves the loan with no collateral unless it is a genuine shortfall (see F-1).

---

## Answers to the in-code `@audit` notes

1. `TargetHealthLiquidationEngine.sol:328` — **valid concern**. The `noCollateralLeft` branch skips
   the dust rule; combined with the write-off in `LendingCore` it allows avoidable bad debt. See F-1.
2. `OracleConsumer.sol:73` — **valid**. Prices come from `NodeOracle.getPrice` → `NodeManager.process`
   → per-node logic. There is no built-in staleness/zero check here; it must be configured in the
   graph, and the circuit-breaker fallbacks are themselves unchecked. See F-3/F-4.
3. `MultiInterestDebtToken.sol:239` — **not a bug**. `delete _irmData[irmId]` resets the struct
   (`status = NONE`), so `isIrmSupported` returns false. The address arrays are managed separately;
   there is no “vacant slot” left in the mapping. The real issue in `removeIrm` is the inability to
   remove an IRM that still holds debt (F-5), not the delete.
4. `MultiInterestDebtToken.sol:465` — **valid**. An account on a deprecated IRM stays there forever
   if no active IRM applies. It keeps accruing at the old rate and the IRM cannot be removed.
5. `MultiInterestDebtToken.sol:481` — **valid and important**. `_updateBorrowRates` calls every
   supported IRM (including external modules) while holding `_idleLiquidity`/`totalSupply` read
   before the loop; a reentrant module would be overwritten with stale rates. It is a trusted-module
   assumption, but a single bad module bricks the pool (F-5).
6. `BasePool.sol:69` — **valid**. No validation, no setter, no event; a bad binding is permanent.
   See F-6.
7. `InterestMath.sol:19` — **not a bug**. `calcUtilisation` receives the real `_idleLiquidity`
   (`Borrowable._updateInterestRates` → `updateBorrowRates(_idleLiquidity)`), not `idle + 1e6`.
   `ShareMath.VIRTUAL_ASSETS` is only used in share↔asset conversions, so it never leaks into
   utilisation. The ~dust from virtual shares affects pricing, not utilisation, and is bounded.

---

## Other things confirmed / worth keeping on the list

- `Borrowable.maxRedeem` caps by `_idleLiquidity`; this is the collateral-lock / H-01 issue already
  PoC'd (`test_collateralLockedByFullUtilisation`). It is a real liveness/exit risk, not just a
  theoretical one.
- Caps are enforced only on AFTER hooks of entry actions; interest silently crosses them (already
  PoC'd: `test_borrowCapExceededByAccruedInterest`).
- Donated underlying is not accounted and has no sweep (already PoC'd:
  `test_donatedUnderlyingIsPermanentlyStranded`).
- `LendingCore.loanOf` iterates every listed pool (deprecated included); pools can never be
  delisted, so gas grows monotonically and a broken pool can brick every health check.
- `_seizeCollateral` (`CollateralisableBorrowablePool.sol:230-249`) transfers escrowed pool shares,
  not underlying, so a liquidator’s reward is itself subject to `maxRedeem`/idle — good for
  “seizure not blocked by lent-out pool”, bad for realising the reward.
