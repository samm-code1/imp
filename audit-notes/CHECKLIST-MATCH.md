# Onlend — checklist cross-check (personal checklist → codebase)

Source checklist: `~/Downloads/newchecklist/Final checklist ) 245f00d0c75c807d8d29ebe22c9eb06b.md`
Codebase: `~/Documents/audit/workspace/Onlend__onlend-contracts` (`src/`, Solidity 0.8.34, `via_ir`, `evm_version = "prague"`)

Method: every checklist heuristic was read against `src/`, grouped by root cause, and kept only when the
code actually contains the pattern. "Handled" means the code already defends against it (listed because the
checklist asks the question). "N/A" means the mechanism does not exist in this protocol (no DEX, perps,
order book, GMX, cross-chain, proxy, vesting, staking, Permit2, ETH custody, `block.number`, etc.).

Reproduction:

```bash
forge test --match-path test/poc/ZeroPricePoC.t.sol            # 2 existing tests (critical finding)
forge test --match-path test/poc/ChecklistMatchesPoC.t.sol     # 3 new tests added with this review
```

---

## 0. KNOWN-ISSUE TRIAGE against `context/` (read this first)

`context/` is the Sherlock engagement package: `Onlend_Context_File_final.md` §6 is the project's known-issues /
accepted-risks list, `statements.json` holds the engagement's 189 assessed statements, and `scope.json` lists the
**56 in-scope files**. Everything below was cross-checked against it. Result:

> **Every finding in §0.1 is disclosed in §6 or accepted by a `true_finding: leans_accepted` statement.
> C-01's root cause and M-05 are additionally in out-of-scope files.**

Scope exclusions (`scope.json`, S6):
`src/oracle/**` (NodeOracle, NodeManager, all nodes), `src/factories/**`, every `interfaces/` directory and
`src/lib/ExpLib.sol`. "Treat them as working as documented." (S6) In-scope consumers "use the price as returned;
freshness, staleness and L2 sequencer checks are the job of the node graph (out of scope)" (S96).

| My ID | Known? | Statement(s) that cover it | Verdict |
|---|---|---|---|
| C-01 zero price | **Yes, and root cause out of scope** | S67 + S171 "**Zero price.** A zero price is accepted and values the position at zero." (known: leans_accepted); S96 / S6 oracle out of scope, in-scope consumers use price as returned | Disclosed. `leans_accepted` only sends a Medium+ finding to the team, who will point at S171; the impact (max health on zero debt, free seizure on zero collateral) is the direct meaning of "values the position at zero". The oracle node is out of scope. **Not a viable new finding.** |
| H-01 collateral locked by full utilisation | **Yes, decisive** | S141 "**Escrowed collateral is lent out** ... a collateral withdrawal can fail for lack of idle liquidity. Seizures are unaffected."; S135 (seizures pay shares, maybe not redeemable); S22/S23 (§2.2 design); S131 (last redeemers bear loss) | Disclosed root cause + impact. The "third party borrows all idle" is only the trigger. **Invalid.** |
| M-01 caps exceeded by interest | **Known by class** | S90/S187 "Caps can be set below current exposure. Actions that raise exposure then revert."; S182 "hooks only fire for enabled actions ... a cap can be exceeded by minting"; S134 | Same defect/impact (exposure over cap → raising actions revert). Interest as the *cause* is not literally listed, but the state and harm are. Low at best (no loss, admin can raise the cap). **Weak.** |
| M-02 deprecated IRM / failing modules | **Yes, decisive** | S36/S145 (deprecated IRM keeps debt); S37/S148 (lazy assignment); S149 (failing module blocks every pool op); S150 (reentrant rate module) | **Invalid.** |
| M-03 missing module config / 1-wei griefing | **Yes, decisive** | S115/S116 (configure before listing / listed pool unknown → revert); S66/S169 (reverting price blocks loans); S123 (depositCollateral needs no authorisation from onBehalfOf); S125 (dust gas griefing); S118/S120 (incompatible modules accepted as misconfig) | **Invalid.** |
| M-04 no slippage on ERC-4626 | **Intended** | S20 "ERC-4626 entry points have no slippage or deadline parameters, as the standard defines them." (true_finding: leans_accepted) | Design decision. **Invalid.** |
| M-05 oracle fallback/staleness/future/sequencer | **Out of scope** | S6 + S96 (oracle/freshness/staleness/sequencer = node graph, out of scope); S44 "An adapter value with `updatedAt` in the future is treated as fresh" (the in-scope yield-adapter analogue, leans_accepted) | **Invalid.** |
| L-01 donations / no sweep | **Yes, decisive** | S133 "**Donations are lost** ... cannot be recovered"; S24; S103 "no rescue path for funds stuck by a bug" | **Invalid.** |
| L-02 `assetDecimals` mismatch | **Yes, leans_accepted** | S172 "`NodeOracle` accepts asset decimals that do not match the pool's asset." (and NodeOracle is out of scope) | **Invalid.** |
| L-03 VaultSharePrice / IndexYieldAdapter | **Yes** | S173 (leans_accepted); S60; S167; S168 | **Invalid.** |
| L-04 unbounded growth / gas | **Yes, decisive** | S117; S80/S125; S183 | **Invalid.** |
| L-05 oracle/evaluator/engine swaps | **Yes / trusted-operator** | S2 (swappable modules), S64 (changes apply immediately to every loan), S69 (switching the oracle can liquidate existing loans at once), S99/S112/S122 (operator and roles fully trusted), S120 (engine/evaluator mismatch accepted as misconfig) | **Invalid.** |
| I-01 EIP-1153 | **Yes, decisive** | S114; S93 | **Invalid.** |
| I-02 dust / zero supply | **Yes** | S136; S137; S138 | **Invalid.** |
| I-03 fee rounding | **Yes, decisive** | S161; S54 | **Invalid.** |
| I-04 flash-loan idle / protected collateral loanable | **Yes, decisive** | S139; S140; S24/S25/S26 | **Invalid.** |
| I-05 permissionless `depositCollateral(onBehalfOf)` | **Yes, decisive** | S123; S125 | **Invalid.** |

Also relevant: S74 (`true_finding: decisive`) states the engine invariant "every rounding runs against the
liquidator, and no non-zero collateral is released against a repayment valued at zero." I checked the zero-price
free-seizure against it: with a zero *borrow* price the engine reverts (`requiredValue > 0`, `repayValue = 0`), and
with a zero *collateral* price the collateral is not "non-zero" by value, so S74 is not violated.

Conclusion: the checklist cross-check in this file is a **triage map**, not a set of valid submissions. The known
list is exhaustive for these patterns. Section 0.1 lists the only places the context itself still invites scrutiny.

### 0.1 Remaining leads (the context's own open questions, `scope: leans_accepted` in `statements.json`)

These are flagged *by the context* as things to examine, not as accepted risks: **S17** (liquidation/write-off when
one `CollateralisableBorrowablePool` is both borrowed from and collateral, share price < 1), **S29** (escrow
invariant), **S30** (rounding in `seizeCollateral`/`collateralOf`), **S41/S49** (`AdaptiveCurve` arithmetic),
**S63** (IndexYieldAdapter ring buffer), **S71** (evaluator monotonicity), **S72** (health rounding at 1e18),
**S83** (projected `loanAfter` vs settled).

What I found after checking them:

1. **S30 vs S74 — dust in the liquidator's favour.** `CollateralisableBorrowablePool._seizeCollateral` prices
   `shares = previewWithdraw(assets)` with rounding **up**, so the liquidator receives share value up to one base
   unit *above* the `assets` the entitlement was priced on, while the violator loses that same unit. It is the
   opposite direction to S74's "every rounding runs against the liquidator", but bounded by one base unit per
   seizure — not Low severity.
2. **S71/S123/S146 — a repayment can raise debt (and lower health) through a sync.** `LendingCore` skips the health
   check after `repay` because repayment is assumed monotone. `_burnDebt` re-syncs the account; if it moves to an
   IRM whose index is `newIndex`, `_syncAccount` rounds the restated debt up by up to `newIndex / 1e18` base units
   (`ceil(ceil(debt * 1e18 / newIndex) * newIndex / 1e18)`). At a normal index this is 1–2 base units, but an
   **idle active IRM with a high stored rate compounds its index even with zero debt**
   (`_updateIrmBorrowIndex` updates every supported IRM), so `newIndex` can be orders of magnitude above `1e18`.
   `syncAccount` is permissionless, and a **1-base-unit third-party `repay` triggers the same sync**, so neither
   the operator nor the borrower is needed.

   **Proven** in `test/poc/SyncDebtJumpPoC.t.sol` (3/3 pass):
   - 1 000 % fixed IRM added idle, 3 years: a permissionless `syncAccount(bob)` raises bob's debt from
     **15 341.33 USDC to 10 686 423.75 USDC** (jump `newIndex/1e18 ≈ e^30 ≈ 1.07e13` base units); bob becomes
     liquidatable.
   - the same jump is triggered by carol's **1-base-unit `repay`** (no authorisation from bob), proving the
     `LendingCore.repay` monotonicity assumption is false.
   - control at 10 % APR over 3 years: the jump is **2 base units**, i.e. what S146 calls "slightly".

   **Verdict: still known / likely invalid.** S35 states the exact bound
   (`ceil((newIndex - 1) / 1e18)`) and S146 ("IRM migration rounding … can raise the debt slightly") is a
   `known: decisive` entry; the material case needs an operator-set high-rate IRM (S152 says 1 000 % is valid,
   but S99/S121 make operator choices trusted, and a fixed high rate is not a standard configuration). The
   residual argument, if you want to make it: S146 discloses a *slight* increase, while a valid 1 000 % IRM
   makes it ~$10.7 m on a $15 k loan; the fix is to round **down** (`Math.Rounding.Floor`) when restating debt
   on migration, as `toScaledRepayment` already does, which makes the round-trip exact.

3. **S29 escrow invariant** holds on every deposit/withdraw/seize/write-off path; the only break is the disclosed
   "pool shares sent to the pool" case (S24).
4. **S63 IndexYieldAdapter** is sound on the edge cases I tested: `MIN_SPACING >= 1` makes same-timestamp
   checkpoints impossible (no division by zero), `window = 0`/short windows return `(0,0)`, `isValidWindow` uses
   capacity as documented, and the binary search is bounded by `count`.
5. **S71/S72** monotonicity and boundary rounding both resolve in the protocol's favour (collateral floor, borrow
   ceil, liquidatable iff `C < B`), i.e. no exploitable inversion.

---

### 0.2 First-pass findings (all triaged above; kept for reference)

| ID | Severity | Finding | Checklist lines |
|----|----------|---------|-----------------|
| C-01 | Critical | Zero price is a *valid* oracle output and the consumer never rejects it → (a) debt priced 0 ⇒ health `max` ⇒ unlimited borrow; (b) collateral priced 0 ⇒ 1 wei repay seizes the whole position, then bad debt is socialised. PoC exists. | 13, 21, 45, 63, 188, 201, 341, 476 |
| H-01 | High | Collateral held by a borrowable pool is redeemable only from `_idleLiquidity`; a third party can borrow 100% of idle and lock every healthy collateral position with no time bound (and liquidators are paid in the same illiquid shares). PoC added. | 110, 198, 330, 533, 555, 572 |
| M-01 | Medium | Supply/Borrow caps are checked **only** on deposit/borrow AFTER hooks. Interest keeps growing `totalDebt`/`totalAssets`, so the cap is silently exceeded forever, and further deposits/borrows revert. PoC added. | 76, 149, 202, 264, 499 |
| M-02 | Medium | Deprecated IRM stickiness + IRMs can never be removed while they hold debt + every pool op calls every supported IRM's external `borrowRate` ⇒ a deprecated/reverting module either pins borrowers on an old rate or bricks the whole pool. | 64, 65, 93, 239, 462, 546 |
| M-03 | Medium | Four independent, unvalidated trusts (pool listing, evaluator factors, engine bonuses, oracle nodes). A missing/mismatched entry reverts health/liquidation paths; 1 wei of collateral credited on behalf of any account is enough to brick that account's borrow/withdraw/liquidation until the operator fixes config. Evaluator and engine may also use different oracles with no check. | 22, 171, 195, 205, 277, 417, 439 |
| M-04 | Medium/Low | No user slippage bounds on ERC-4626 `deposit/mint/withdraw/redeem`, `depositCollateral`/`withdrawCollateral`, or `redeem` against a bad-debt share-price drop. | 533, 573 |
| M-05 | Medium/Low | Oracle graph has no unit/denomination metadata; staleness/deviation **fallback** nodes are returned unchecked; future `updatedAt` bypasses staleness; `SequencerUptimeNode` underflows on a future `startedAt`; zero is treated inconsistently (deviation breaker calls it `ZeroPrice`, aggregator returns it as a price). | 41, 46, 45, 157, 490, 492, 475, 479 |
| L-01 | Low | No sweep/rescue anywhere; native token sent directly to a `Borrowable` pool is not in `_idleLiquidity`/`totalAssets` and is permanently stranded (only a must-be-repaid flash loan can move it). PoC added. | 10, 166, 200, 455, 464 |
| L-02 | Low | `NodeOracle.setNodeId` stores operator-supplied `assetDecimals` without checking `IERC20Metadata(pool.asset()).decimals()`, and `OracleConsumer` divides by it — a wrong value silently mis-prices by `10^n`. | 44, 86, 137, 479, 480 |
| L-03 | Low | `VaultSharePriceNode` uses live `convertToAssets`; `IndexYieldAdapter`/`FeedYieldAdapter` trust an on-chain index/feed. A manipulable vault (donation / spot-driven `totalAssets`) is a manipulable price/APR. | 161, 201, 474, 567 |
| L-04 | Low | `LendingCore._pools` never shrinks and `loanOf` loops it on every health check; `reqCols/reqBors` are unbounded user arrays with O(n²) duplicate scans; `MultiHookReceiver` receiver lists are unbounded. | 28, 104, 202, 300, 499 |
| L-05 | Low (centralisation) | Oracle, evaluator and liquidation engine can be swapped at any time with no timelock/grace; all loan health and liquidation values change instantly (checklist's "changing a critical contract address" case). | 22, 546, 561 |
| I-01 | Info | `LendingCore` uses `ReentrancyGuardTransient` ⇒ chain must support EIP-1153 (Cancun+); `evm_version = prague`. No capability check. | 41, 549 |
| I-02 | Info | Rounding can leave dust assets with `totalSupply() == 0`; the next deposit is priced with the dormant assets in the base (bounded to dust by the virtual amounts). | 457 |
| I-03 | Info | `fixedFee`/`splitFee` are floored, so Onlend loses ≤1 base unit per accrual; operator fee absorbs the remainder. | 526, 531 |
| I-04 | Info | Flash loans do not touch `_idleLiquidity`, so during `onFlashLoan` the pool's accounted liquidity exceeds its balance (documented; payout paths then revert on transfer). | 36, 80, 162 |
| I-05 | Info | `depositCollateral(..., onBehalfOf)` is permissionless and credits any account; dust positions can be gifted to inflate `loanOf` gas / trigger M-03. | 160 |

Handled well (checklist questions whose answer here is "defended"): see §4.

---

## 1. Composite attacks ("merge two issues into a bigger one")

### C-01 — Merge of *unset/zero value*, *oracle zero*, *missing minimum repayment* and *bad-debt socialisation*

Checklist rows involved: **21** (0 treated as unset), **63** (0 sentinel), **45** (oracle direction/sanity),
**13/L54** (liquidation minimum), **476** (manipulable price), **341**.

1. `AggregatorV3Node.process` accepts a **zero answer** and returns it as price `0`
   (`src/oracle/node-manager/lib/nodes/AggregatorV3Node.sol:23-40`).
   `VaultSharePriceNode` also returns `0` for a zero rate (`.../VaultSharePriceNode.sol:45-49`), and
   `ReducerNode` can compute `0` (MIN/MEAN/MUL) from a zero parent (`.../ReducerNode.sol:82-141`).
2. `NodeOracle.setNodeId` only calls `_nodeManager.process(nodeId)`; it does **not** reject `price == 0`
   (`src/oracle/NodeOracle.sol:127-131`).
3. `OracleConsumer._oracleValue` converts with no zero/sanity check
   (`src/oracle-consumer/abstract/OracleConsumer.sol:74-77`).
4. `FactorLoanEvaluator.getLoanHealth` sums `_oracleValue(...)`; if the **borrow** pool price is `0`,
   `effectiveBorrow == 0` and the function returns `type(uint256).max`
   (`src/loan/FactorLoanEvaluator.sol:239-259`).
5. `LendingCore.borrow` calls `_requireLoanHealthy` after the transfer, so the borrow passes and can drain
   all idle liquidity (`src/lending-core/LendingCore.sol:362-375`).
6. Conversely, if the **collateral** pool price is `0`, health is `0 < 1e18` ⇒ liquidatable
   (`FactorLoanEvaluator.sol:182-190`); `TargetHealthLiquidationEngine._checkEntitlement` values the seizure
   at `0` so `requiredValue == 0` (`.../TargetHealthLiquidationEngine.sol:494-512`); a **1 base-unit**
   repayment (`repayValue > 0`) satisfies it, and `_resolveSeizures` lets `type(uint256).max` take the whole
   position (`.../TargetHealthLiquidationEngine.sol:598-622`).
7. `LendingCore.liquidate` repays, seizes, then — because the loan now has no collateral — calls
   `writeOffDebt` on every remaining borrow (`src/lending-core/LendingCore.sol:438-454`), erasing the rest
   of the debt.

Net: one zero-price block (or one feed/round glitch) = attacker borrows the pool's entire idle liquidity
with no collateral, or takes a borrower's whole collateral for 1 wei and has the debt written off.
Both are proven in `test/poc/ZeroPricePoC.t.sol` (2/2 pass).

Root-cause fix: fail closed. Reject `price == 0` in `OracleConsumer._oracleValue` (and/or in
`NodeOracle.getPrice`), and reject non-positive values in `AggregatorV3Node`/`VaultSharePriceNode` unless
an explicit `ALLOW_ZERO` node is used.

---

### H-01 — Merge of *liquidity-dependent withdrawal* + *collateral is escrowed pool shares* + *no bad-debt exit protection*

Checklist rows: **198** (collateral-token liquidity lock), **110** (mint/redeem during low liquidity),
**330** (front-run withdrawal), **555/572** (accounting vs available balance).

`CollateralisableBorrowablePool` escrows ERC-4626 shares for every collateral position
(`src/pool/CollateralisableBorrowablePool.sol:152-180`) and pays a collateral withdrawal only by redeeming
those shares:

- `Borrowable.maxRedeem = min(balanceOf(owner), convertToShares(_idleLiquidity))`
  (`src/pool/abstract/Borrowable.sol:443-445`)
- `CollateralisableBorrowablePool._withdrawCollateral` checks `maxWithdraw`/`maxRedeem` (idle-bounded) before
  burning collateral (`.../CollateralisableBorrowablePool.sol:191-219`).

Consequences:

1. A borrower with **no debt** cannot withdraw collateral while the pool is fully lent. One third party can
   borrow all idle (paying only interest) and freeze every healthy collateral position indefinitely, with
   no queue, deadline or fallback. Reproduced by `test_collateralLockedByFullUtilisation`.
2. A liquidator is paid the same **escrowed shares**, not underlying
   (`.../CollateralisableBorrowablePool.sol:230-248`), so the "collateral" a liquidator wins is itself
   subject to `maxRedeem`. In a fully-lent pool the liquidation reward is illiquid, which suppresses
   liquidations precisely when the protocol needs them (bad debt grows). Note the docs claim seizures are
   not blocked by a lent-out pool — true for the *seizure*, false for the *value* the liquidator can realise.
3. First-exit advantage on bad debt: `_writeOffDebt` lowers `totalAssets` for everyone remaining
   (`src/pool/abstract/Borrowable.sol:513-524`); a depositor who redeems before the liquidation that
   triggers the write-off takes the pre-loss price and shifts the whole loss to later redeemers (documented
   for the disabled-socialisation case at `LendingCore.sol:267-272`; the same race exists with it enabled).

Suggested fix: reserve a liquidity buffer for collateral exits (or allow collateral exits in shares rather
than underlying), and/or pause redemptions while a loan with pending bad debt is liquidatable.

---

### M-01 — Merge of *cap on entry only* + *rounding-up accrual* + *permanent revert*

Checklist rows: **149** (cap enforced on entry, not on state transitions), **76** (rounding up cumulative
sums), **202/264** (OI/gas caps).

`CapsHookReceiver` validates `Supply`/`Borrow`/`Collateral` only from `POOL_DEPOSIT`, `POOL_MINT`,
`POOL_BORROW`, `POOL_DEPOSIT_COLLATERAL` AFTER hooks (`src/hooks/modules/abstract/CapsHookReceiver.sol:151-170`).
Interest is not a hook: `totalDebt()` = `debtToken.totalSupply()` and `totalAssets()` = idle + debt
(`Borrowable.sol:404-411`) grow with elapsed time. So a pool can sit above its own cap with no event, and
then:

- every further borrow reverts `CapExceeded` (the post-state is already over),
- the supply cap is likewise exceeded by the same interest, so deposits revert too,
- utilisation-driven rate models push the debt further up, so the state does not self-heal; only repayments
  bring it back (which may be nobody's incentive).

Reproduced by `test_borrowCapExceededByAccruedInterest` (cap set to exactly 15 000e6, one year of accrual
takes `totalDebt` above it, next borrow reverts).

---

### M-02 — Merge of *admin flag enforced only on assignment* + *state not reset on disconnect* + *external dependency*

Checklist rows: **462** (flag enforced only on assignment), **93** (disconnection state not reset), **64/65**
(interest state updated before params), **239** (unchecked arithmetic/lockup).

- `MultiInterestDebtToken._syncAccount` returns early when `!found || newIrmId == currentIrmId`
  (`src/pool/debt/MultiInterestDebtToken.sol:452-479`). An account on a **deprecated** IRM with no applicable
  active IRM stays on the deprecated bucket forever and keeps accruing at its (possibly stale) rate. The
  operator's `deprecateIrm` therefore does not migrate such borrowers.
- `removeIrm` requires `totalScaledDebt == 0` (`.../MultiInterestDebtToken.sol:230-243`), so an IRM with debt
  (even one whose borrower repays only via a path that syncs first) cannot be removed.
- `Borrowable._updateInterestRates` → `_updateBorrowRates` calls `IIRM.borrowRate`/`retentionRate` for **every
  supported IRM** (`.../MultiInterestDebtToken.sol:491-503`). A deprecated IRM whose external module later
  reverts (paused, upgraded, self-destructed-by-upgrade) makes every pool operation revert; it cannot be
  removed while it holds debt. Same for `_tryFindIrmForAccount` calling `isApplicable` on every active IRM
  (`.../MultiInterestDebtToken.sol:590-595`), e.g. a `TokenBalanceCondition` whose token reverts.

---

### M-03 — Merge of *missing liquidation dependency* + *unvalidated oracle decimals* + *permissionless position creation*

Checklist rows: **195**, **171**, **205/277** (invalid market/token association), **22** (contract address
change), **417/439** (oracle inconsistency), **160** (permissionless quota).

- `FactorLoanEvaluator._getPoolFactorsStorage` reverts `PoolUnknown` for any pool without factors
  (`src/loan/FactorLoanEvaluator.sol:280-283`).
- `TargetHealthLiquidationEngine._getCollateralBonusStorage` reverts `PoolUnknown`
  (`.../TargetHealthLiquidationEngine.sol:460-463`).
- `NodeOracle.getPrice` reverts `NoNodeIdForPool` (`src/oracle/NodeOracle.sol:85-90`).
- `LendingCore.loanOf` includes every non-zero position on every **listed** pool
  (`src/lending-core/LendingCore.sol:530-552`), and pools can never be delisted
  (`.../LendingCore.sol:591-600`).
- `depositCollateral` is permissionless and credits any `onBehalfOf`
  (`.../LendingCore.sol:307-329`).

So if a listed pool lacks an evaluator factor / oracle node / engine bonus (deployment-order mistake, or a
role holder missing the follow-up call), **anyone can gift 1 wei of that pool's asset to any account**, after
which that account's `loanOf` reverts inside `getLoanHealth` → its `borrow`/`withdrawCollateral` and its
`liquidate` all revert until the operator repairs config (and the griefer can re-gift after each repair).
The same architecture means the evaluator and the liquidation engine may point at **different oracles**, so
the health that decides liquidatability and the bonus/entitlement that decides seizure value can disagree.
Nothing on-chain enforces agreement (the engine's own NatSpec says so at
`.../TargetHealthLiquidationEngine.sol:45-64`).

---

### M-05/L-02/L-03 — Merge of *oracle fallback equivalence* + *unit mismatch* + *spot source*

Checklist rows: **46** (heartbeat mismatch when deriving pairs), **475/477/479** (fallback must be
semantically equivalent, same denomination/decimals), **490/492** (future timestamp), **157** (time-skewed
sanity), **161/201/474/567** (spot price as oracle).

- `StalenessCircuitBreakerNode.process` returns `parentNodeOutputs[1]` **without checking its staleness or
  denomination** (`src/oracle/node-manager/lib/nodes/StalenessCircuitBreakerNode.sol:20-38`).
- `PriceDeviationCircuitBreakerNode.process` does the same for its 3rd parent
  (`.../PriceDeviationCircuitBreakerNode.sol:27-47`), while it *does* reject a zero primary (`ZeroPrice`) —
  an internal inconsistency with `AggregatorV3Node`, which returns zero as a price.
- `NodeOutput.Data` has no unit/numeraire field (`src/oracle/node-manager/lib/NodeOutput.sol`), so
  `ReducerNode.MEAN/MUL/DIV` will happily mix a USD feed with an ETH-denominated feed or invert a pair with
  no warning; the only guard is operator diligence.
- `AggregatorV3Node` passes a **future `updatedAt`** through (`AggregatorV3Node.sol:23-24`), which then
  passes `block.timestamp - tolerance <= timestamp` in the staleness breaker (i.e. future = fresh forever).
- `SequencerUptimeNode` computes `block.timestamp - startedAt` (`.../SequencerUptimeNode.sol:51`); a future
  `startedAt` is an arithmetic underflow ⇒ the price read reverts (temporary DoS), exactly checklist row 490.
- `VaultSharePriceNode` prices shares from live `convertToAssets` (`.../VaultSharePriceNode.sol:38-50`), and
  `IndexYieldAdapter` reports the APR of an on-chain index (`src/onlend-managed/yield/IndexYieldAdapter.sol`).
  A donation-manipulable vault (or a vault whose `totalAssets` follows a spot price) therefore becomes a
  manipulable collateral price / borrow-rate input. The contracts document this as operator responsibility.

---

## 2. Detailed new PoCs added

`test/poc/ChecklistMatchesPoC.t.sol` (all pass):

1. `test_collateralLockedByFullUtilisation` — healthy, debt-free borrower's collateral cannot be withdrawn
   (even 1 unit) after a third party borrows all idle; only a repayment restores the exit.
2. `test_borrowCapExceededByAccruedInterest` — a `NominalCapsHookReceiver` Borrow cap of 15 000e6 is
   exceeded by one year of accrual with no hook fired; the next borrow reverts.
3. `test_donatedUnderlyingIsPermanentlyStranded` — direct USDC transfer to the pool changes
   `balanceOf(pool)` but not `totalAssets`/`idleLiquidity`; after all shares are redeemed the donation
   remains in the pool with `totalSupply() == 0` and no way to withdraw it.

The pre-existing `test/poc/ZeroPricePoC.t.sol` proves C-01 (and was re-run: 2/2 pass).

---

## 3. Update on the pre-existing Aderyn report

`report.md` is a generic Aderyn run, not a manual audit:

- **H-1 "Arbitrary `from` passed to `transferFrom`"** — false positive. It flags the standard ERC-20
  `super.transferFrom(from, to, amount)` override (`Borrowable.sol:382-394`), which is the required ERC-20
  behaviour and spends the caller's allowance.
- **H-2 "State change after external call"** — not exploitable as written. `claimFeeShares` is not
  `nonReentrant`, but its only external calls are to the trusted hook receiver and the debt token; a
  reentrant claim during `_accrueInterest` reads the pre-zero `_stored*` values and the outer frame then
  reads zero and reverts with `ZeroAmount`, i.e. a self-revert, not a double claim
  (`Borrowable.sol:196-224`). The `CollateralisablePool` instance is an initializer ordering note only.

---

## 4. Checklist → code matrix

Legend: **MATCH** = finding above; **Handled** = code already defends; **N/A** = mechanism absent;
**Low/Info** = observation in §0.

### 4.1 First table (lines 5–179)

| Checklist | Heuristic (short) | Verdict / where |
|---|---|---|
| 5 | `msg.value` vs `amount` in mint | **N/A** — no payable/minting of shares with ETH |
| 6 | Clone front-run / deploy before token | **Handled** — `CloneFactory.clone` namespaces the salt by caller (`FactoryLib.callerSalt`) and initialises atomically (`src/factories/abstract/CloneFactory.sol:36-49`); `LendingAppFactory._clone` double-namespaces so no cross-user collision (`.../FactoryRegistry.sol:100-103`); prediction matches (`.../FactoryRegistry.sol:84-92`). Note: anyone can still deploy *their own* app with the same definition — by design. |
| 7 | Swap direction / directional mask | **N/A** — no swap |
| 8 | `rebalance` callable by anyone | **N/A** — no rebalance; privileged setters are role-gated (see 47/48) |
| 9 | Deadline in DEX calls | **N/A** — no DEX; the only deadline is `Authorisable.setAuthorisationWithSig` (`src/authorisation/abstract/Authorisable.sol:77-90`), enforced |
| 10 | `receive`/stuck ETH sweep | **L-01** — no `receive`/`fallback`/payable anywhere; ERC-20s sent directly are stranded (`Borrowable.sol:26-29`, no sweep) |
| 11 | 1:1 peg sanity `Profit > 0` | **N/A** — no peg maintenance; `CollateralisablePool` is true 1:1 (see 460) |
| 12 | Vesting `stepsClaimed` per ID | **N/A** — no vesting |
| 13 | Buying amount ≥ minimum | **C-01** (liquidation minimum repayment is effectively 1 wei at zero price) |
| 14 | Discount rounds to zero | **N/A** — no discount |
| 15 | Token whitelist / delist | **N/A** — no token whitelist; pools are per-asset and permanent (`addPool` one-way, deprecation only). Operator can deprecate a pool (`setDeprecatePool`) which is the equivalent risk control. |
| 16 | `token → owner` mapping direction | **N/A** — `_accountIrmId[account]`, `_isAuthorised[authoriser][authorised]`, `_pools` are all keyed the right way and read consistently |
| 17 | Penalty fee fetched at unlist time | **Handled** — Onlend fees are cached per rate epoch and applied only from the next update, never retroactively (`Borrowable.sol:588-600, 652-661`) |
| 18–19 | Vesting listing/reallocation | **N/A** |
| 20 | `maxSellPercent` based on unlocked | **N/A** |
| 21 | `0` treated as "unset" | **C-01** at the oracle; elsewhere `CapConfig.isAdded` correctly separates "zero limit" from "unset" (`CapsHookReceiver.sol:292-298`), and `PoolStatus.NONE` is used for unlisted (`LendingCore.sol:469-479`) — good |
| 22 | Changing contract addresses strands state | **L-05 / M-03** — oracle (`OracleConsumer.updateOracle`), node manager (`NodeOracle.setNodeManager`), evaluator/engine (`LendingCore.setLoanEvaluator/setLiquidationEngine`) are swappable at will; loans are re-priced instantly and there is no migration/grace window |
| 23 | Front-run claim to break transfer | **N/A** — no vesting; repayments are permissionless and always improve health (`LendingCore.sol:377-388`) |
| 24 | Time interval division → 0 | **Handled** — `calcBorrowIndex` floors the per-second rate (`InterestMath.sol:41-51`); a sub-`SECONDS_IN_YEAR` rate simply accrues 0, no division by zero; ramp denominators validated `start > end` (`TargetHealthLiquidationEngine.sol:423-433`) |
| 25–26 | Vesting unlisting accounting | **N/A** |
| 28 | Single vs multi array index consistency | **Handled** — `LoanPositionLib.truncate` clamps and shortens in place (`src/lib/LoanPositionLib.sol:18-32`), so `loanOf` never iterates uninitialised slots |
| 29 | NFT transfer resets deposit data | **Handled/N/A** — collateral tokens are non-transferable (`CollateralToken.sol:70-83`); pool share yield is in the share price, no per-holder timestamps |
| 30 | Packing/unpacking sizes | **Handled** — only `IndexYieldAdapter` packs (`uint48`+`uint128`), unpack matches (`.../IndexYieldAdapter.sol:216-231`); `AdaptiveCurveBorrowRate` packs `uint144/uint64/uint48` with `SafeCast` |
| 31 | `amountInRaw <= maxAmountsIn` with fees | **N/A** — no vault AMM |
| 32 | Fee `a / (1e18 / b)` rounding | **N/A** — fees are `mulDiv(bps, 1e4)` (`InterestMath.calcFees`), no reciprocal |
| 33 | Fee recipients able to withdraw | **Handled** — fee shares are claimable by anyone and minted to fixed recipients (`Borrowable.sol:196-224`) |
| 34 | Transfer-to-self push/pop | **N/A** — no hook push/pop |
| 35 | Fee cap / overflow | **Handled** — `FeeConstants.MAX_FEE_BPS` 10 000 (`OnlendFeeRegistry.sol:211-214`), `calcFees` caps retention (`InterestMath.sol:121-134`), rate caps 1000% (`CappedIRM.sol`) |
| 36 | Flow starts but never finalises | **I-04** (flash-loan callback leaves idle overstated; no state machine that can stick) |
| 37 | PnL uses user size, not full | **N/A** — no perp/PnL |
| 38 | Fee subtracted twice on mint | **Handled** — fees are computed against `totalAssets() - operatorFee - onlendFee` and pre-fee supply (`Borrowable.sol:685-702`) |
| 39 | Shared counters across flows | **Handled** — fee-share buckets are separate per recipient; deposits/withdrawals have no shared counter |
| 40 | Gas estimate covers hops | **N/A** — no order execution |
| 41 | Sequencer / chain feature checks | **I-01 / M-05** — `SequencerUptimeNode` is opt-in (so no avalanche-style forced check, good), but LendingCore hard-requires EIP-1153 and `evm_version = prague` with no capability check |
| 42 | Full-loss share reset | **Handled/acknowledged** — write-off collapses the price; new supply is capped at `MAX_DEPOSIT_SHARES` and the docs bound repeat offs (`Borrowable.sol:501-524`, `ShareMath.sol:14-22`) |
| 43 | GMX `indexToken` not a contract | **N/A** — no GMX |
| 44 | Decimals normalised | **Handled** for pool tokens (`BasePool._validateTokenDecimals`, `Borrowable._initializeBorrowable`). **L-02** for the oracle's `assetDecimals` |
| 45 | Oracle direction/inversion | **M-05** — graph has no unit metadata; `DIV_DECIMAL` can invert silently (`ReducerNode.sol:143-154`) |
| 46 | Pair derived from multiple feeds / heartbeat mismatch | **M-05** — staleness fallbacks returned unchecked (`StalenessCircuitBreakerNode.sol:34-36`) |
| 47 | Reallocation/reward abuse by public executor | **N/A** — no Li.Fi-style executor; `NodeManager.registerNode` is permissionless but content-addressed and not enumerated |
| 48 | `grantRole`/`renounceRole` via external executor | **Handled** — roles are OZ `AccessControl` and no external executor can call them |
| 49 | AA cross-chain address assumption | **N/A** |
| 50 | Flashloan close position | **N/A** — no positions/perp |
| 51 | "More than one position must exist" | **N/A** |
| 52 | Debt ratio after reducing position | **Handled** — health re-checked after `borrow` and `withdrawCollateral` (`LendingCore.sol:333-375`), and `loanOf` includes pending interest |
| 54 | Deep undercollateralisation makes liquidation impossible | **Handled** — partial liquidations exist (`TargetHealthLiquidationEngine`) and collateral-less loans can be partially repaid then socialised |
| 55 | 1 wei top-up bypasses liquidation | **Handled** — collateral top-ups are real value; `liquidate` re-checks at execution (`LendingCore.sol:407-416`) |
| 56 | Reward claim after liquidation | **N/A** — no reward claim; bad debt is socialised (`LendingCore.sol:438-454`) |
| 58 | Vault inflation attack | **Handled** — virtual assets/shares 1e6, donations not counted, zero-share deposits rejected (`ShareMath.sol:29-37`, `Borrowable.sol:550-557`) |
| 59–62 | Staking rewards backdating/frequency/startTime | **N/A** — no staking/reward stream |
| 63 | `0` sentinel for tick limits | **C-01** (zero price is a *valid* price) |
| 64 | `updateState()` before config change | **Handled** — `_accrueInterest()` runs before every rate/fee refresh (`Borrowable.sol:536-600`); the debt token requires fresh indexes before rate writes (`MultiInterestDebtToken.sol:609-613`) |
| 65 | `lastUpdateTimestamp` on first borrow | **Handled** — `_accrueInterest` sets `_lastUpdateTs` every call, independent of debt (`MultiInterestDebtToken.sol:482-489`) |
| 66 | All state updated after interactions | **Handled** — `_idleLiquidity` adjusted around transfers; rates refreshed last |
| 67 | Only own collateral used in liquidation | **Handled** — liquidation funds come from the liquidator (`Borrowable._repay` caller), never from shared idle |
| 68 | Earmarked debt repaid first | **N/A** |
| 69 | Back-and-forth conversion rounding | **Handled/Info** — scaled-debt conversions round up both ways, so the borrower never gains (`InterestMath.sol:53-79`) |
| 70 | `address(this)` inflation of bad debt | **Handled** — the pool never reads `balanceOf(this)` for accounting (`_idleLiquidity` tracked) |
| 71 | Pre-funded obligations double counted | **Handled** — `totalAssets = idle + debt`, both tracked, no external pre-funding |
| 72 | `badDebtRatio` computed post-transfer | **N/A** |
| 73 | Collateral unlock symmetry | **Handled** — withdraw derives shares at execution price; no stored price |
| 74 | Unbounded subtraction → underflow | **Handled** — `_transferOut` guarded by `maxRedeem`/loan-idle checks; unchecked subtractions are all provably bounded (`startHealth - endHealth`, `totalAssets - fees`) |
| 75 | Pre-emptive escape before loss redistribution | **H-01** (first-exit advantage on bad-debt socialisation) |
| 76 | Rounding-up cumulative sums | **M-01** (accrual crosses caps); index rounding itself is bounded |
| 77 | Reorg/ID reuse | **N/A** — no user-supplied IDs |
| 78 | Precision loss in liquidation conversion | **Handled** — `_oracleValue` rounds up for collateral, down for repayment, and entitlement rounds up (`TargetHealthLiquidationEngine.sol:480-512`) |
| 79 | Cooldown blocks liquidation | **N/A** |
| 80 | Two-step withdrawal integration | **N/A** |
| 81 | Balance-diff vs trusted `amountOut` | **N/A** — no swap; pool accounting avoids raw balances |
| 82–83 | Liquidation eligibility on stale collateral | **Handled** — `loanOf` reads live `collateralOf`/`debtOf` including pending interest |
| 84 | Early loop exit in collateral retrieval | **N/A** |
| 85 | Untracked assets invested | **Handled** — investments are the borrows themselves, bounded by `_idleLiquidity`; donations are not investable (`Borrowable._borrow`) |
| 86 | Decimals in comparison | **L-02** (oracle decimals); pool comparisons are same-asset |
| 87 | Pause/unpause asymmetry for liquidation | **Handled** — pause is per-action bitmap, so repay can stay enabled while borrow/liquidate are paused (`PauseHookReceiver.sol:94-97`) |
| 88 | Fee based on manipulable value | **N/A** — fees are on accrued interest, not swap/collateral value |
| 89 | `.sub()` underflow DoS | **Handled** — no `SafeMath.sub`; Solidity checked arithmetic, all differences bounded |
| 90 | Per-share reward not normalised | **N/A** |
| 91 | Overwriting unclaimed rewards | **N/A** |
| 92 | Sign of debt vs credit | **N/A** |
| 93 | Shared state not reset on disconnect | **M-02** (IRM deprecation/removal leaves accounts pinned) |
| 94 | Per-share updated when previous is 0 | **N/A** |
| 95–99 | Credit/debt sign algebra | **N/A** |
| 100 | Fees distributed == received | **Handled** — fee shares are minted only against `accrued` that is already in `totalAssets`; no separate reward budget |
| 101 | Staking duration ignored | **N/A** |
| 103 | Fee-share limit validated before subtracting old | **N/A** — `updateCap` simply stores the new limit (`CapsHookReceiver.sol:120-127`) |
| 104 | Array out-of-bounds on growing arrays | **L-04** — user arrays are unbounded but caller-paid; `truncate` clamps |
| 105 | Fee > deposit underflow | **Handled** — fees are on interest, not deposits |
| 106 | Checks before/after state | **Handled** — e.g. `_checkCloseOut`/`_checkTargetHealth`/`_checkDust` after resolution, `_accrueInterest` before conversions |
| 107 | Fixed-size array partially populated | **Handled** — `loanOf` truncates to the populated count (`LoanPositionLib.truncate`) |
| 108 | Swap uses correct asset/price | **N/A** |
| 109 | Multi-hop slippage | **N/A** |
| 110 | Temporary liquidity drop changes mint/redeem | **H-01** — collateral exit is idle-dependent; `totalAssets` is not spot-manipulable in-block |
| 111 | Historical data uses current timestamp | **N/A** |
| 112–117 | Uniswap v4 `sqrtPriceLimitX96` slippage | **N/A** — no v4 integration |
| 118 | Global fee/revenue config initialised | **Handled** — fee config read at pool init and refreshed each rate update (`Borrowable.sol:136-158, 652-661`) |
| 119 | Mixed order types | **N/A** |
| 120–132 | GMX PnL/funding/callbacks/OI | **N/A** — no GMX |
| 133–136 | UUPS upgrade safety | **N/A** — non-upgradeable EIP-1167 clones; `_disableInitializers()` in every implementation constructor (checked across `src/`). `_authorizeUpgrade` does not exist |
| 137 | Decimals differ liquidity vs reward | **N/A** |
| 138 | `.32`/`.64` uint DoS | **Handled** — `SafeCast` on every narrowing (`IndexYieldAdapter`, `AdaptiveCurveBorrowRate`); `uint8` IRM priority is capped at 64 (`MAX_SUPPORTED_IRMS`) so the loop cannot overflow |
| 140–146 | External library linking | **Handled** — every library function is `internal`, so libraries are inlined and there are no link references (verified by grep) |
| 147 | Interest cannot be repaid | **Handled** — `balanceOf` includes accrued interest and full repayment clears exactly (`InterestMath.toScaledRepayment`); debt is non-transferable (`DebtToken`) |
| 148 | Arbitrary external call in custodian | **N/A/Handled** — pools only call their configured `asset`; `ExternalNode`/`ExternalBorrowRate` call operator-registered addresses via STATICCALL; the flash-loan callback is a callback, not an arbitrary call |
| 149 | Cap on entry but not on transitions | **M-01** |
| 150 | Snapshot params vs live globals | **M-05/L-05** — live oracle/evaluator read at execution |
| 151 | Irreversible emergency mode | **N/A** — pause is reversible and per-action |
| 152–154 | Randomness | **N/A** |
| 155 | Incomplete state migration | **L-05** (address swaps) |
| 156 | Withdraw-and-redeposit allowance | **N/A** — no internal redeposit |
| 157 | Time-skewed oracle annualisation | **M-05** — yield adapter annualises a stored index; price feeds are not annualised |
| 158 | Zero-amount transfer DoS | **Handled** — `ZeroAmount`/`ZeroFlashLoanAmount`/`InvalidCollateralArgs` guard every transfer; liquidate skips zero amounts |
| 159 | Partial penalty application | **N/A** |
| 160 | Permissionless quota exhaustion | **I-05/M-03** — anyone can `depositCollateral` for anyone |
| 161 | Spot-priced shares | **L-03** (`VaultSharePriceNode`); `Borrowable` itself is not spot-priced |
| 162 | Reentrancy price desync | **Handled** — `LendingCore` `nonReentrant`; pool tracks liquidity before/after transfers; hooks trusted |
| 163 | Diamond storage context | **Handled** — `NodeDefinition` fixed slot is read by `NodeManager` itself (library is internal) |
| 164 | Ownership accept permissions | **N/A** — no Ownable2Step |
| 165 | Inconsistent tree traversal | **N/A** |
| 166 | Funds trapped / missing settlement | **L-01** |
| 167 | Min reward validated before fees | **N/A** |
| 168 | `try/catch` swallowing | **Handled** — no `try/catch` in `src/`; external reverts bubble |
| 169 | Update validated against original state | **N/A** |
| 170 | Shares priced after deposit | **Handled** — OZ computes preview shares before `_deposit`; the override only checks zero (`Borrowable.sol:548-557`) |
| 171 | Config out-of-range silently clamped | **M-03/L-02** — no clamping (good), but `assetDecimals` and `borrowFactor` upper bound are unchecked |
| 172 | Emergency withdraw loses rewards | **N/A** |
| 173 | Rounding to zero shares | **Handled** — zero-share deposits revert (`Borrowable._deposit`) |
| 174 | Vote decay blocked | **N/A** |
| 175 | `claimFees` sweeps unrelated balance | **Handled** — `claimFeeShares` mints exact stored shares, never reads `balanceOf` |
| 176 | External contract provenance | **Low (in M-03)** — ERC-165 only; external modules/nodes can be upgraded behind the protocol |
| 177 | Inverse vs direct discount | **N/A** |
| 178 | State-dependent pricing split | **Handled** — rates apply forward from each update; same-block splits accrue 0 |
| 179 | Approval race | **N/A/Info** — standard ERC-20 `approve` only; the protocol never relies on a mutable allowance it controls |

### 4.2 Second table (lines 188–359, the perp/order-book / GMX corpus)

| Checklist | Verdict |
|---|---|
| 188–191 | **N/A** — no order types, matching, partial fills |
| 192 | **N/A** — no ETH/WETH unwrap path |
| 193 | **N/A** — no decrease orders |
| 194 | **N/A** — no PnL |
| 195 | **M-03** — missing evaluator/engine/oracle dependency reverts liquidation |
| 196–197 | **N/A** — oracle reads are per-transaction; no `updatedAtBlock` order gate |
| 198 | **H-01** |
| 199 | **N/A** — no execution fee/keeper |
| 200 | **L-01** — no asset retrieval function |
| 201 | **L-03/M-05** |
| 202 | **L-04** — unbounded pool list and user arrays (caller-paid) |
| 203 | **Handled** — no strict-equality balance checks |
| 204–206 | **Partial/M-03** — token-market association is validated (ERC-165 + decimals) but the oracle's asset decimals are not |
| 207–213 | **N/A** — no orders/perp positions |
| 214–217 | **Handled** — no division by zero in liquidation (`getLoanHealth` returns `max` when no borrows; ramp validated) |
| 218–220 | **N/A** — no market pairs |
| 221–225 | **N/A** — no order store / refunds |
| 226–227 | **N/A** — no OI / price impact |
| 228–230 | **Handled** — fee base and mutation ordering verified (`Borrowable._feeShares`) |
| 231 | **N/A** — no stop/take-profit |
| 232–233 | **N/A** — no multi-hop swaps |
| 234–244 | **N/A** — no funding fees |
| 239 | **M-02** — external IRM can lock the pool |
| 245–249 | **N/A** |
| 250–254 | **N/A** |
| 255–266 | **M-01** (caps/OI), **N/A** for keepers/gas vamp |
| 267–269 | **Handled** — no zero-size price division |
| 270–277 | **N/A** (decrease orders) / **M-03** (uninitialised market arrays analog) |
| 278–282 | **L-01** + access control is complete for the functions that exist |
| 283–286 | **Handled** — non-zero amounts, listed-pool check, decimals validated |
| 287–289 | **N/A** — no referral |
| 290–291 | **N/A** — all operations are immediate; no keeper queue to cancel |
| 292–297 | **N/A** — no catch/revert decoding; `medianMax > medianMin` analog is the validated bonus ramp |
| 298–299 | **N/A** — no identical long/short tokens |
| 300–301 | **L-04** |
| 302–306 | **N/A** — no OI/funding |
| 307–309 | **N/A/Info** — `claimFeeShares` reverts when there is nothing to claim (no funds at risk) |
| 310–315 | **Info** — blacklist tokens only block blacklisted actors (the liquidator supplies funds, not the violator); revert data from operator-registered externals is unbounded |
| 316–319 | **N/A** |
| 320–323 | **Handled** — fees are shares, not assets in `totalAssets`; index is 18dp regardless of token decimals |
| 324–326 | **Handled/strong** — `loanOf` prices debt with pending interest, so liquidation eligibility is never stale |
| 327 | **Handled** — no unrealised-profit collateral |
| 328 | **Handled** — no `block.number`; time-based accrual |
| 329 | **N/A** — no positive price impact |
| 330 | **H-01** — front-running withdrawals/bad-debt realisation |
| 331 | **N/A** |
| 332–333 | **Handled** — checks run on the projected post-state |
| 334–345 | **N/A** — no PnL/funding/fee structs/price impact |
| 340 | **Handled** — fees cached per accrual, cannot change inside an operation |
| 346 | **Handled** — no user-controlled arbitrary call from a custodian |
| 347 | **N/A** |
| 348 | **Info** — external node return data decoded only (gas griefing requires operator-registered external) |
| 349–357 | **N/A** — no keepers/order lifecycle |
| 358 | **Handled** — one conversion path for deposits and withdrawals |
| 359 | **N/A** — no CLOB |

### 4.3 Third table (lines 360–596, prior-finding corpus)

| Checklist | Verdict |
|---|---|
| 360 | **Handled** — no user-supplied IDs used for critical validation |
| 361–362 | **N/A/L-04** — no order matching; user arrays are caller-paid |
| 363–383 | **N/A** — Permit2 is not used anywhere |
| 384 | **Handled** — CREATE2 salt is caller-namespaced (see 6) |
| 385–390 | **N/A** — no TWAMM |
| 391 | **Handled/by design** — collateral token is the source of truth, not the diamond balance |
| 392–397 | **N/A** — no cross-chain/OFT |
| 398–416 | **N/A** — no external swaps/aggregators |
| 417–439 | **M-03/M-05** — evaluator and engine oracles can diverge; graph has no unit checks |
| 440–452 | **N/A** — no surplus/extractable invariant |
| 453 | **N/A** — the pool acting on its own escrowed shares is the intended design, not a wrong context |
| 454 | **Handled/by design** — permissionless deployment is the product (each deployer owns their app); roles inside each clone are set at init |
| 455 | **L-01** |
| 456 | **Handled** — EIP-712 domain binds chainId + contract + nonce + deadline (`Authorisable`) |
| 457 | **I-02** — dust with zero supply is possible and bounded to dust by the virtual amounts |
| 458–463 | **N/A** — no cross-chain/AA/legacy state machine |
| 462 | **M-02** — IRM status enforced only at assignment |
| 464 | **L-01** — dormant assets excluded from `totalAssets` |
| 465 | **N/A** |
| 466 | **Handled** — `SafeCast` used for all narrowing; IRM priority bounded |
| 467–469 | **N/A** — no ERC-5115, no hardcoded addresses (verified) |
| 470–473 | **N/A** — no Aave/SuperToken |
| 474 | **L-03** |
| 475–479 | **M-05/L-02** |
| 480–483 | **L-02** + `_validateTokenDecimals` for pool tokens |
| 484–486 | **Handled** — no approvals; `SafeERC20` pulls exact amounts |
| 487–489 | **Handled** — `mulDiv` before any scaling; down-scaling only for >18dp feeds |
| 490–492 | **M-05** (`SequencerUptimeNode` future `startedAt`) |
| 493–495 | **Handled** — `initializer` + `_disableInitializers()` + atomic factory init |
| 496 | **Handled** — one-time pool initialisation is atomic inside `cloneDeterministic` |
| 497 | **N/A** |
| 498 | **N/A** — roles are complete for the functions that exist |
| 499–501 | **L-04** — pools/`loanOf`, `MultiHookReceiver` lists, user arrays |
| 502–506 | **N/A** |
| 507–513 | **N/A** |
| 514–517 | **Handled** — collateral non-transferable; share yield accrues into the price, no per-holder reward state |
| 518–521 | **Handled** — accrual before conversion; fee claim does not change `totalSupply` |
| 522–525 | **N/A** — no streaming |
| 526–532 | **Handled/Info** — fees are on accrued interest; floors lose dust to the protocol/user (I-03) |
| 533–534 | **M-04** |
| 535 | **Handled** — engine validates projected health including the bonus effect |
| 536–537 | **Handled** — no zero-value external calls; `repay(0)` reverts |
| 538–541 | **N/A** — no partial redemption |
| 542–545 | **Partial/L-04** — `NodeManager` growth is content-addressed and not enumerated; pool growth is operator-gated |
| 546–548 | **L-05** — oracle/evaluator swaps change all health instantly; fee changes apply forward (safe) |
| 549–551 | **I-01** — EIP-1153/Prague requirement |
| 552–554 | **N/A** |
| 555–557 | **H-01** — available balance (idle) vs accounted collateral |
| 558–560 | **Handled** — the economic mechanism uses the call's input, not `balanceOf` |
| 561–566 | **L-05** |
| 567–569 | **L-03** |
| 570–572 | **H-01** |
| 573–575 | **M-04** |
| 576–584 | **N/A** — no minimum debt/leverage |
| 585–587 | **N/A** |
| 588–590 | **N/A** |
| 591–593 | **Handled/strong** — `claimFeeShares` leaves `totalSupply` unchanged, so claiming fees cannot dilute recent depositors |
| 594–596 | **N/A** — no try/catch shutdown path |

---

## 5. What the code already does well (so these are not re-reported)

- Zero-amount deposits/withdrawals/borrows/flash loans/collateral ops all revert, so no zero-transfer DoS
  and no inflation-by-zero-share (checklist 158, 173).
- Virtual assets/shares (1e6) make the classic ERC-4626 donation/inflation attack unprofitable; donations are
  not counted at all (`ShareMath`, `Borrowable`).
- `LendingCore` is fully `nonReentrant`; pools adjust `_idleLiquidity` before/after each transfer.
- Fee shares are computed against the pre-fee asset base and counted in supply before being claimed, so
  neither fee dilutes the other and claiming does not change `totalSupply` (checklist 38, 100, 591).
- Interest is accrued before every conversion / rate update / fee booking (checklist 64–66, 228–230).
- Full-repayment of scaled debt clears exactly to zero, and interest is included in `balanceOf`, so interest
  cannot be avoided by repaying principal only (checklist 147).
- Debt and collateral tokens are non-transferable; the debt token re-syncs the IRM on every debt change.
- `LendingCore.loanOf` truncates arrays, so no uninitialised-slot iteration (checklist 28, 107).
- Liquidation seizes the position (escrowed shares / protected underlying) rather than idle liquidity, so a
  fully-lent pool still allows the *seizure* itself (checklist 13, 54, 67).
- All implementations call `_disableInitializers()`; clone factories initialise atomically and namespace
  CREATE2 salts by caller (checklist 6, 133–136, 384, 493–496).
- EIP-712 authorisation is bound to chain, contract, nonce and deadline; replay is not possible (checklist 456).
- No `receive`/`fallback`, so ETH cannot be stranded (checklist 10, partly).
- All libraries are `internal` (no link references), so the Telcoin bricking class is absent (checklist 140–146).
- Caps correctly distinguish "zero limit" from "unset" via `isAdded` (checklist 21).
