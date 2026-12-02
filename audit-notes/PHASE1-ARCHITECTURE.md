# Phase 1 — Architecture and Code Understanding

Scope: every file under `src/` (11,242 lines of Solidity across 70 contracts/libraries). This note records
what the system does, how value and state move, who may call what, and which assumptions the implementation
relies on. It deliberately does **not** classify anything as a vulnerability. The last section is a queue of
assumptions to challenge in Phase 2.

Pre-existing artifacts in the workspace, noted so they are not mistaken for this analysis:

- `report.md` — an Aderyn static-analysis report (generic H/L findings, not a manual audit).
- `test/poc/PoCBase.t.sol`, `PoC.t.sol`, `ZeroPricePoC.t.sol` — a prior PoC scaffold plus two zero-oracle-price
  demonstrations.
- `.audit-*` directories — prior audit bundles, not authored by this session.

---

## 1. What the protocol is

Onlend is infrastructure for deploying isolated on-chain lending apps. Each app is a set of EIP-1167 clones of
fixed implementations, wired together by an operator:

- A **LendingCore** is the only user entry point. It holds the list of pools, routes collateral/borrow/repay/
  liquidate calls, and checks loan health.
- **Pools** hold assets. Three pool flavours exist:
  - `BorrowablePool` — ERC-4626 supply + borrow, no collateral positions.
  - `CollateralisablePool` — protected 1:1 collateral, no borrowing, no interest.
  - `CollateralisableBorrowablePool` — ERC-4626 supply + borrow **and** collateral positions, where collateral
    is escrowed pool shares.
- **Debt tokens** are non-transferable ERC-20s whose balances are scaled debt. `MultiInterestDebtToken` assigns
  each account to one of several IRMs and accrues each IRM's debt through its own borrow index.
- **IRMs** (`ComposedIRM`) compose a borrow-rate module, a retention-rate module and an applicability condition.
- A **loan evaluator** decides healthy vs liquidatable. `FactorLoanEvaluator` applies per-pool collateral and
  borrow factors; `NoCollateralLoanEvaluator` declares every loan healthy.
- A **liquidation engine** computes which borrows to repay and which collateral to seize. Three exist:
  `TargetHealthLiquidationEngine` (partial), `FullLiquidationEngine` (whole loan), `DisabledLiquidationEngine`.
- An **oracle** (`NodeOracle` + `NodeManager`) maps pools to composable price-node graphs.
- **Hooks** run before/after user actions: pause, whitelist, aggregate caps.
- **Authorisable** lets an account delegate borrow/withdraw rights to another account, including via EIP-712.
- **Factories** deploy deterministic clones; `LendingAppFactory` batches module deployment and
  `FactoryRegistry` allow-lists clone factories.
- **Onlend-managed** contracts are singleton contracts deployed by Onlend: the fee registry and yield adapters.

Deployment/chain constraints: Solidity `0.8.34`, `via_ir`, `evm_version = "prague"`. LendingCore uses
`ReentrancyGuardTransient`, so the target chain must support EIP-1153 (Cancun or later).

---

## 2. Deployment topology

```
LendingAppFactory (owner = Onlend)
  |-- FactoryRegistry allow-list of CloneFactories
  |-- deploy(ModuleConfig[]) -> each CloneFactory.clone(salt, data)
        |
        +--> LendingCoreFactory          -> LendingCore clone
        +--> FactorLoanEvaluatorFactory  -> FactorLoanEvaluator clone
        +--> TargetHealth...Factory      -> TargetHealthLiquidationEngine clone
        +--> ComposedIRMFactory          -> ComposedIRM clone
        +--> MultiInterestDebtTokenFactory -> MultiInterestDebtToken clone
        +--> BorrowableCollateralTokenFactory / ProtectedCollateralTokenFactory
        +--> BorrowablePoolFactory / CollateralisablePoolFactory / CollateralisableBorrowablePoolFactory
        +--> NodeOracleFactory / NodeManagerFactory
        +--> MultiHookReceiverFactory / Pause / Whitelist / Caps hook factories
```

Key wiring:

- Every pool is initialized with a fixed `lendingCore` address (`BasePool._lendingCore`). There is no setter.
  Only that address can call the pool's collateral/borrow/repay/write-off entry points.
- Every borrowable pool is initialized with a fixed debt token, and that debt token is initialized with the
  pool as its only `pool` caller. This is a two-way binding.
- Every collateralisable pool is initialized with a fixed collateral token; that token's `pool` is the pool.
- Pool share tokens and debt/collateral tokens use matching decimals: debt token decimals are checked against
  the asset, collateral token decimals against the asset; ERC-4626 share decimals are the asset's decimals.
- The pool factories hard-code the fee registry they were deployed with; a pool deployed through them cannot
  choose a different registry.
- `LendingCore` lists pools by `IPool` ERC-165 support. There is no way to remove a listed pool, only deprecate it.
- The `FactorLoanEvaluator`, `TargetHealthLiquidationEngine`, `NodeOracle`, caps hooks and pool operators are
  wired by role holders after deployment. Nothing on-chain enforces that these configurations agree.

### Actors and roles

| Actor | Trust / capability |
|---|---|
| Onlend | Deploys shared implementations/factories/fee registry/yield adapters; owns `LendingAppFactory`; holds `FEE_CONFIG_ROLE` on `OnlendFeeRegistry`. |
| Lending app operator | Holds admin roles across its clones: pool listing, evaluator/engine/oracle/factor/bonus/rate/hook/cap/whitelist/pause roles, fee recipients, IRM configuration, pool deprecation. Fully trusted for its app. |
| Lender / depositor | Supplies underlying to borrowable pools; receives ERC-4626 shares; can redeem subject to idle liquidity. |
| Borrower | Deposits collateral and borrows through LendingCore; can authorise another account. |
| Liquidator | Anyone; repays debt and seizes collateral on an unhealthy loan. |
| Hook caller | Address holding `HOOK_CALLER_ROLE` on `MultiHookReceiver`; allowed to dispatch arbitrary hook payloads. |
| Node registrant | Anyone; `NodeManager.registerNode` is permissionless. Operator chooses which node IDs to consume. |
| Token | Trusted ERC-20; no fee-on-transfer or rebasing support (stated in `Borrowable`). |

---

## 3. Contract inventory

| Area | Contract | Responsibility | LOC |
|---|---|---|---|
| Entry | `LendingCore` | pool listing, routing, health checks, liquidation orchestration, delegation | 618 |
| Pools | `BasePool` | `IPool` ABI, LendingCore gate, hooks, flash-loan override | 273 |
| | `FlashLendable` | fee-free ERC-3156 flash loans | 147 |
| | `Borrowable` | ERC-4626 supply, debt accounting, interest/fee shares, idle liquidity | 711 |
| | `Collateralisable` | collateral token dependency and total/position reads | 65 |
| | `BorrowablePool` | borrowable only | 89 |
| | `CollateralisablePool` | protected collateral only | 155 |
| | `CollateralisableBorrowablePool` | both; collateral = escrowed pool shares | 272 |
| Debt | `DebtToken` | non-transferable debt ERC-20, pool-only mutation | 116 |
| | `MultiInterestDebtToken` | per-IRM scaled debt, indexes, assignment, rates | 614 |
| Collateral | `CollateralToken` | non-transferable collateral ERC-20, pool-only mint/burn | 90 |
| | `BorrowableCollateralToken` | balance = pool shares; `collateralBalanceOf` converts to assets | 54 |
| | `ProtectedCollateralToken` | balance = asset amount, 1:1 | 50 |
| IRM | `CappedIRM` | caps borrow at 1000%, retention at 100% | 75 |
| | `ComposedIRM` | module dispatch, parameter validation, applicability | 378 |
| | `AdaptiveCurveBorrowRate` | stateful adaptive curve module | 261 |
| | borrow-rate libraries | fixed, linear, piecewise, double-piecewise, power, yield-tracking, external | 43–120 |
| | retention-rate libraries | fixed, external | 42–? |
| | condition libraries | always, token-balance, external | 46–70 |
| | `WhitelistCondition` | external condition backed by a whitelist | 70 |
| Loan | `FactorLoanEvaluator` | oracle-valued, factor-weighted health | 292 |
| | `NoCollateralLoanEvaluator` | always healthy | 61 |
| Liquidation | `TargetHealthLiquidationEngine` | partial liquidation with bonus ramp, target health, close-out, dust | 668 |
| | `FullLiquidationEngine` | whole-loan close-out | 145 |
| | `DisabledLiquidationEngine` | always reverts | 55 |
| Oracle | `NodeOracle` | pool -> nodeId + assetDecimals | 142 |
| | `NodeManager` | permissionless node registry and recursive processor | 213 |
| | nodes | constant, aggregatorV3, staleness, deviation, reducer, vault share, sequencer, external | 53–155 |
| Oracle consumer | `OracleConsumer` | oracle config and `_oracleValue` | 78 |
| Hooks | `Hookable` | receiver/bitmap config and `_fireHook` | 118 |
| | `MultiHookReceiver` | fan-out dispatcher | 145 |
| | `PauseHookReceiver` | per-source action bitmaps | 136 |
| | `WhitelistHookReceiver` | position-taker whitelist | 107 |
| | `CapsHookReceiver` | abstract aggregate caps | 217 |
| | `NominalCapsHookReceiver`, `UsdCapsHookReceiver` | underlying / USD caps | 47 / 70 |
| Auth | `Authorisable` | direct + EIP-712 delegated authorisation | 122 |
| | `Whitelistable` | shared whitelist storage | 74 |
| Managed | `OnlendFeeRegistry` | default/per-pool Onlend fees, recipient | 215 |
| | `IndexYieldAdapter` | checkpointed index APR | 232 |
| | `FeedYieldAdapter` | AggregatorV3 APR feed | 89 |
| Factories | `LendingAppFactory`, `FactoryRegistry`, `CloneFactory`, `FactoryLib` | clone deployment | 40 / 110 / 49 / ? |
| | 20 specific clone factories | decode initializer payloads | 38–93 |
| Libs | `ShareMath`, `InterestMath`, `MathUtils`, `ExpLib`, `LoanPositionLib`, `UtilsLib`, `OrderedAddressArray` | pure math and array helpers | 44–153 |

`src/oracle/**` is MIT; the rest is BUSL-1.1. `ExpLib` is adapted from Morpho.

---

## 4. Core asset and state flows

### 4.1 Supply (lender)

`Borrowable.deposit(assets, receiver)` / `mint(shares, receiver)`:
1. Fire `POOL_DEPOSIT` / `POOL_MINT` BEFORE hook.
2. `_accrueInterest()` — debt token updates every IRM borrow index to `block.timestamp`, returns
   `(accrued, retained)`, and the pool books operator/Onlend fee shares.
3. ERC-4626 computes shares/assets against `totalSupply()` and `totalAssets()` (idle + current total debt,
   including pending interest).
4. `_deposit` checks nonzero, pulls assets (`_transferIn` also adds to `_idleLiquidity`), mints shares.
5. `_updateInterestRates()` — debt token recomputes borrow/retention rates from `_idleLiquidity` and total
   debt, and the pool refreshes its Onlend fee config from the registry.
6. Fire AFTER hook.

Withdraw/redeem mirror this; `_transferOut` subtracts from `_idleLiquidity` before transferring, and
`maxRedeem` caps redemption shares by `convertToShares(_idleLiquidity)`. Debt is not repaid by withdrawals.

### 4.2 Collateral deposit

`LendingCore.depositCollateral(pool, assets, shares, onBehalfOf)`:
1. Fire `LC_DEPOSIT_COLLATERAL` BEFORE hook.
2. Require pool listed **and active** (deprecated pools cannot take new collateral).
3. `pool.depositCollateral(msg.sender, assets, shares, onBehalfOf)`.
   - `CollateralisableBorrowablePool`: exactly one of assets/shares nonzero; accrue; derive the other; check
     `maxDeposit`/`maxMint`; `_deposit(caller, address(this), ...)` mints escrowed pool shares to the pool and
     pulls underlying from `caller`; `collateralToken.mint(onBehalfOf, shares)`.
   - `CollateralisablePool`: assets > 0, shares == 0; pull underlying from caller; `collateralToken.mint(receiver, assets)`.
4. Emit; fire AFTER hook. **No health check** (depositing collateral only improves a monotonic loan).

### 4.3 Borrow

`LendingCore.borrow(pool, amount, onBehalfOf, receiver)`:
1. Require caller == `onBehalfOf` or authorised.
2. Fire `LC_BORROW` BEFORE.
3. Require pool listed and active.
4. `pool.borrow(onBehalfOf, amount, receiver)`:
   - `Borrowable._borrow`: nonzero; `amount <= _idleLiquidity`; accrue; `debtToken.mint(onBehalfOf, amount)`
     (which assigns an IRM and scales); `_transferOut(receiver, amount)` (idle -= amount); update rates.
   - Fire `POOL_BORROW` hooks around it.
5. `_requireLoanHealthy(onBehalfOf)` on the loan after the borrow.
6. Emit; fire AFTER.

### 4.4 Repay

`LendingCore.repay(pool, amount, onBehalfOf)`:
1. Fire `LC_REPAY` BEFORE. No delegation needed.
2. Require pool listed (deprecated allowed).
3. `pool.repay(msg.sender, amount, onBehalfOf)`: accrue; read `debt = debtToken.balanceOf(onBehalfOf)`; if zero
   revert `NoDebt`; `repayment = min(amount, debt)`; pull `repayment` from `caller` (the user, directly);
   `debtToken.burn(onBehalfOf, repayment)`; update rates.
4. Emit; fire AFTER.

### 4.5 Withdraw collateral

`LendingCore.withdrawCollateral(pool, assets, shares, onBehalfOf, receiver)`:
1. Require caller authorised by `onBehalfOf`.
2. Fire BEFORE.
3. Require pool listed (deprecated allowed).
4. `pool.withdrawCollateral(onBehalfOf, assets, shares, receiver)`:
   - `CollateralisableBorrowablePool`: exactly one nonzero; accrue; derive; check `maxWithdraw`/`maxRedeem`
     (both bounded by idle liquidity); burn the user's collateral tokens; `_withdraw(address(this), receiver,
     address(this), assets, shares)` burns escrowed pool shares and transfers underlying.
   - `CollateralisablePool`: burn collateral tokens, transfer underlying.
5. `_requireLoanHealthy(onBehalfOf)` after the withdrawal.
6. Emit; fire AFTER.

### 4.6 Interest accrual and rates

Debt token:
- `_lastUpdateTs` is the timestamp of the last accrual.
- For each supported IRM: `newIndex = calcBorrowIndex(storedIndex, borrowRate, now - lastUpdateTs)`;
  `accrued = toActualDebt(totalScaled, newIndex) - toActualDebt(totalScaled, oldIndex)`;
  `retained = accrued * retentionRate`; store new index.
- Set `_lastUpdateTs = now`.

Pool:
- `Borrowable._accrueInterest` calls the debt token and converts `(accrued, retained)` into operator and
  Onlend fee **shares**:
  - `calcFees`: `fixedFee = accrued * fixedFeeBps / 1e4`; `cappedRetained = min(retained, accrued - fixedFee)`;
    `splitFee = cappedRetained * splitFeeBps / 1e4`; operator gets `cappedRetained - splitFee`, Onlend gets
    `fixedFee + splitFee`.
  - Fee shares are priced against `_storedSupply()` and `totalAssets() - operatorFee - onlendFee`, so the fees
    do not price against themselves. The shares are stored, counted in `totalSupply`, but not minted until
    `claimFeeShares`.
- `_updateInterestRates` calls `debtToken.updateBorrowRates(idle)`, which asks each IRM for its borrow and
  retention rate using `(idle, totalDebt, irmDebt)`, then refreshes the pool's fee config from the registry.

### 4.7 Liquidation

`LendingCore.liquidate(violator, reqCols, reqBors)`:
1. Fire `LC_LIQUIDATE` BEFORE.
2. Build `loan = loanOf(violator)` across every listed pool (zero positions omitted).
3. `(liquidatable, health) = loanEvaluator.isLoanLiquidatable(loan)`; revert if not.
4. `(cols, bors) = liquidationEngine.liquidate(loan, health, reqCols, reqBors, loanEvaluator)`.
5. For each borrow, `pool.repay(msg.sender, amount, violator)`; replace amount with the pool's actual repayment;
   emit.
6. For each collateral, `pool.seizeCollateral(violator, amount, msg.sender)`; replace amount/shares with what
   the pool applied; emit.
7. If bad-debt socialisation is enabled and `loanOf(violator).collaterals.length == 0`, call
   `pool.writeOffDebt(violator)` on every remaining borrow and emit.
8. Emit `Liquidated`; fire AFTER.

Ordering matters: **repays happen before seizures**, so interest accrued during repayment raises the share
price before collateral shares are priced for seizure. Seizures move escrowed pool shares (borrowable pool) or
underlying (protected pool), never draw on idle liquidity for the borrowable pool.

### 4.8 Oracle read

`FactorLoanEvaluator` / `TargetHealthLiquidationEngine` / `UsdCapsHookReceiver` call
`OracleConsumer._oracleValue(pool, amount, rounding)`:
`amount * price / 10 ** assetDecimals`, where `NodeOracle.getPrice(pool)` returns `(price, assetDecimals)`.
`price` is the value of one whole underlying unit scaled to 18 decimals. The consumer performs no zero,
staleness, or deviation check itself; that is delegated entirely to the configured node graph.

`NodeManager.process(nodeId)` recursively processes parents and dispatches by node type:
- `CONSTANT` — fixed price, `block.timestamp`.
- `AGGREGATOR_V3` — `latestRoundData`; zero answer is a zero price; zero `updatedAt` reverts; negative answer
  reverts; scales to 18 decimals.
- `STALENESS_CIRCUIT_BREAKER` — primary or optional fallback if `block.timestamp - tolerance > timestamp`.
- `PRICE_DEVIATION_CIRCUIT_BREAKER` — primary if within tolerance of comparison, else optional fallback, else revert.
- `REDUCER` — recent/min/max/mean/median/mul/div.
- `VAULT_SHARE_PRICE` — `parentPrice * convertToAssets(10**vaultDecimals) / 10**assetDecimals`.
- `SEQUENCER_UPTIME` — rejects while down and during grace period.
- `EXTERNAL` — STATICCALL to an `IExternalNode`, output typed as EXTERNAL.

### 4.9 Hooks

`Hookable` stores a receiver, a BEFORE bitmap and an AFTER bitmap. Action identifiers are bit positions
(`ActionLib`). `_fireHook` returns silently if no receiver or the bit is clear, otherwise calls
`receiver.onHook(address(this), phase, action, data)`.

`LendingCore` fires LC_* actions around user operations. Pools fire POOL_* actions around their own operations.
`MultiHookReceiver` dispatches to a configured list per `(phase, action)`, but only callers with
`HOOK_CALLER_ROLE` may call it. Pause checks only BEFORE; caps checks only AFTER; whitelist checks only BEFORE.

---

## 5. Contract-by-contract detail

### 5.1 `LendingCore`

State:

| Variable | Meaning |
|---|---|
| `_loanEvaluator` | `ILoanEvaluator` used for healthy/liquidatable checks. |
| `_liquidationEngine` | `ILiquidationEngine` used to size liquidations. |
| `_socialiseBadDebt` | If true, a liquidation that leaves no collateral writes off remaining debt. |
| `_pools` | `EnumerableMap.AddressToUintMap`: listed pool -> `PoolStatus` (ACTIVE/DEPRECATED); never removed. |

Roles: `POOL_LISTING_ROLE`, `LOAN_UPDATER_ROLE`, `LIQUIDATION_UPDATER_ROLE`, `BAD_DEBT_CONFIG_ROLE`,
`METADATA_CONFIG_ROLE`, plus `DEFAULT_ADMIN_ROLE`. `Authorisable` adds no role.

| Function | Access | Behaviour |
|---|---|---|
| `constructor` | deploy | `_disableInitializers()`. |
| `initialize(...)` | clone, once | initializes AccessControl, EIP-712 domain `("LendingCore","1")`, hooks, evaluator, engine, bad-debt flag, metadata, roles (zero addresses skipped), initial pools. |
| `setLoanEvaluator` | `LOAN_UPDATER_ROLE` | ERC-165 check for `ILoanEvaluator`, then set. |
| `setLiquidationEngine` | `LIQUIDATION_UPDATER_ROLE` | ERC-165 check for `ILiquidationEngine`, then set. |
| `setSocialiseBadDebt` | `BAD_DEBT_CONFIG_ROLE` | Reverts if unchanged; toggles. |
| `setMetadata` | `METADATA_CONFIG_ROLE` | Emits a JSON string only; no storage. |
| `addPool` | `POOL_LISTING_ROLE` | ERC-165 `IPool` check; reverts if present; stores ACTIVE; emits. |
| `setDeprecatePool` | `POOL_LISTING_ROLE` | Reverts if unlisted/unchanged; sets ACTIVE/DEPRECATED. |
| `depositCollateral` | anyone, `nonReentrant` | Hook, require active, pool call, emit, hook. No health check. |
| `withdrawCollateral` | self or authorised, `nonReentrant` | Hook, require listed, pool call, health check, emit, hook. |
| `borrow` | self or authorised, `nonReentrant` | Hook, require active, pool call, health check, emit, hook. |
| `repay` | anyone, `nonReentrant` | Hook, require listed, pool call, emit, hook. |
| `liquidate` | anyone, `nonReentrant` | See 4.7. |
| `poolStatus`, `isPoolAdded`, `pools` | view | listing queries. |
| `loanEvaluator`, `liquidationEngine`, `socialiseBadDebt` | view | config queries. |
| `loanOf` | view | iterates every listed pool; `collateralOf` and `debtOf`; omits zero positions. |
| `contractName`, `contractVersion`, `supportsInterface` | pure/view | metadata/ERC-165. |

Internal helpers: `_setLoanEvaluator`, `_setLiquidationEngine`, `_setSocialiseBadDebt`, `_setMetadata`,
`_addPool`, `_requirePoolListed`, `_requirePoolActive`, `_requireLoanHealthy`.

Key assumptions:
- The evaluator is **monotonic**: adding collateral / repaying debt never lowers health. That is why
  `depositCollateral` and `repay` skip health checks.
- Pools are honest and bounded in number: every loan read calls `collateralOf` and `debtOf` on every listed
  pool, for every health check, liquidation and withdrawal.
- A listed pool is never removed; deprecation only blocks new deposits/borrows.
- `loanOf` includes deprecated pools, so positions there still count.
- The evaluator and engine are trusted and are expected to agree on pricing and health semantics; the core does
  not enforce it.

### 5.2 `BasePool`

State: `_lendingCore` (immutable after init). Inherits `FlashLendable` (flash enable flag) and `Hookable`
(receiver + bitmaps).

- `onlyLendingCore` gates `depositCollateral`, `withdrawCollateral`, `seizeCollateral`, `borrow`, `repay`,
  `writeOffDebt`.
- Each external entry point fires BEFORE with the **requested** amounts and AFTER with the **resolved** amounts.
- `flashLoan` overrides `FlashLendable.flashLoan`, firing `POOL_FLASH_LOAN` before/after.
- `asset`, `totalAssets` are abstract; `totalCollateral`, `totalDebt`, `collateralOf`, `debtOf` default to zero.
- Internal `_depositCollateral`, `_withdrawCollateral`, `_seizeCollateral`, `_borrow`, `_repay`,
  `_writeOffDebt` all default to `revert FunctionNotAvailable()`; capabilities override.
- `_validateTokenDecimals(token, expected)` compares `IERC20Metadata(token).decimals()`.
- `supportsInterface` advertises `IPool` and `IVersioned`.

### 5.3 `FlashLendable`

State: `_flashLoansEnabled`. Role: `FLASH_LOAN_CONFIG_ROLE`.

- `setFlashLoansEnabled` role-gated, reverts on unchanged.
- `flashFee(token)` returns 0 for the pool's token, reverts otherwise.
- `maxFlashLoan(token)` returns the pool's whole balance if enabled and the correct token, else 0.
- `flashLoan(receiver, token, amount, data)`: checks enabled/token/nonzero/max; transfers amount to receiver;
  calls `receiver.onFlashLoan(msg.sender, token, amount, 0, data)`; requires the ERC-3156 magic return; pulls
  the same amount back with `safeTransferFrom`; emits. No fee, no reentrancy guard, and the loan does not touch
  `_idleLiquidity` (so during the callback idle overstates the pool's balance by the loan amount).

### 5.4 `Borrowable`

State:

| Variable | Meaning |
|---|---|
| `_debtToken` | debt token bound to this pool. |
| `_feeRegistry` | Onlend fee registry; trusted. |
| `_operatorFeeRecipient` | recipient of operator fee shares. |
| `_fixedFeeBps`, `_splitFeeBps` | cached Onlend fee config for the current rate epoch. |
| `_idleLiquidity` | accounted underlying not lent; not read from `balanceOf`. |
| `_storedOperatorFeeShares`, `_storedOnlendFeeShares` | accrued, unminted fee shares. |

Roles: `OPERATOR_FEE_CONFIG_ROLE`.

| Function | Access | Behaviour |
|---|---|---|
| `_initializeBorrowable` | initializer | validates debt token, decimals, fee registry; inits ERC-20/4626; sets recipient; reads fee config. |
| `syncInterestRate` | anyone | accrue then update rates. |
| `syncAccount(account)` | anyone | hook, accrue, debt-token `syncAccount`, update rates, hook. |
| `claimFeeShares` | anyone | hook, accrue, read stored fee shares, zero them, mint to current recipients, emit, hook. Reverts if both zero. |
| `setOperatorFeeRecipient` | role | rejects zero. |
| `debtToken`, `feeRegistry`, `operatorFeeRecipient`, `onlendFeeConfig`, `idleLiquidity` | view | config. |
| `totalOperatorFeeShares`, `totalOnlendFeeShares` | view | stored + pending fee shares. |
| `depositInterestRate` | view | annual interest minus fees over `totalAssets + VIRTUAL_ASSETS`. |
| `deposit`, `mint`, `withdraw`, `redeem` | anyone | hooks, accrue, ERC-4626 operation, update rates, hooks. |
| `transfer`, `transferFrom` | anyone | hooks around share transfer. |
| `asset`, `totalAssets`, `totalDebt`, `debtOf`, `totalSupply` | view | current accounting including pending interest. |
| `maxDeposit`, `maxMint` | view | cap at `ShareMath.MAX_DEPOSIT_SHARES`. |
| `maxRedeem` | view | min(owner balance, shares worth `_idleLiquidity`). |
| `_borrow` | internal, LendingCore path | nonzero; `amount <= idle`; accrue; mint debt; transfer out; update rates. |
| `_repay` | internal | nonzero; accrue; `NoDebt` if debt zero; `min(amount,debt)`; pull from caller; burn; update rates. |
| `_writeOffDebt` | internal | accrue; burn full debt with no transfer; update rates. |
| `_accrueInterest`, `_feeShares`, `_pendingFeeShares`, `_storedSupply` | internal | fee-share accounting. |
| `_deposit`, `_withdraw` | internal | reject zero assets or zero shares. |
| `_transferIn`, `_transferOut` | internal | adjusts `_idleLiquidity` around the token transfer. |
| `_convertToShares`, `_convertToAssets` | internal | use `ShareMath` virtual amounts. |

Fee-share math:
- `totalSupply = ERC20.totalSupply + stored fee shares + pending fee shares`.
- `_storedSupply = ERC20.totalSupply + stored fee shares` (excludes pending).
- `_feeShares(accrued, retained)`: compute fees; `assets = totalAssets() - operatorFee - onlendFee`;
  `supply = _storedSupply()`; if `sharesFit(operatorFee+onlendFee, supply, assets)` then mint-equivalent
  shares at that base, else zero.
- Claiming does not change `totalSupply`; it only moves stored shares into balances.

### 5.5 `Collateralisable` / pool flavours

`Collateralisable` stores `_collateralToken`; `_initializeCollateralisable` validates ERC-165 and decimals;
`totalCollateral`/`collateralOf` delegate to the collateral token.

`BorrowablePool`: no collateral. `CollateralisableBorrowablePool`: full supply+borrow and collateral. Its
collateral accounting:

- `_depositCollateral`: exactly one of assets/shares nonzero; accrue; derive; check max; `_deposit` from caller
  to `address(this)` (mints escrow shares); mint equal collateral shares to receiver; update rates.
- `_withdrawCollateral`: exactly one nonzero; accrue; derive; check `maxWithdraw`/`maxRedeem` of the pool
  itself; burn caller's collateral; `_withdraw` escrow shares to receiver; update rates.
- `_seizeCollateral`: assets nonzero; accrue; `shares = previewWithdraw(assets)` (ceil); burn violator's
  collateral; transfer escrow shares to receiver; update rates. It deliberately does not redeem, so it does not
  need idle liquidity.
- `totalCollateral = convertToAssets(collateralToken.totalSupply())`; `collateralOf = convertToAssets(balance)`.
- `_borrow`, `_repay`, `_writeOffDebt` disambiguate to `Borrowable`.

`CollateralisablePool`: protected collateral, no shares, no interest, no borrowing. `asset()` stored; `totalAssets
= totalCollateral()`; deposit requires assets > 0 and shares == 0, pulls underlying and mints 1:1; withdraw burns
and transfers; seize = withdraw.

### 5.6 Debt layer

`DebtToken`: stores `_pool` and `_decimals`; `onlyPool` gates `accrueInterest`, `syncAccount`, `updateBorrowRates`,
`mint`, `burn`. `transfer`, `transferFrom`, `approve` always revert. `supportsInterface` advertises IDebtToken,
IERC20, IVersioned, IERC165.

`MultiInterestDebtToken` state:

| Variable | Meaning |
|---|---|
| `_lastUpdateTs` | timestamp of last index update. |
| `_activeIrmIds` | ordered active IRMs, lowest index = highest priority. |
| `_supportedIrmIds` | all active + deprecated IRMs; accounting iterates this. |
| `_irmData[irm]` | status, storedBorrowIndex (18dp), borrowRate, retentionRate, totalScaledDebt. |
| `_accountIrmId[account]` | assigned IRM, zero if no debt. |

Roles: `IRM_UPDATER_ROLE`. Limits: 32 active, 64 supported.

| Function | Access | Behaviour |
|---|---|---|
| `initialize` | once | inits ERC-20/decimals/pool; roles; adds initial IRMs by priority; sets `_lastUpdateTs`. |
| `addIrm`, `deprecateIrm`, `undeprecateIrm`, `removeIrm`, `setIrmPriorities` | role | manage sets; remove requires zero debt; priorities must be a permutation of active set. |
| `lastUpdateTs`, `getActiveIrmIds`, `getDeprecatedIrmIds`, `getSupportedIrmIds`, `getIrmData`, `accountIrmId`, `isIrmSupported`, `findIrmForAccount` | view | queries. |
| `pendingInterest` | view | sums each supported IRM's accrual from `_lastUpdateTs` to now; returns 0 if already same block. |
| `annualInterest` | view | sums `updatedTotalDebt * borrowRate`, retained by rate. |
| `balanceOf` | view | `ceil(scaled * updatedIndex / 1e18)`; 0 if no scaled balance. |
| `scaledBalanceOf` | view | raw ERC-20 balance. |
| `totalSupply` | view | sum of `ceil(totalScaled * updatedIndex / 1e18)`. |
| `updatedBorrowIndex`, `updatedTotalDebt` | view | current values; require supported IRM. |
| `contractName`, `contractVersion`, `supportsInterface` | pure/view | metadata. |
| `_accrueInterest` | internal via pool | loops supported IRMs, updates indexes/accruals, sets `_lastUpdateTs`. |
| `_updateBorrowRates(idle)` | internal via pool | requires indexes fresh; totalDebt = totalSupply; loops supported IRMs, calls `IIRM.borrowRate`/`retentionRate`, stores. |
| `_mintDebt` | internal via pool | requires indexes fresh; assigns IRM if first debt; scaled = ceil(amount*1e18/index); mint scaled; `_syncAccount`. |
| `_burnDebt` | internal via pool | requires indexes fresh; requires supported assigned IRM; scaled = floor(amount*1e18/index); burn; unassign if zero else `_syncAccount`. |
| `_syncAccount` | internal via pool | requires indexes fresh; no-op if no debt; find highest-priority active applicable IRM; if different, restate debt at new stored index, burn/mint scaled between buckets, update assignment. |
| `_mintScaledDebt`, `_burnScaledDebt`, `_updateIrmBorrowIndex`, `_updateIrmBorrowRate`, `_tryFindIrmForAccount`, `_pendingIrmInterest`, `_requireIrmSupported`, `_requireBorrowIndexesUpdated` | internal | accounting helpers. |

Accounting notes:
- The ERC-20 `balanceOf` is scaled, not actual debt; `Transfer` events carry scaled amounts.
- Mint rounds up scaled debt; repayment rounds down scaled repayment so a full actual-balance repayment clears
  exactly.
- `_syncAccount` moves `debt = ceil(scaled*oldStoredIndex/1e18)` into `newScaled = ceil(debt*1e18/newStoredIndex)`.
- `totalScaledDebt` per IRM moves by exactly the scaled amount minted/burned/moved, so it equals the sum of
  account scaled balances.
- `_updateBorrowRates` requires `_lastUpdateTs == block.timestamp`; every pool rate update is preceded by
  `_accrueInterest` in the same call.

### 5.7 IRM layer

`CappedIRM`:
- `borrowRate` and `previewBorrowRate` cap at `IRMConstants.MAX_BORROW_RATE = 10e18` (1000%).
- `retentionRate` caps at `MAX_RETENTION_RATE = 1e18` (100%).
- `_borrowRate`, `_previewBorrowRate`, `_retentionRate` are implementation hooks.

`ComposedIRM`:
- State: `_borrowRateCaller`; current module type + encoded params for borrow rate, retention rate, condition.
- Roles: `BORROW_RATE_UPDATER_ROLE`, `RETENTION_RATE_UPDATER_ROLE`, `CONDITION_UPDATER_ROLE`.
- `initialize` sets modules and roles.
- `setBorrowRate` / `setRetentionRate` / `setCondition` validate params for the type, store, emit.
- `isApplicable(account)` dispatches to always/token-balance/external condition.
- `borrowRate` is `onlyBorrowRateCaller` (set to the debt token at init); external modules may update state.
- `previewBorrowRate`, `retentionRate` are view; external previews are staticcalls.
- Module validation:
  - Fixed: 32-byte rate <= 10e18 / <=1e18.
  - Linear: base+slope <= 10e18.
  - Piecewise: 0 < optimal < 1e18; base+slope1+slope2 <= 10e18.
  - Double piecewise: 0 < u1 < u2 < 1e18; base+slope1+slope2+slope3 <= 10e18.
  - Power: exponent in (1,10]; base+slope <= 10e18.
  - Yield tracking: 288-byte Params; aprMin<=aprMax; 0<optimal<1e18; max(spread-adjusted aprMax, fallback)+slope <=
    10e18; adapter supports IYieldAdapter and `isValidWindow(window)`.
  - External: params >= 96 bytes; module supports `IBorrowRateModule`/`IRetentionRateModule`/`IConditionModule`;
    module's `isValid` returns true.

Borrow rate libraries:
- Fixed: returns encoded rate.
- Linear: `base + utilisation * slope / 1e18`.
- Piecewise: two slopes around `optimalUtilisation`.
- Double piecewise: three slopes around two points.
- Power: `base + slope * utilisation^exponent / 1e18` (fixed-point exponentiation by squaring).
- Yield tracking: target = bounded tracked APR - spread (floored at 0), or fallback if adapter has no/stale APR;
  flat up to optimal, then linear to full utilisation.
- External: delegate to `IBorrowRateModule.borrowRate` (stateful) or `previewBorrowRate` (view).

Retention libraries: fixed or external delegate.

Condition libraries: always true; token balance (`balanceOf(account) >= minimum`, with a staticcall shape check at
validation); external delegate.

`AdaptiveCurveBorrowRate`: stateful external module.
- State: `_borrowRateCaller`, `_lastUpdate` (targetRate uint144, utilisation uint64, timestamp uint48).
- `borrowRate` is only caller; computes utilisation, adapts the target rate from the last recorded utilisation over
  elapsed time using `ExpLib.wExp`, clamps to `[targetRateMin, targetRateMax]`, applies the curve, records the new
  target/utilisation/timestamp if there is debt or a prior record.
- `previewBorrowRate` computes the same without recording.
- `isValid` bounds: optimal in (0,1e18), targetRateMin >= 0.1%, min <= initial <= max, multiplier in
  [1.01,100], adjustment speed in [2/year,1000/year] per second, max rate * multiplier <= 1000%.

### 5.8 Loan evaluators

`FactorLoanEvaluator`:
- State: `_minHealthFactor` (18dp, >= 1e18), `_factors[pool] = {uint16 collateralFactor, uint32 borrowFactor,
  bool isAdded}`.
- Role: `FACTOR_CONFIG_ROLE`; oracle role from `OracleConsumer`.
- `initialize`: sets oracle and min health, adds pool configs.
- `updateMinHealthFactor`, `addPool`, `updateCollateralFactor`, `updateBorrowFactor`: role-gated; collateral factor
  <= 1e4, borrow factor >= 1e4; adding is one-shot per pool.
- `getLoanHealth`:
  - collateral: sum over positions of `_oracleValue(pool, amount, Floor) * collateralFactor / 1e4` (floor);
  - borrows: sum over positions of `_oracleValue(pool, amount, Ceil) * borrowFactor / 1e4` (ceil);
  - if no effective borrow, return `type(uint256).max`;
  - else `effectiveCollateral * 1e18 / effectiveBorrow` (floor).
- `isLoanHealthy`: `health >= _minHealthFactor`.
- `isLoanLiquidatable`: `health < 1e18`.
- Any pool not configured reverts `PoolUnknown` during valuation.
- `NoCollateralLoanEvaluator`: every loan healthy, health max, never liquidatable.

### 5.9 Liquidation engines

`TargetHealthLiquidationEngine`:
- State: target health (>=1e18), bonus ramp start/end (`start > end`, `start <= 1e18`), min leftover value,
  close-out threshold (`threshold > minLeftover`), per-pool `CollateralBonus {minBonus, maxBonus, isAdded}`.
- Role: `LIQUIDATION_CONFIG_ROLE`; oracle role from `OracleConsumer`.
- `liquidate` is `view` (staticcall from LendingCore):
  1. `_resolveSeizures`: reject duplicate pools; a requested amount is exact unless `type(uint256).max` means the
     whole position; amounts above the loan's position revert; positions the loan does not hold resolve to zero
     for max, revert for non-zero. Returns one entry per request plus the remaining loan collateral.
  2. `_resolveRepayments`: reject duplicates; each requested amount is capped at the loan's borrow; positions not
     held resolve to zero; at least one nonzero repayment required. Returns one entry per request plus remaining
     borrows.
  3. `_checkEntitlement`: for each nonzero seizure, `required += ceil(oracleValue(col, Ceil) * 1e4 / (1e4 + bonus))`;
     `repayValue = totalValue(bors, Floor)`; require `repayValue >= required`.
  4. If all borrows are repaid: `_checkCloseOut(repayValue)` — value must be <= close-out threshold. No target or
     dust check.
  5. Else: `_checkTargetHealth(loanAfter)` — health after must be <= target. If collateral remains, `_checkDust`
     — both remaining collateral value and remaining borrow value must be >= minLeftover (valued floor).
- `_bonus(pool, health)`: min bonus at/above ramp start, max at/below ramp end, linear interpolation between,
  floor; reverts if pool not configured.
- `getCollateralBonus`, `targetHealthFactor`, `bonusRamp`, `minLeftoverValue`, `closeOutThreshold` views.
- Admin setters validate ranges; initialization sets close-out before min-leftover because each validates against
  the other's stored value.

`FullLiquidationEngine`:
- Stateless; `liquidate` pure.
- Validates `reqCols` as minimums: each requested amount <= loan's position; duplicate pools rejected; extra loan
  collateral is seized anyway.
- Validates `reqBors` as maximums: every loan borrow must be named; requested max >= loan debt; duplicate pools
  rejected; requests naming absent borrows are ignored.
- Returns the loan's full collateral and borrow arrays; LendingCore then repays all and seizes all.

`DisabledLiquidationEngine`: `liquidate` always reverts `LiquidationsDisabled`.

### 5.10 Oracle

`OracleConsumer`:
- State `_oracle`; role `ORACLE_UPDATER_ROLE`; `updateOracle` ERC-165 checks `IOracle`; `_oracleValue` performs
  `amount * price / 10**assetDecimals` with caller-selected rounding. No zero/staleness check.

`NodeOracle`:
- State `_nodeManager`, `_poolNodes[pool] = {bytes32 nodeId, uint8 assetDecimals}`.
- Role `NODE_UPDATER_ROLE`.
- `initialize` sets roles, node manager (ERC-165 `INodeManager`), initial pool nodes.
- `setNodeManager` role-gated.
- `setNodeId(pool, nodeId, assetDecimals)` role-gated; calls `nodeManager.process(nodeId)` to validate, then
  stores. Does not check the node price, timestamp, or that decimals match the pool.
- `getPrice(pool)`: reverts `NoNodeIdForPool` if zero nodeId; otherwise processes and returns `{price, assetDecimals}`.
- `getNodeManager`, `getPoolNode` views.

`NodeManager`:
- `Initializable` only; no access control.
- `initialize(NodeDefinition.Data[])` registers initial nodes.
- `registerNode(type, params, parents)` permissionless; computes deterministic ID from
  `(type, params, parents)`; rejects duplicate IDs; validates type-specific shape; requires all parents registered;
  stores and emits.
- `process(nodeId)` view; rejects unregistered; recursively processes parents (parent before child).
- `getNodeId`, `getNode` views.
- Node definitions are immutable after registration (no update/delete); parents must exist, so cycles are
  impossible.
- `NodeDefinition` uses a fixed storage slot derived from the node ID (`keccak256("onlend.oracle.Node", id)`),
  i.e. diamond storage within each clone.

Node libraries: see section 4.8. Notable behaviours:
- AggregatorV3: zero answer -> zero price (allowed); negative -> revert; zero `updatedAt` -> revert; future
  `updatedAt` passed through; no staleness.
- Staleness breaker: optional fallback; if fallback present, it is returned without checking its staleness.
- Deviation breaker: zero primary with fallback -> fallback; zero primary without fallback -> revert; deviation
  computed against primary, rounded up; optional fallback.
- Reducer: selection ops return the selected output unchanged; computed ops timestamp with the oldest parent.
- Vault share price: live `convertToAssets`; zero rate/price -> zero price; timestamp from parent.
- Sequencer: answer must be 0 and grace period over; `block.timestamp - startedAt` underflows if startedAt is in
  the future; zero startedAt not rejected.
- External: STATICCALL with all gas; output nodeType forced to EXTERNAL; code can be upgradeable and is only
  validated at registration.

### 5.11 Hooks

`Hookable`:
- State `_hookReceiver`, `_beforeHookBitmap`, `_afterHookBitmap`; role `HOOK_UPDATER_ROLE`.
- `setHookReceiver` (zero allowed to disable), `setHookBitmaps`, views.
- `_fireHook`: no receiver -> return; bit clear -> return; else `onHook(address(this), phase, action, data)`.

`MultiHookReceiver`:
- State `_hookReceivers[phase][action]`; roles `HOOK_RECEIVERS_UPDATER_ROLE`, `HOOK_CALLER_ROLE`.
- `initialize`, `setHookReceivers` (replaces list per config; last duplicate config wins), `onHook` only callers
  with `HOOK_CALLER_ROLE`, `getHookReceivers`.
- No cycle detection, receiver-count cap or gas bound; updater responsible. `hookSource` is caller-provided and
  forwarded unchanged.

`PauseHookReceiver`:
- State `_pausedActions[hookSource]`; roles `PAUSE_CONFIG_ROLE`, `UNPAUSE_CONFIG_ROLE`.
- `pause` ORs bits; `unpause` ANDs complement; `ALL_SOURCES = address(0)` applies to every source.
- `onHook` only BEFORE; reverts if paused; view/permissionless.

`WhitelistHookReceiver`:
- Inherits `Whitelistable`; role `WHITELIST_CONFIG_ROLE`.
- `onHook` only BEFORE; checks position 0 for `LC_DEPOSIT_COLLATERAL`, `LC_BORROW`, `POOL_DEPOSIT_COLLATERAL`,
  `POOL_BORROW`, `POOL_DEPOSIT`, `POOL_MINT`; position 1 for `LC_LIQUIDATE`, `POOL_SEIZE_COLLATERAL`,
  `POOL_TRANSFER`. Other actions revert.
- Hook data is decoded as an address at a fixed 32-byte offset; short data reverts.

`CapsHookReceiver`:
- State `_caps[pool][CapType] = {isAdded, limit}`; role `CAPS_CONFIG_ROLE`.
- `CapType`: Supply (`pool.totalAssets()`), Collateral (`pool.totalCollateral()`), Borrow (`pool.totalDebt()`).
- `onHook` only AFTER; `POOL_DEPOSIT`/`POOL_MINT` -> Supply; `POOL_BORROW` -> Borrow; `POOL_DEPOSIT_COLLATERAL`
  -> Supply + Collateral; other actions revert. Checks post-action totals against limit; view/permissionless.
- `NominalCapsHookReceiver` uses the underlying amount; `UsdCapsHookReceiver` values via oracle with Ceil.

### 5.12 Authorisation and whitelist

`Authorisable`:
- State `_isAuthorised[authoriser][authorised]`; EIP-712 domain; nonces.
- `setAuthorisation(authorised, bool)` direct; reverts if unchanged.
- `setAuthorisationWithSig(Authorisation, Signature)`: deadline check, consume nonce, recover signer, require
  signer == authoriser, set mapping; deliberately does not revert if the value is unchanged (nonce consumption is
  the desired effect).
- `isAuthorised`, `nonces`, `DOMAIN_SEPARATOR`.
- `_isSenderAuthorised`, `_requireSenderAuthorised`.
- Only LendingCore inherits it; domain is `("LendingCore","1")`, bound to chain and address.

`Whitelistable`: state `_whitelist[account]`; role `WHITELIST_CONFIG_ROLE`; batched `setWhitelisted`; view/check.

### 5.13 Onlend-managed

`OnlendFeeRegistry` (non-clone, constructed once):
- State default fixed/split bps, per-pool overrides, fee recipient; role `FEE_CONFIG_ROLE`.
- `setDefaultFeeConfig`, `setPoolFeeConfigs` (batch, last duplicate wins), `removePoolFeeConfigs`, `setFeeRecipient`.
- `feeConfig(pool)` returns override or default; `defaultFeeConfig`, `hasPoolFeeConfig`, `feeRecipient` views.
- Validation: each bps <= 10,000; recipient nonzero.

`IndexYieldAdapter`:
- Immutable `TARGET`, `MIN_SPACING`; `_callData`; ring buffer of `(uint48 timestamp, uint128 index)`.
- Constructor sets up capacity >= 2, records first checkpoint (staticcall to target, nonzero index, fits uint128).
- `poke()` permissionless, at most once per `MIN_SPACING`.
- `isValidWindow(window)`: `window >= MIN_SPACING && ceil(window / MIN_SPACING) < capacity`.
- `apr(window)`: returns (0,0) if no checkpoint old enough; binary-searches the newest checkpoint at or before
  `newest - window`; computes `(newestIndex - oldIndex) * 1e18 * SECONDS_IN_YEAR / (oldIndex * elapsed)`.
- `checkpoint(i)`, `capacity`, `checkpointCount`, `callData` views.
- A source that starts reverting stops new checkpoints but history remains readable.

`FeedYieldAdapter`:
- Immutable `FEED`, `APR_DECIMALS`; constructor reads once.
- `apr` reads `latestRoundData` answer (ignores roundId/startedAt/answeredInRound), scales to 18dp; reverts if
  aprDecimals > 94 or scaling overflows; feed reverts bubble.
- `isValidWindow` only zero.

### 5.14 Factories

`FactoryRegistry` (abstract, Ownable):
- State `_cloneFactories` EnumerableSet; owner-only `registerCloneFactory` (code required, no duplicate),
  `removeCloneFactory`.
- Views: `isCloneFactory`, `cloneFactories`, `cloneFactoriesLength`, `cloneFactoryAt`.
- `predictAddress(cloneFactory, caller, salt)`: requires registered; calls clone factory with
  `(address(this), callerSalt(caller, salt))`.
- `_clone(cloneFactory, salt, data)`: requires registered; calls `clone(callerSalt(msg.sender, salt), data)`.

`LendingAppFactory`: `deploy(ModuleConfig[])` permissionless; for each entry, `_clone` and emit; reverts atomically
if any factory is unregistered or any clone init fails.

`CloneFactory` (abstract):
- Immutable `IMPLEMENTATION` (code required).
- `clone(salt, data)` permissionless: `Clones.cloneDeterministic(IMPLEMENTATION, callerSalt(msg.sender, salt))`,
  emit, `_initialize(instance, data)`; reverts atomically if init fails.
- `predictAddress(caller, salt)` view.
- `FactoryLib.callerSalt(caller, salt) = keccak256(abi.encode(caller, salt))`.

Specific factories decode their initializer payload and call the clone's `initialize`. Pool factories substitute
their immutable `FEE_REGISTRY` for the fee registry field.

### 5.15 Libraries

- `MathUtils`: `SECONDS_IN_YEAR`, `ONE_4_DP`, `ONE_18_DP`, `exponentialBySquaring(x,n,scale)` (binary
  exponentiation, floor at each step).
- `ExpLib`: Morpho `wExp` approximation; clamps below `ln(1e-18)` to 0 and above `WEXP_UPPER_BOUND` to
  `WEXP_UPPER_VALUE`; Taylor around `q*ln2`.
- `ShareMath`: virtual assets/shares 1e6; `toShares`, `toAssets`, `sharesFit`; `MAX_TOTAL_SHARES =
  type(uint256).max - 1e6`; `MAX_DEPOSIT_SHARES = type(uint128).max`.
- `InterestMath`: utilisation, borrow index, actual/scaled conversions, accrued interest, retained, fees, annual
  interest, deposit rate; rounding documented per function.
- `LoanPositionLib`: `truncate` (memory length only, clamped), `findPosition` (first match), `hasDuplicatePool`
  (O(n²)).
- `UtilsLib.exactlyOneZero`, `OrderedAddressArray` insert/remove/index.

---

## 6. Invariants the implementation intends to hold

1. Only the bound `lendingCore` address can move pool collateral/debt through `BasePool`.
2. Only the bound pool can mint/burn debt or collateral tokens.
3. Debt and collateral tokens are non-transferable.
4. A pool's accounted `totalAssets` equals `_idleLiquidity + totalDebt`; `totalDebt` includes interest to the
   current block; idle excludes donations.
5. `totalSupply` includes stored and pending fee shares; `_storedSupply` excludes pending.
6. Fee shares are priced against the pre-fee asset base, so neither fee dilutes the other.
7. `maxRedeem`/`maxWithdraw` are bounded by accounted idle liquidity; `maxDeposit`/`maxMint` by
   `MAX_DEPOSIT_SHARES`.
8. `totalScaledDebt` per IRM equals the sum of assigned accounts' scaled balances; total debt is the sum of
   each IRM's scaled debt at its current index.
9. Every IRM's stored index is fresh (`_lastUpdateTs == block.timestamp`) before any rate update, debt mint,
   debt burn or IRM move.
10. An account is assigned to at most one IRM; assignment always resolves to the highest-priority active IRM
   whose condition accepts it, unless none applies (then it stays where it is).
11. A loan with no borrows has `type(uint256).max` health; a healthy loan is never liquidatable (evaluator
    monotonicity and `minHealthFactor >= 1e18`).
12. Liquidations never repay more than requested and never seize more than the loan holds; repays are bounded by
    the loan's debt and seizures by the loan's collateral.
13. Seizures settle from the position (escrowed shares) rather than from idle liquidity, so a fully lent pool can
    still be liquidated.
14. Bad-debt write-off only happens when the loan holds no collateral in any listed pool (by underlying value).
15. A pool cannot be delisted; deprecation only blocks new collateral deposits and borrows.
16. Hook bitmaps are append-only action identifiers; paused actions revert before doing work; caps are checked
    after exposure increases.

---

## 7. Permission matrix (summary)

| Action | Who |
|---|---|
| List pool, deprecate/reactivate | `POOL_LISTING_ROLE` |
| Set evaluator | `LOAN_UPDATER_ROLE` |
| Set liquidation engine | `LIQUIDATION_UPDATER_ROLE` |
| Toggle bad-debt socialisation | `BAD_DEBT_CONFIG_ROLE` |
| Set metadata | `METADATA_CONFIG_ROLE` |
| Deposit collateral, repay, liquidate | anyone |
| Withdraw collateral, borrow | account itself or authorised |
| Pool deposit/mint/withdraw/redeem/transfer | anyone (ERC-4626/ERC-20) |
| Pool flash loan | anyone while enabled |
| Sync interest/account, claim fee shares | anyone |
| Pool set operator fee recipient | `OPERATOR_FEE_CONFIG_ROLE` |
| Pool enable/disable flash loans | `FLASH_LOAN_CONFIG_ROLE` |
| Pool hooks config | `HOOK_UPDATER_ROLE` |
| Set evaluator factors / min health | `FACTOR_CONFIG_ROLE` |
| Set engine target/bonuses/ramp/threshold | `LIQUIDATION_CONFIG_ROLE` |
| Set oracle / node manager / pool node | `ORACLE_UPDATER_ROLE` / `NODE_UPDATER_ROLE` |
| Register oracle node | anyone |
| IRM modules/rates | `BORROW_RATE_UPDATER_ROLE`, `RETENTION_RATE_UPDATER_ROLE`, `CONDITION_UPDATER_ROLE` |
| IRM set management | `IRM_UPDATER_ROLE` |
| Fee registry config/recipient | `FEE_CONFIG_ROLE` (Onlend) |
| Hook receiver lists / dispatch | `HOOK_RECEIVERS_UPDATER_ROLE` / `HOOK_CALLER_ROLE` |
| Pause / unpause | `PAUSE_CONFIG_ROLE` / `UNPAUSE_CONFIG_ROLE` |
| Whitelist | `WHITELIST_CONFIG_ROLE` |
| Caps | `CAPS_CONFIG_ROLE` |
| Clone factory allow-list | `Ownable` owner of `LendingAppFactory` |
| Clone/deploy | anyone |
| Set authorisation | account itself; signed relay by anyone |

---

## 8. Assumptions and questions to challenge in Phase 2

These are **not findings**. They are the places where the code's correctness depends on an assumption that an
attacker, a misconfiguration, or an integration might violate.

### Oracle and valuation

1. **Zero price is accepted as a real price.** `AggregatorV3Node` and `VaultSharePriceNode` explicitly return
   zero; `OracleConsumer._oracleValue` does not reject zero. A zero borrow price makes `effectiveBorrow == 0`
   and health `max`; a zero collateral price makes the loan liquidatable and lets collateral be seized for a
   rounding-level repayment. The existing `ZeroPricePoC` demonstrates both. Is the intended mitigation purely
   the operator's node graph (deviation/staleness nodes), or should the consumer fail closed?
2. **Staleness is opt-in.** `AggregatorV3Node` does not check age; only a `STALENESS_CIRCUIT_BREAKER` parent does.
   A node graph without one accepts arbitrarily old prices. Is that an operator responsibility or a protocol
   invariant?
3. **Fallback prices bypass staleness/deviation checks.** `StalenessCircuitBreakerNode` and
   `PriceDeviationCircuitBreakerNode` return the fallback without checking it. A fallback constant is fine; a
   fallback feed is not. Does the configuration process require fallback feeds to be safe?
4. **`assetDecimals` is operator-supplied and not checked against the pool's asset.** `NodeOracle.setNodeId`
   stores it; `_oracleValue` divides by `10**assetDecimals`. A mismatch misprices by orders of magnitude. Is a
   decimals mismatch possible through the factory/config flow?
5. **Evaluator and liquidation engine can use different oracles.** The engine docs require the same oracle and
   the same health semantics, but nothing enforces it. A mismatch changes the bonus/entitlement and the target
   check. Is the deployment process expected to enforce equality?
6. **Share-price oracle sources are manipulable.** `VaultSharePriceNode` reads `convertToAssets` live; a vault whose
   total assets can be moved (donation, flash loan, spot price) can move collateral/debt valuation. The docs
   call this out; is the intended use restricted to non-manipulable sources?
7. **Sequencer/uptime edge cases.** Zero `startedAt` accepted; future `startedAt` underflows; the parent is
   processed before the uptime check, so a stale parent can revert with its own error instead of the sequencer
   error. Any operational impact?

### Liquidation mechanics

8. **Engine projection vs pool settlement.** The engine computes `loanAfter` from the loan snapshot; the pools
   accrue interest and convert shares with their own rounding during repayment and seizure. Repayment happens
   before seizure, raising the share price. Could the settled loan differ enough from the projection to violate
   the target/dust/close-out intent?
9. **Partial liquidation that seizes all collateral.** If `noCollateralLeft`, the target check is still run (on a
   zero-collateral loan, health 0 <= target) and the dust check is skipped. With socialisation enabled, this
   writes off all remaining debt. Is seizing all collateral while repaying only the entitlement always intended
   to trigger write-off? Could a liquidator force a write-off on a loan whose raw collateral still covers the
   debt (e.g. low collateral factor plus a large bonus)?
10. **Bonus bounds.** `minBonus`/`maxBonus` are `uint16`; only `min <= max` is enforced. `maxBonus` up to 6.55x is
    accepted. The docs require `collateralFactor * (1 + maxBonus) < 1`, but no code checks it. A misconfigured
    bonus can make a just-liquidatable loan unable to be closed without bad debt, or let a deep loan be seized
    for a small repayment. Is the operator expected to enforce the condition, and is there an upper bound?
11. **Close-out threshold is in oracle numeraire, not debt units.** `repayValue` is floored; a debt value that
    rounds to zero can be "closed out" regardless of nominal size. Zero-price interaction again.
12. **Dust rule uses raw values, not factors.** `_checkDust` values collateral and debt without collateral/borrow
    factors; a loan can be left with a large nominal position that is dust under the evaluator. Is that
    intentional?
13. **Liquidator can choose any subset.** Repaying a borrow the loan does not hold is ignored; seizing collateral
    the loan does not hold with `max` resolves to zero. A third party can dust collateral into a pool the loan
    did not hold, but `max` sweeps it. Are there griefing vectors around pending liquidations, gas, or the
    `hasDuplicatePool` O(n²) check?
14. **Bad-debt write-off is per-pool and all-or-nothing.** Once no collateral remains, every remaining borrow in
    every listed pool is written off, regardless of whether the pool's debt is recoverable or the liquidator
    caused the state. Is there a scenario where a liquidator can selectively strand debt or force socialisation
    to benefit themselves?
15. **Repay-before-seize and fee-share accrual.** Repaying a borrow accrues interest and books fee shares, which
    changes total supply/assets before the seizure prices shares. Could a liquidator manipulate the order or
    amounts to get more shares than the engine's entitlement? (They cannot choose LendingCore's order, but they
    choose the request.)
16. **`FullLiquidationEngine` one-sided validation.** It seizes all collateral even if the liquidator did not name
    it, and ignores borrows the loan no longer holds. Could a loan gain a borrow between request and execution
    (same block, different tx) and cause a revert or an unintended repayment? Could a loan lose collateral and
    make a request revert, blocking liquidation?
17. **`TargetHealthLiquidationEngine` request semantics.** `reqCols` exact, `reqBors` max; a request naming a pool
    the loan does not hold with a nonzero collateral reverts, but with max resolves zero. A requested borrow not
    held is ignored. Are there combinations that let a liquidator bypass the target/dust checks or the close-out
    threshold?

### Pool accounting and ERC-4626

18. **Rounding direction across all conversions.** `previewDeposit`/`previewMint`/`previewWithdraw`/`previewRedeem`
    and `ShareMath` use floor/ceil in places; collateral `collateralBalanceOf` uses `convertToAssets` floor, while
    `_seizeCollateral` uses `previewWithdraw` ceil. Can repeated small operations extract value or leave dust
    that breaks the loan health/dust logic?
19. **Virtual shares/assets and first-depositor/inflation attacks.** `VIRTUAL_ASSETS/VIRTUAL_SHARES = 1e6`. For a
    6-decimal asset this is one whole unit; for an 18-decimal asset it is 1e-12. Is the virtual offset sufficient
    for all supported decimals, and can a donation to the pool (which is excluded from idle) affect share price
    or collateral value?
20. **`MAX_DEPOSIT_SHARES` / `MAX_TOTAL_SHARES`.** Deposits stop at `uint128.max`, fee shares at `uint256.max-1e6`.
    `_writeOffDebt` warns that repeated write-offs can multiply supply. Can a sequence of write-offs and deposits
    reach a state where conversions overflow or deposits are permanently blocked?
21. **`_idleLiquidity` vs actual balance.** Donations are excluded, flash loans are not booked, and fee-on-transfer
    is unsupported. Are there other ways actual balance and accounted idle diverge (rebasing, ERC-777 hooks,
    tokens with transfer fees, malicious tokens)? Could a divergence be exploited to borrow or redeem more than
    the pool holds?
22. **Flash-loan callback reentrancy.** `flashLoan` is not `nonReentrant`, and during the callback `_idleLiquidity`
    overstates the balance. Can a callback combine deposit/withdraw/borrow/collateral operations to extract value,
    bypass the idle cap, or manipulate interest rates? (The pool docs claim the shortfall causes transfer
    failures, but the combination deserves a formal trace.)
23. **`maxRedeem` only caps by idle, not by debt repayment.** A pool that is fully lent out cannot be exited; the
    last depositors bear bad debt. Is there a griefing vector where a borrower keeps debt outstanding to block
    redemptions, or where a liquidator chooses not to repay?
24. **`totalSupply` includes pending fee shares, `_storedSupply` does not.** Any function that mixes the two could
    misprice. Check every call site of `totalSupply`, `_storedSupply`, `totalAssets`, `_feeShares`, and
    `_pendingFeeShares` for consistency under pending interest.
25. **Fee configuration changes mid-epoch.** The pool caches `_fixedFeeBps`/`_splitFeeBps` and refreshes on rate
    updates. A registry change applies from the next rate update; pending interest uses the old rates. Can an
    operator/Onlend time a change to shift fees between epochs, and is that intended?
26. **`claimFeeShares` recipient changes.** It reads recipients before accrual; stored shares go to the current
    recipient. A recipient change applies to all unclaimed shares. Is that intended, and can it be front-run?
27. **Operator fee recipient is a single address.** If it is a contract that cannot receive/hold shares or is
    blacklisted, claims may revert or funds may be stuck. The setter only rejects zero.

### Debt and IRM

28. **IRM assignment and sync.** `_syncAccount` only moves an account up to the highest-priority applicable active
    IRM; if no active IRM applies, a deprecated IRM keeps accruing. `TokenBalanceCondition` can be moved by
    transfers/repayments; a flash loan can temporarily satisfy it. Can an account be moved to a worse IRM
    (higher rate) by a third party, or avoid a rate by staying on a deprecated IRM? Is that intended?
29. **IRM removal and re-adding.** `removeIrm` requires zero debt; `delete _irmData` resets the index. Re-adding
    starts from 1e18. Could an account still point at a removed IRM (e.g. zero scaled debt but nonzero
    `_accountIrmId`)? `_burnDebt` deletes assignment when scaled balance is zero; `_syncAccount` returns early
    for zero debt; check all paths.
30. **Rate update loop and external modules.** `_updateBorrowRates` reads `totalDebt` once and loops supported
    IRMs; an external module can update state or call back. The code documents the assumption of no nested pool
    operation. Can an external IRM reenter the pool/debt token and corrupt the loop or rates?
31. **Interest index rounding.** `calcBorrowIndex` truncates the annual rate to per-second before compounding;
    `calcAccruedInterest` differences two ceils; `toScaledDebt`/`toScaledRepayment` round up/down. Can repeated
    borrow/repay cycles accrue value to the borrower or pool, or leave scaled dust that prevents full repayment?
32. **`_lastUpdateTs` exact-equality checks.** Same-block operations rely on `_lastUpdateTs == block.timestamp`.
    On chains where `block.timestamp` can repeat or be manipulated, can a rate update or debt mint/burn be
    performed with a stale/odd index? What if an IRM is added/deprecated in the same block?
33. **IRM priority manipulation.** `setIrmPriorities` requires a permutation; `deprecateIrm`/`undeprecateIrm` can
    reorder. Can an operator (or a compromised role) move accounts to a different rate without their consent?
    (Centralization, but check for accidental invariant breaks.)
34. **`ComposedIRM` external module validation.** `isValid` calls arbitrary module code; a module can return true
    then behave differently later, or revert on `borrowRate` and brick all pool operations. Is the module set
    trusted, and is there a liveness fallback?
35. **Adaptive curve state.** `_lastUpdate` is only recorded when `totalDebt != 0 || _lastUpdate.timestamp != 0`;
    `previewBorrowRate` does not record. Can an attacker call `preview`/`borrowRate` at chosen times to steer the
    target rate, or exploit the `ExpLib` clamp? Who can call `borrowRate`? Only the debt token, via pool ops.
36. **Yield-tracking adapter.** `isValid` accepts any adapter with `isValidWindow`; `apr` can be negative, stale,
    zero, or manipulated by the adapter. `_targetRate` treats `updatedAt == 0` or stale as fallback. Can an
    adapter report a future `updatedAt` to stay fresh forever, or a negative APR to floor at `aprMin`? Is the
    adapter trusted?

### Hooks, authorisation, factories

37. **Hook data offsets.** `WhitelistHookReceiver` decodes position 0/1; `ActionLib` docs define the layout. Check
    every `_fireHook` call for the exact layout and for actions where the checked party is the wrong one (e.g.
    liquidation checks the liquidator, not the violator; transfer checks the recipient, not the sender).
38. **Pause/caps bypass via direct pool calls.** LendingCore and each pool have independent hook receivers and
    bitmaps. If an operator configures a pause/caps hook only on LendingCore, direct pool `deposit`/`mint`/
    `withdraw`/`redeem`/`transfer`/`flashLoan` can bypass it. Is the deployment process expected to configure
    both, and are there actions with no hook coverage?
39. **Caps are post-action and can be exceeded by interest.** `Supply` uses `totalAssets`, which grows with
    interest; `Borrow` uses `totalDebt`, which grows with interest. A cap can be exceeded without any user
    action, and the next action reverts. Is that intended? Can a user be griefed by interest pushing a cap?
40. **`MultiHookReceiver` trust.** `HOOK_CALLER_ROLE` holders can call `onHook` with an arbitrary `hookSource` and
    data, causing pause/caps/whitelist checks against a spoofed source. Since these are view checks, the impact
    may be limited to false reverts. Is there any stateful receiver?
41. **Authorisation signatures.** `setAuthorisationWithSig` consumes a nonce before recovering; a relayer can
    submit a no-op to cancel. The domain is `("LendingCore","1")` and bound to address/chain. Check replay across
    clones/forks, `v/r/s` malleability (OZ handles), and whether a revoked authorisation can be replayed from a
    pending signature.
42. **Factory direct cloning.** Every `CloneFactory.clone` is permissionless; anyone can deploy a clone with
    arbitrary initialization data, including a clone bound to a victim pool/LendingCore. The pool/token bindings
    are two-way and only the bound address can mint/burn, so direct clones should be inert. Check for any clone
    whose initialization gives the caller power over a shared contract (e.g. a debt token with `pool` set to a
    victim pool, a ComposedIRM with `borrowRateCaller` set to a victim debt token, a NodeOracle with a victim
    node manager). Is there a phishing/allowance risk?
43. **`LendingAppFactory` module order.** Modules are deployed in order; a LendingCore clone may be initialized
    with pools that are deployed later, or pools may be initialized with a LendingCore that is not yet
    initialized. `initialize` does not require the dependencies to be initialized, only addresses/interfaces.
    Can an operator accidentally deploy an unusable app, and can a third party front-run the initialization?
44. **`predictAddress` consistency.** Registry namespaces the salt with `msg.sender`, then the clone factory
    namespaces again with the registry address. Check that `predictAddress` and `clone` produce the same address
    for the same caller/salt, including direct clone-factory use.
45. **No pool removal.** A listed pool is permanent; a malicious or broken pool can brick `loanOf` for every
    account. The lister is trusted, but is there a bounded-loop/gas griefing vector as the list grows?

### Integration and token assumptions

46. **ERC-20 assumptions.** Fee-on-transfer, rebasing, ERC-777 hooks, tokens with non-standard `decimals`,
    blacklists, pausing, and tokens that return false vs revert. `Borrowable` documents no fee-on-transfer/no
    rebasing, but `CollateralisablePool` and `CollateralToken` do not repeat the warning. What is the supported
    token set?
47. **ERC-4626 vault assets as underlying.** The oracle can price a vault share via `VaultSharePriceNode`; the
    pool can hold a vault share as its asset. If the vault itself has fees, queues, lockups or a pause, the
    pool's `totalAssets`/idle may not be redeemable. Is that in scope?
48. **`OnlendFeeRegistry` is shared and upgrade-free.** A fee config change affects every pool on its next rate
    update; a fee recipient change affects unclaimed shares. Onlend is trusted, but check for a pool that can
    be griefed by a fee config (e.g. fixed+split > 100%, zero operator fee, fee recipient reverts).
49. **External node/module/adapter code.** `ExternalNode`, `ExternalBorrowRate`, `ExternalRetentionRate`,
    `ExternalCondition`, `TokenBalanceCondition`, and `YieldTrackingBorrowRate` all call external contracts.
    Their code can be upgradeable, reverting, gas-heavy, or stateful. What is the trusted set, and can a
    failure brick core operations (borrow, repay, liquidation, oracle reads)?
50. **Chain reorgs / timestamp manipulation.** `_lastUpdateTs` and `IndexYieldAdapter` rely on timestamps;
    `block.timestamp` and reorgs can affect interest, APR windows, and staleness. Is the deployment chain
    L2-specific (sequencer feed) or L1?

---

## 9. Analysis checklist

| Contract / group | Read | State vars mapped | Functions mapped | Cross-contract flows | Phase 2 queue |
|---|---|---|---|---|---|
| LendingCore | yes | yes | yes | yes | 1–17, 37–45 |
| BasePool / FlashLendable | yes | yes | yes | yes | 18–27, 39–40 |
| Borrowable | yes | yes | yes | yes | 18–27 |
| Collateralisable / pools | yes | yes | yes | yes | 18–27 |
| DebtToken / MultiInterestDebtToken | yes | yes | yes | yes | 28–36 |
| ComposedIRM / CappedIRM / modules | yes | yes | yes | yes | 30–36 |
| Libraries (math, share, interest) | yes | n/a | yes | yes | 18–33 |
| FactorLoanEvaluator / NoCollateral | yes | yes | yes | yes | 1–7, 11 |
| Liquidation engines | yes | yes | yes | yes | 8–17 |
| Oracle / NodeManager / nodes | yes | yes | yes | yes | 1–7, 49 |
| Hooks / MultiHookReceiver | yes | yes | yes | yes | 37–40 |
| Authorisable / Whitelistable | yes | yes | yes | yes | 41 |
| OnlendFeeRegistry | yes | yes | yes | yes | 25–27, 48 |
| Yield adapters | yes | yes | yes | yes | 36, 49 |
| Factories / CloneFactory | yes | yes | yes | yes | 42–45 |
| Tests / PoCs / report.md | skimmed | n/a | n/a | n/a | use as harness |

---

## 10. Open questions for the operator / protocol author

1. Which chain(s) is this deployed to, and is EIP-1153 guaranteed? Is the sequencer uptime node expected on L2?
2. What is the intended oracle node graph for each pool? Is a zero price considered a valid fail-closed signal,
   or should consumers reject it? Is staleness mandatory?
3. Is the evaluator oracle guaranteed to be the same as the liquidation engine oracle? Is `assetDecimals` checked
   off-chain against the pool asset?
4. What are the intended bounds for `maxBonus`, `collateralFactor`, `borrowFactor`, `minHealthFactor`, and the
   dust/close-out thresholds? Is `collateralFactor * (1 + maxBonus) < 1` an operational invariant?
5. Is `socialiseBadDebt` intended to be on in production? Who is expected to trigger write-offs, and can a
   liquidator force one by seizing all collateral?
6. Which token classes are supported (fee-on-transfer, rebasing, ERC-777, 6/8/18 decimals, upgradeable)?
7. Are direct clone deployments through `CloneFactory` intended to be permissionless? Is there a phishing or
   integration risk the protocol accepts?
8. Are external IRM modules/adapters/nodes only Onlend-vetted, or may operators supply arbitrary ones? What is
   the liveness fallback if one reverts?
9. Should `LendingCore` have a way to remove a broken pool, or is the bounded listing a deliberate trust
   assumption?
10. Is there a formal specification for the liquidation bonus/health math (especially the projection-vs-settlement
    rounding) that we can test against?

---

*End of Phase 1. Phase 2 will challenge each assumption above against concrete execution paths; no item here is
claimed to be exploitable yet.*
