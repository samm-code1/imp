# Onlend Audit Docs

The "Areas of concern" lists in Section 2 are review targets: they disclose no known issue, accept no behaviour and
limit no scope.

## 1. Protocol Overview

### 1.1 Summary

Onlend is a modular lending framework. An operator deploys their own lending app: a set of EIP-1167 clones of fixed
implementations, made up of a `LendingCore`, one pool per listed asset, and the modules plugged into them. The
`LendingCore` lists the pools and routes every loan action. Each account has a single cross-collateralised loan per
lending app, covering its collateral and debt across every pool that app's `LendingCore` lists. Pluggable modules
value the loan (`ILoanEvaluator`), size liquidations (`ILiquidationEngine`), price assets (`OracleConsumer` over a
`NodeOracle`), set borrow rates (`ComposedIRM`s attached to the pool's `MultiInterestDebtToken`) and gate actions (hook
receivers). Lending apps are isolated from each other. The only shared contracts are those Onlend deploys itself: the
`OnlendFeeRegistry` and the yield adapters.

Value moves as follows. Lenders deposit into a borrowable pool, an ERC-4626 vault, and receive shares. Borrowers post
collateral through `LendingCore`, either in a `CollateralisablePool`, which holds it 1:1 and never lends it out
("protected" collateral), or in a `CollateralisableBorrowablePool`, which lends it out so it earns the deposit rate.
They then borrow from any borrowable pool. Interest accrues to the pool and raises its share price. A retained part of
it is split between the operator and Onlend as fee shares. Loans that fall below the evaluator's solvency boundary
are liquidated through `LendingCore.liquidate`: the liquidator repays debt and seizes collateral with a bonus. If a
liquidation leaves a loan with debt but no collateral and the app has bad debt socialisation enabled, the remaining
debt is written off and every holder of that pool's shares takes the loss.

The supply side follows ERC-4626, flash loans follow ERC-3156, and `AdaptiveCurveBorrowRate` is adapted from Morpho's
AdaptiveCurveIrm via Euler's `IRMAdaptiveCurve`. The rest is original code rather than a fork.

### 1.2 Key Design Changes / Novel Mechanisms

- **One pool interface, three pool kinds.** `BorrowablePool` (supply and borrow), `CollateralisablePool` (protected
  collateral only) and `CollateralisableBorrowablePool` (supply, borrow, and collateral that is itself lent out) all
  expose the full `IPool` ABI. A pool reverts `FunctionNotAvailable` on an operation it does not support and reports
  zero for the total behind it.
- **Several interest rate models per pool.** A pool's `MultiInterestDebtToken` holds an ordered list of IRMs. Each
  borrower is assigned to the highest-priority active IRM whose condition it meets, e.g. a whitelist or a token-balance
  tier, and its debt is tracked against that IRM's own compounding borrow index. Debt is grouped into one bucket per
  IRM, so accrual costs O(#IRMs) rather than O(#loans). An account moves between IRMs when its debt changes or when
  anyone calls `syncAccount`.
- **Composed IRMs.** A `ComposedIRM` combines a borrow rate module, a retention rate module and a condition module.
  Each is either a built-in library (fixed, linear, piecewise linear, power, yield tracking, etc.) or an external
  contract, and the result is capped by `CappedIRM`.
- **Swappable risk modules.** The loan evaluator and liquidation engine can be replaced on a live `LendingCore` by
  their updater roles. `TargetHealthLiquidationEngine` lets the liquidator choose which borrows to repay and which
  collaterals to seize. It validates that request against an entitlement rule, a target health, a close-out threshold
  and a dust rule, but never sizes the liquidation itself.
- **Optional bad debt socialisation.** A `LendingCore`-wide flag decides whether debt left on a loan with no collateral
  is written off immediately or stays in the pool until someone repays it.
- **Hooks.** `LendingCore` and every pool fire before and after hooks on each action (all but `syncInterestRate`),
  chosen by a bitmap, to a hook receiver. Built-in receivers provide caps, pausing, whitelisting, and fan-out to several
  receivers (`MultiHookReceiver`).
- **Two-party fees.** Retained interest is split between the operator and Onlend using the configuration in
  `OnlendFeeRegistry`. Fee shares count towards `totalSupply` as they accrue but are only minted to their recipients
  when `claimFeeShares` is called.
- **Delegated actions.** `LendingCore` lets an account authorise another to withdraw collateral and borrow on its
  behalf, either directly or by EIP-712 signature (`Authorisable`).

### 1.3 Actors

- **Lender (depositor)**: deposits underlying into a borrowable pool through ERC-4626 `deposit`/`mint` and holds
  transferable pool shares. Goal: earn the deposit rate.
- **Borrower**: posts collateral and borrows through `LendingCore`. Goal: borrow against collateral, or loop for
  leverage.
- **Authorised account**: an account a borrower has authorised through `Authorisable` to withdraw collateral and borrow
  on its behalf, e.g. a router or a smart account. Goal: act for the borrower.
- **Third-party payer**: deposits collateral or repays debt for any account through `LendingCore`, which needs no
  authorisation from that account. Goal: top up or de-risk someone else's loan.
- **Liquidator**: repays an unhealthy loan's debt and seizes its collateral through `LendingCore.liquidate`. Goal:
  earn the liquidation bonus.
- **Flash borrower**: takes fee-free ERC-3156 flash loans directly from a pool while the pool has them enabled. Goal:
  atomic arbitrage, refinancing or liquidation funding.
- **Operator**: deploys and configures a lending app. They list pools, choose its modules and parameters, and hold its
  roles. Anyone can become an operator, since the factories are permissionless, but operators are treated as trusted
  (see Section 4). Goal: earn the operator's share of retained interest.
- **Onlend**: deploys and owns the `OnlendFeeRegistry` and the yield adapters (`FeedYieldAdapter`,
  `IndexYieldAdapter`). Goal: earn Onlend's fee on every pool's interest.
- **Keeper**: calls the permissionless maintenance functions, e.g. `syncInterestRate`, `syncAccount`,
  `claimFeeShares` and `IndexYieldAdapter.poke`. Anyone can call them, but running a keeper is expected to be the
  operator's responsibility. Goal: keep rates, IRM assignments and fees current.

### 1.4 Core User Flows

All flows are synchronous. In a borrowable pool, every operation that moves assets, debt or collateral accrues interest
first and recomputes rates afterwards. Share transfers and flash loans do neither (see 2.2).

- **Supply / withdraw**: entry points `deposit`, `mint`, `withdraw`, `redeem` on the borrowable pool (direct, not
  through `LendingCore`). Touches: Pool hooks → `MultiInterestDebtToken` (accrue) → ERC-4626 share mint or burn and
  asset transfer → `ComposedIRM`s (rate update). Withdrawals are limited by the pool's idle liquidity.
- **Deposit collateral**: entry point `LendingCore.depositCollateral(pool, assets, shares, onBehalfOf)`. Touches:
  `LendingCore` hooks → Pool `depositCollateral` → pool hooks → asset transfer in → `CollateralToken` mint. A
  `CollateralisablePool` records the amount 1:1 in a `ProtectedCollateralToken`. A `CollateralisableBorrowablePool`
  mints pool shares to itself and an equal number of `BorrowableCollateralToken`s to the account. No authorisation
  from `onBehalfOf` is needed.
- **Withdraw collateral**: entry point `LendingCore.withdrawCollateral(pool, assets, shares, onBehalfOf, receiver)`.
  Touches: `Authorisable` check → `LendingCore` hooks → Pool `withdrawCollateral` → asset transfer out →
  `LendingCore.loanOf` (reads every listed pool) → `ILoanEvaluator.isLoanHealthy` → oracle.
- **Borrow**: entry point `LendingCore.borrow(pool, amount, onBehalfOf, receiver)`. Touches: `Authorisable` check →
  `LendingCore` hooks → Pool `borrow` → `MultiInterestDebtToken` (IRM assignment, debt mint) → asset transfer out →
  `LendingCore.loanOf` (reads every listed pool) → `ILoanEvaluator.isLoanHealthy` → oracle.
- **Repay**: entry point `LendingCore.repay(pool, amount, onBehalfOf)`. Touches: `LendingCore` hooks → Pool `repay` →
  asset transfer in → `MultiInterestDebtToken` (debt burn, possible IRM reassignment). No authorisation from
  `onBehalfOf` is needed.
- **Liquidate**: entry point `LendingCore.liquidate(violator, reqCols, reqBors)`. Touches: `LendingCore` hooks →
  `loanOf` → `ILoanEvaluator.isLoanLiquidatable` → `ILiquidationEngine.liquidate` (validates or settles the request,
  using the oracle) → Pool `repay` for each borrow (liquidator pays) → Pool `seizeCollateral` for each collateral → if
  socialisation is enabled and no collateral is left, Pool `writeOffDebt` for each remaining borrow.
- **Flash loan**: entry point `flashLoan` on any pool (direct). Touches: Pool → borrower's `onFlashLoan` callback →
  asset transfer back.
- **Claim fees**: entry point `claimFeeShares` on a borrowable pool (anyone). Touches: Pool hooks → accrue →
  `OnlendFeeRegistry.feeRecipient` → mint fee shares to the operator and Onlend recipients.

## 2. Detailed Breakdown by Component

**Scope.** Every `.sol` file under `src/` except `src/oracle/**` (`NodeOracle`, `NodeManager` and its nodes),
`src/factories/**`, every `interfaces/` directory and `src/lib/ExpLib.sol`. The out-of-scope contracts appear in the
flows below only where in-scope code calls them. Treat them as working as documented.

### 2.1 LendingCore & Authorisation

Files: `src/lending-core/LendingCore.sol`, `src/authorisation/abstract/Authorisable.sol`, `src/lib/LoanPositionLib.sol`

#### Purpose

`LendingCore` is the entry point for every loan action in a lending app. It keeps the app's pool listing, builds each
account's loan from that listing, routes collateral, borrow, repay and liquidation calls to the pools, and enforces
loan health through the configured `ILoanEvaluator`. Liquidation sizing is delegated to the configured
`ILiquidationEngine`. `LendingCore` holds no funds and no positions: pools pull and pay assets directly with the user,
and only accept collateral, borrow, repay, seize and write-off calls from the single `LendingCore` they were
initialised with (`BasePool.onlyLendingCore`). ERC-4626 supply, share transfers, flash loans, fee claims and syncs are
called on the pool directly and never pass through `LendingCore`.

`Authorisable` lets an account authorise another to act on its behalf in `withdrawCollateral` and `borrow`, either by
calling `setAuthorisation` or through an EIP-712 signature relayed with `setAuthorisationWithSig`. An authorisation is
all-or-nothing: the authorised account can withdraw all collateral and borrow up to the loan's limit, to any
`receiver`. Authorisations and signatures are scoped to one `LendingCore`, since the EIP-712 domain binds
`address(this)`.

#### Mechanics

- **Loan construction.** `loanOf(account)` iterates every listed pool, deprecated ones included, and reads
  `collateralOf` and `debtOf`, both in underlying units. Zero positions are omitted. Each listed pool therefore adds
  two external calls to every withdrawal, borrow and liquidation.
- **Pool lifecycle.** A pool is `ACTIVE` or `DEPRECATED` once listed and can never be delisted.
  `depositCollateral` and `borrow` require `ACTIVE`; `withdrawCollateral`, `repay` and `liquidate` accept either, so
  positions in a deprecated pool can be wound down.
- **Health checks.** Health is checked only after `withdrawCollateral` and `borrow`, with
  `ILoanEvaluator.isLoanHealthy(loanOf(account))`. `depositCollateral` and `repay` are unchecked and need no
  authorisation from `onBehalfOf`, which relies on the evaluator never letting a deposit or repayment lower health.
- **Liquidation sequence.** `liquidate(violator, reqCols, reqBors)`:
  1. fires the `BEFORE` hook with the requested positions;
  2. builds the loan and reverts unless `isLoanLiquidatable` returns true, which also returns the pre-liquidation
     health;
  3. passes the loan, health, request and evaluator to `ILiquidationEngine.liquidate`, which returns the collateral to
     seize and the borrows to repay, in underlying units;
  4. calls `pool.repay(msg.sender, amount, violator)` for each non-zero borrow, so the liquidator pays;
  5. calls `pool.seizeCollateral(violator, amount, msg.sender)` for each non-zero collateral. A pool settles a seizure
     out of the position itself, not out of idle liquidity, so a lent-out pool cannot block it;
  6. if bad debt socialisation is enabled, rebuilds the loan and, when it has no collateral left, calls
     `pool.writeOffDebt(violator)` for every remaining borrow;
  7. fires the `AFTER` hook with the amounts the pools actually applied and any debt written off.

  The amounts in steps 4 and 5 are replaced by what each pool reports it applied before they are emitted and passed to
  the hook.
- **Write-off condition.** "No collateral left" means every collateral amount in underlying is zero, not that the
  violator holds no collateral tokens. Once a `CollateralisableBorrowablePool`'s share price is below one, a share
  balance can price to zero underlying and cannot be seized. Checking share balances instead would leave such a loan
  unable ever to socialise its debt. The violator keeps those shares and can withdraw them after the write-off.
- **Request validation.** `liquidate` does not check that requested pools are listed. The loan only contains listed
  pools and the engine only acts on positions present in the loan, so an unknown pool is either rejected by the engine
  or returned with a zero amount and skipped.
- **Reentrancy.** All five user actions share one `ReentrancyGuardTransient` lock, since `withdrawCollateral` and
  `borrow` pay out before checking health. Pools themselves carry no reentrancy guard: their direct entry points
  (ERC-4626, flash loans, `claimFeeShares`, `syncAccount`) are not covered by the `LendingCore` lock.
- **Hooks.** Every user action fires a `BEFORE` hook before any check other than authorisation, and an `AFTER` hook
  last. Each pool the action reaches fires its own hooks as well (see 2.9).
- **Module swaps.** `setLoanEvaluator` and `setLiquidationEngine` only check ERC-165 support for the expected
  interface and take effect immediately for every loan.
- **Signed authorisations.** `setAuthorisationWithSig` checks the deadline, consumes the authoriser's sequential
  nonce and recovers the signer with ECDSA (EIP-1271 is not supported, so contract wallets call `setAuthorisation`
  directly). It does not revert when the value is already set, so that the nonce is still consumed: this is how an
  authoriser cancels a pending signature, and it keeps every signature single-use.
  `setAuthorisation` does revert on a no-op and does not consume a nonce.

#### Expected inputs & caller responsibilities

- Callers approve the **pool**, not `LendingCore`, for the underlying they pay in: collateral deposits, repayments and
  a liquidator's repayments are all pulled by the pool from `msg.sender`.
- A third party repaying someone else's debt passes an exact amount, not `type(uint256).max`, since the amount is
  resolved against the debt at execution.
- `depositCollateral` and `withdrawCollateral` take exactly one non-zero of `assets` and `shares`. Which units a pool
  accepts depends on the pool (see 2.2).
- Liquidators pass `reqCols` and `reqBors` in the form their app's engine expects: exact seizures and maximum
  repayments for `TargetHealthLiquidationEngine`, minimum seizures and maximum repayments for
  `FullLiquidationEngine`. Duplicate pools are rejected by the engines.
- Liquidators receive the seized collateral in whatever the pool pays out: underlying for a `CollateralisablePool`,
  pool shares for a `CollateralisableBorrowablePool`.
- Accounts authorise only contracts they trust with their entire loan in that `LendingCore`.
- The operator lists only pools initialised with this `LendingCore`, and only after configuring them in the
  evaluator, engine and oracle. A pool bound to another `LendingCore` still shows up in `loanOf`, since the position
  views are not gated, but every state-changing call this `LendingCore` routes to it reverts.

#### Edge cases & intentional behaviour

- Self-liquidation is allowed: nothing stops `violator == msg.sender`.
- A liquidation repays before it seizes, so the liquidator must fund every repayment up front. Liquidators can fund it
  with a flash loan from a pool.
- Debt left on a loan with no collateral stays in its pools when bad debt socialisation is disabled. It keeps accruing
  interest until someone repays it through `repay`.
- `setSocialiseBadDebt`, `setDeprecatePool` and `setAuthorisation` revert when the requested value is already set.
- `setMetadata` only emits an event; nothing is stored.
- Authorisation is not needed to `liquidate`, and there is no allow-list of liquidators unless a hook adds one.

#### Areas of concern (review targets, not known issues)

- Liquidation and write-off when the same `CollateralisableBorrowablePool` is both borrowed from and used as
  collateral, especially with share price below one.
- Reentering `LendingCore` or a pool from a hook receiver, a token callback, or a flash loan callback while another
  operation is mid-flight.
- Whether any sequence of `depositCollateral`/`repay` (unchecked) followed by `withdrawCollateral`/`borrow` (checked)
  can leave a loan unhealthy.

### 2.2 Pools & Share Accounting

Files: `src/pool/abstract/BasePool.sol`, `src/pool/abstract/Borrowable.sol`, `src/pool/abstract/Collateralisable.sol`,
`src/pool/abstract/FlashLendable.sol`, `src/pool/BorrowablePool.sol`, `src/pool/CollateralisablePool.sol`,
`src/pool/CollateralisableBorrowablePool.sol`, `src/pool/collateral/abstract/CollateralToken.sol`,
`src/pool/collateral/BorrowableCollateralToken.sol`, `src/pool/collateral/ProtectedCollateralToken.sol`,
`src/pool/lib/ShareMath.sol`, `src/lib/UtilsLib.sol`

#### Purpose

A pool holds one underlying asset and the positions in it. Each pool is built from capabilities:

- `BasePool`: the `LendingCore`-gated entry points (`depositCollateral`, `withdrawCollateral`, `seizeCollateral`,
  `borrow`, `repay`, `writeOffDebt`), the hooks fired around them, and ERC-3156 flash loans through `FlashLendable`.
  It implements the whole of `IPool`. An operation the pool lacks reverts `FunctionNotAvailable`, and the total
  behind it reads zero.
- `Borrowable`: an ERC-4626 supply side whose idle liquidity is lent to borrowers. Debt and IRM assignment are
  delegated to the pool's debt token (see 2.3), and the fee split to the fee registry (see 2.5).
- `Collateralisable`: a non-transferable `CollateralToken` recording each account's collateral position.

The three deployable pools combine them as follows:

| Pool | Supply (ERC-4626) | Borrow | Collateral | Collateral token balance | Seizure pays out in |
| ---- | ---- | ---- | ---- | ---- | ---- |
| `BorrowablePool` | yes | yes | no | n/a | n/a |
| `CollateralisablePool` | no | no | yes, held 1:1 and never lent | underlying amount | underlying |
| `CollateralisableBorrowablePool` | yes | yes | yes, lent out and earning the deposit rate | pool shares | pool shares |

Pools hold user funds but enforce no loan health; that is `LendingCore`'s job (see 2.1).

#### Lineage & changes

- The supply side extends OpenZeppelin's `ERC4626Upgradeable`. Its single-unit virtual offset is replaced by
  `ShareMath`'s `1e6` virtual assets and `1e6` virtual shares, and `totalAssets` is derived from internal accounting
  instead of the token balance.
- Flash loans follow ERC-3156 with a fixed zero fee.

#### Mechanics & math

- **Total assets.** For a borrowable pool, `totalAssets = _idleLiquidity + debtToken.totalSupply()`. Idle liquidity is
  updated only as assets move through the pool's own `_transferIn`/`_transferOut`, never read from `balanceOf`. Idle
  liquidity is credited after the transfer in arrives and debited before the transfer out leaves, so a reentrant caller
  never sees liquidity the pool has not received or has already committed. For a `CollateralisablePool`,
  `totalAssets = totalCollateral = collateralToken.totalSupply()`.
- **Total supply.** `totalSupply = ERC20.totalSupply() + storedOperatorFeeShares + storedOnlendFeeShares +
  pendingFeeShares`. Fee shares count from the moment interest accrues but are only minted as balances on
  `claimFeeShares`, so `totalSupply` exceeds the sum of all balances by the unclaimed fee shares.
- **Share conversion.** `toShares(a) = a * (supply + 1e6) / (assetBase + 1e6)` and
  `toAssets(s) = s * (assetBase + 1e6) / (supply + 1e6)`. ERC-4626 rounding is OpenZeppelin's: deposit floors shares,
  mint ceils assets, withdraw ceils shares, redeem floors assets. `deposit`, `mint`, `withdraw` and `redeem` revert
  when either side of the conversion is zero.
- **Accrual order.** Every operation that moves assets, debt or collateral, plus `syncInterestRate` and
  `syncAccount`, first calls `_accrueInterest`, which accrues the debt token and books the fee shares (see 2.5). Once
  the operation is done, it calls `_updateInterestRates`, which passes the new idle liquidity to
  `debtToken.updateBorrowRates` and refreshes the Onlend fee configuration from the registry. `claimFeeShares` only
  accrues. Share transfers and flash loans do neither.
- **Borrow and repay.** `borrow` requires `amount <= _idleLiquidity`, mints debt, then transfers out. `repay` caps the
  amount at the account's debt, reverts `NoDebt` if there is none, pulls the underlying from `caller`, then burns debt.
- **Write-off.** `writeOffDebt` burns the account's whole debt with nothing transferred in. `totalAssets` falls by the
  amount written off while `totalSupply` is unchanged, so the share price falls for every holder: depositors,
  `CollateralisableBorrowablePool` collateral positions and unclaimed fee shares alike. Apart from rounding, this is
  the only way the share price falls.
- **Supply caps.** `maxMint = MAX_DEPOSIT_SHARES (2^128 - 1) - totalSupply`, and `maxDeposit` is its asset
  equivalent. Fee shares may take the supply above `MAX_DEPOSIT_SHARES` but never above
  `MAX_TOTAL_SHARES = 2^256 - 1 - 1e6`. Past that, fee shares are forfeited to depositors. These bounds stop a pool
  that has been wiped out repeatedly from overflowing its conversions.
- **Redemption cap.** `maxRedeem` (and therefore `maxWithdraw`) is capped at `convertToShares(_idleLiquidity)`.
- **`CollateralisableBorrowablePool` collateral.** `depositCollateral` runs an ordinary ERC-4626 deposit or mint with
  the pool itself as receiver, so the pool holds the shares in escrow, and mints the account the same number of
  `BorrowableCollateralToken`s. The account's collateral is `convertToAssets(collateralToken.balanceOf(account))`,
  rounded down. `withdrawCollateral` burns collateral tokens and redeems the matching escrowed shares, so it is limited
  by idle liquidity like any withdrawal. `seizeCollateral(violator, assets, receiver)` burns
  `previewWithdraw(assets)` collateral tokens, rounded up, and transfers that many escrowed shares to `receiver`. It
  never redeems, so it does not draw on idle liquidity. Deposit and withdrawal requests take exactly one of `assets` or
  `shares`. Seizures take `assets` only.
- **`CollateralisablePool` collateral.** `depositCollateral` pulls `assets` and mints the same amount of
  `ProtectedCollateralToken`. `withdrawCollateral` and `seizeCollateral` burn it and transfer the underlying out.
  Requests must be in `assets` with `shares == 0`. The collateral earns nothing and is never lent.
- **Flash loans.** `flashLoan` lends up to the pool's whole token balance (`maxFlashLoan = balanceOf(pool)`) while
  flash loans are enabled, at zero fee. It does not touch idle liquidity, so the receiver can put the loan through any
  pool operation within the callback. Repayment is pulled from the receiver with `transferFrom` rather than inferred
  from the balance afterwards, because reentrancy is allowed.
- **Decimals.** At initialisation a pool checks that its debt token and collateral token report the same decimals as
  the underlying asset.

#### Expected inputs & caller responsibilities

- ERC-4626 entry points have no slippage or deadline parameters, as the standard defines them. Integrators that need
  protection check the previews in the same transaction.
- Flash loan receivers approve the pool for the repayment before returning from `onFlashLoan`.
- The operator wires each pool to the correct `LendingCore`, debt token, collateral token, fee registry and asset when
  deploying. The pool checks interface support and decimals only.

#### Edge cases & intentional behaviour

- In a `CollateralisableBorrowablePool`, only shares deposited through `LendingCore.depositCollateral` back a loan.
  Shares from a direct ERC-4626 `deposit` are ordinary supply. In a `BorrowablePool`, no position can back a loan.
- Escrowed collateral shares are lent out like any other supply. A `CollateralisableBorrowablePool` collateral
  withdrawal can therefore fail for lack of idle liquidity, but a seizure cannot.
- A liquidator seizing from a `CollateralisableBorrowablePool` receives pool shares, which may not be redeemable at
  once if the pool is fully utilised.
- Underlying sent to a pool outside a pool operation is not counted in idle liquidity or the share price, and cannot
  be borrowed. It can still be flash loaned, since `maxFlashLoan` reads the balance. Pool shares sent to the pool
  itself end up in the escrow balance without matching collateral tokens and are lost.
- During a flash loan callback the pool's balance is lower than its idle liquidity, so an operation that pays out can
  fail on the transfer rather than on the pool's own checks.
- Protected collateral in a `CollateralisablePool` can be flash loaned.
- `maxDeposit`/`maxMint` reflect only the share caps, and `maxRedeem`/`maxWithdraw` only idle liquidity. None of them
  account for hooks such as caps or pauses.
- Pool shares are transferable, and `transfer`/`transferFrom` fire `POOL_TRANSFER` hooks. Seizures, which hand
  escrowed shares to the liquidator, and fee-share mints move shares without firing it. Collateral and debt tokens are
  not transferable, and `approve` reverts on them.

#### Areas of concern (review targets, not known issues)

- Share accounting once the share price is below one, including the virtual shares, `MAX_DEPOSIT_SHARES`, and
  repeated write-offs.
- The `CollateralisableBorrowablePool` escrow: whether the pool's own share balance always covers the outstanding
  `BorrowableCollateralToken` supply through deposits, withdrawals, seizures and write-offs.
- Rounding direction in every conversion, and particularly in `seizeCollateral` and in `collateralOf` as the loan
  evaluator reads it.
- Idle liquidity accounting against the real balance during flash loans and reentrant calls.

### 2.3 Debt Token & Interest Accrual

Files: `src/pool/debt/abstract/DebtToken.sol`, `src/pool/debt/MultiInterestDebtToken.sol`,
`src/pool/lib/InterestMath.sol`, `src/lib/MathUtils.sol`, `src/lib/OrderedAddressArray.sol`

#### Purpose

Each borrowable pool has one `MultiInterestDebtToken`. It records every account's debt, assigns each borrower to an
interest rate model (IRM), and compounds interest. It is a non-transferable ERC-20: `transfer`, `transferFrom` and
`approve` revert, and only its pool can call `accrueInterest`, `updateBorrowRates`, `mint`, `burn` and `syncAccount`.
It reports interest and the part of it retained under the retention rate, but does not split fees or move assets; the
pool does both (see 2.2 and 2.5). Rates come from the IRMs (see 2.4).

#### Mechanics & math

- **IRM buckets.** The token holds up to `MAX_SUPPORTED_IRMS = 64` IRMs, each `ACTIVE` or `DEPRECATED`. Up to
  `MAX_ACTIVE_IRMS = 32` are active, in priority order (index 0 first). Each IRM has its own `storedBorrowIndex`,
  `borrowRate`, `retentionRate` and `totalScaledDebt`. Debt is stored scaled by the account's IRM's index, so the
  ERC-20 balance is scaled debt. `totalScaledDebt` always equals the sum of its accounts' scaled balances, since both
  move by the same integer. `Transfer` events carry scaled amounts.
- **Debt read.** `balanceOf(account) = ceil(scaled * updatedBorrowIndex(irm) / 1e18)`, and
  `totalSupply = sum over supported IRMs of ceil(totalScaledDebt * updatedBorrowIndex / 1e18)`. Both include interest
  accrued up to the current block.
- **Compounding.** `newIndex = ceil(prevIndex * (1e18 + floor(borrowRate / SECONDS_IN_YEAR))^elapsed / 1e18)`, with
  the power computed by `MathUtils.exponentialBySquaring` at 18dp. The index is unchanged when `elapsed` or the rate is
  zero. Every IRM shares one `_lastUpdateTs`.
- **Accrual.** `accrueInterest` moves every supported IRM's index forward to `block.timestamp`, deprecated ones
  included, and returns `accrued = sum(toActualDebt(totalScaledDebt, newIndex) - toActualDebt(totalScaledDebt,
  prevIndex))` and `retained = sum(floor(accrued_irm * retentionRate_irm / 1e18))`. The pool books both immediately,
  since any return value it ignored would be lost.
- **Rate updates.** After each pool operation, `updateBorrowRates(idleLiquidity)` asks every supported IRM for
  `borrowRate(idle, totalDebt, irmDebt)` and `retentionRate(idle, totalDebt, irmDebt)` and stores them. The stored
  rates apply from that moment until the next update, so a rate never applies retroactively. A newly added IRM starts
  at index `1e18` and rates of zero until the next update.
- **Same-block guard.** `mint`, `burn`, `syncAccount` and `updateBorrowRates` revert `BorrowIndexesStale` unless
  `_lastUpdateTs == block.timestamp`. That forces the pool to accrue first, so debt is never created, cleared, moved or
  repriced against a stale index.
- **Scaled conversions and rounding.**
  - `mint`: `scaled = ceil(amount * 1e18 / index)`. The debt read back can exceed `amount` by up to
    `ceil((index - 1) / 1e18)` units.
  - `burn`: `scaled = floor(amount * 1e18 / index)`. This exactly inverts `balanceOf`, so repaying or writing off a
    full balance clears it to zero. A burn smaller than one scaled unit clears nothing.
- **Assignment.** An account with no debt has no IRM. On its first `mint`, it is assigned the highest-priority active
  IRM whose `isApplicable(account)` returns true, or the mint reverts `NoApplicableIrmFound`. After every `mint` and
  every partial `burn`, the account is re-synced. An account whose debt reaches zero is unassigned.
- **Sync.** `_syncAccount` looks up the highest-priority applicable active IRM. If none applies, or it is the current
  IRM, nothing changes, so an account can stay on a deprecated IRM indefinitely. Otherwise the debt is restated as
  `debt = ceil(scaled * oldIndex / 1e18)` and `newScaled = ceil(debt * 1e18 / newIndex)` and moved between buckets.
  Anyone can trigger a sync for any account through `Borrowable.syncAccount`.
- **IRM lifecycle** (`IRM_UPDATER_ROLE`):
  - `addIrm` inserts an IRM at a priority.
  - `deprecateIrm` takes an IRM out of the active list, but it keeps accruing for the accounts already on it.
  - `undeprecateIrm` puts an IRM back at a priority.
  - `setIrmPriorities` reorders all active IRMs at once.
  - `removeIrm` deletes an IRM, active or deprecated, only once its `totalScaledDebt` is zero. Re-adding it later
    starts a fresh index.

#### Expected inputs & caller responsibilities

- The operator keeps at least one active IRM applicable to every account meant to be able to borrow, e.g. one with
  `AlwaysApplicableCondition` at the lowest priority. Otherwise first borrows revert.
- Each IRM added must accept `borrowRate` calls from this debt token. For a `ComposedIRM` that means its
  `borrowRateCaller` is this debt token.
- IRMs and their modules must not call back into the pool. A nested pool operation would recompute rates, and the
  outer `updateBorrowRates` loop would then overwrite them with rates computed from the state read before it.

#### Edge cases & intentional behaviour

- The per-second rate is truncated, so compounding slightly understates continuous accrual. `SECONDS_IN_YEAR` ignores
  leap years.
- Because each balance rounds up individually, the sum of all accounts' `balanceOf` can exceed `totalSupply` by up to
  one unit per borrower.
- Moving an account between IRMs rounds the restated debt up, so a sync, or a partial repay that triggers one, can
  raise the account's debt by up to `ceil((newIndex - 1) / 1e18)` units, where `newIndex` is the new IRM's borrow
  index.
- A deprecated IRM keeps taking new debt from accounts already assigned to it when no active IRM applies to them.
- Assignment is re-evaluated only when the account's debt changes or someone calls `syncAccount`. Between those
  moments an account can sit on an IRM whose condition it no longer meets, or miss one it now qualifies for.
- A borrow index overflows after about 13 years of compounding at 1,000%, and pool debt after about 9 years. Once it
  overflows, accrual reverts and blocks repayment, liquidation and write-off.
- Every pool operation loops over all supported IRMs (accrual, rate update) and, for an account sync, calls
  `isApplicable` on active IRMs until one applies. This is bounded by 64 supported and 32 active IRMs.
- On an account's first borrow its conditions are read twice: once to assign the IRM, once in the follow-up sync.

#### Areas of concern (review targets, not known issues)

- Rounding in the scaled conversions: whether any sequence of mints, burns, syncs and write-offs can break
  `totalScaledDebt == sum(scaledBalanceOf)`, leave an unclearable scaled remainder, or let an account repay less than
  it owes.
- IRM migration: whether an account can move between buckets in a way that avoids interest or shifts it onto other
  borrowers.
- Whether accrual, sync and rate update always happen in the right order on every pool path.

### 2.4 Interest Rate Models

Files: `src/pool/irm/ComposedIRM.sol`, `src/pool/irm/abstract/CappedIRM.sol`,
`src/pool/irm/libraries/IRMConstants.sol`, `src/pool/irm/libraries/borrow-rate/*`,
`src/pool/irm/libraries/condition/*`, `src/pool/irm/libraries/retention-rate/*`,
`src/pool/irm/modules/borrow-rate/AdaptiveCurveBorrowRate.sol`, `src/pool/irm/modules/condition/WhitelistCondition.sol`,
`src/whitelist/abstract/Whitelistable.sol`

#### Purpose

An IRM answers three questions for the debt token (see 2.3): what borrow rate its borrowers pay, what share of their
interest is retained for fees, and which accounts it applies to. `ComposedIRM` is the only `IIRM` implementation. It
combines one module of each kind:

| Kind | Built-in libraries | External modules in scope |
| ---- | ---- | ---- |
| Borrow rate | `FIXED`, `LINEAR`, `PIECEWISE_LINEAR`, `DOUBLE_PIECEWISE_LINEAR`, `POWER`, `YIELD_TRACKING` | `AdaptiveCurveBorrowRate` |
| Retention rate | `FIXED` | none |
| Condition | `ALWAYS_APPLICABLE`, `TOKEN_BALANCE` | `WhitelistCondition` |

Each kind also accepts `EXTERNAL`: an operator-chosen contract implementing `IBorrowRateModule`,
`IRetentionRateModule` or `IConditionModule`. IRMs do not accrue interest or hold funds.

#### Lineage & changes

- `AdaptiveCurveBorrowRate` is adapted from Morpho's `AdaptiveCurveIrm` via Euler's `IRMAdaptiveCurve`, and uses
  Morpho's `ExpLib` (out of scope). As implemented:
  - It is an external module, with its parameters passed in on every call rather than stored.
  - It returns the rate as of the call, not an average over the period since the last call.
  - The target rate adapts over the elapsed period according to the utilisation recorded at the previous call.
  - The target rate is clamped to `[targetRateMin, targetRateMax]` on every call, since the bounds may have changed.
  - Nothing is recorded until the pool has debt, so adaptation starts from the first borrow.

#### Mechanics & math

- **Dispatch.** `ComposedIRM` stores a type and ABI-encoded params for each kind. Setting them (`setBorrowRate`,
  `setRetentionRate`, `setCondition`) runs that module's `isValid(params)` and reverts if it fails. Rates are then
  computed by the matching library, or by a call to the external module.
- **Caps.** `CappedIRM` caps every borrow rate at `MAX_BORROW_RATE = 10e18` (1,000%) and every retention rate at
  `MAX_RETENTION_RATE = 1e18` (100%) on the way out, whatever the module returns. The built-in `isValid` checks also
  reject configurations whose maximum attainable rate exceeds these caps.
- **State.** `borrowRate` may update state and is callable only by the `borrowRateCaller` set at initialisation (the
  debt token). `previewBorrowRate`, `retentionRate` and `isApplicable` are views anyone can call. Only an `EXTERNAL`
  borrow rate module can keep state; every built-in type returns its preview. `previewBorrowRate` returns the rate the
  next update would store, not the rate currently stored.
- **Utilisation.** Every built-in curve uses `u = floor(totalDebt * 1e18 / (idleLiquidity + totalDebt))`, which is zero
  when the pool is empty. Utilisation is pool-wide: an IRM's own debt (`totalIrmDebt`) is passed on but ignored by
  every in-scope module.
- **Borrow-rate curves** (all at 18dp):
  - `FIXED`: `rate`.
  - `LINEAR`: `base + u * slope`.
  - `PIECEWISE_LINEAR`: `base + slope1 * u / uOpt` up to `uOpt`, then
    `base + slope1 + slope2 * (u - uOpt) / (1 - uOpt)`.
  - `DOUBLE_PIECEWISE_LINEAR`: the same with two kinks, at `u1 < u2`.
  - `POWER`: `base + slope * u^exponent`, with `1 < exponent <= 10`, rounded down at each step.
  - `YIELD_TRACKING`: flat at a target rate up to `uOpt`, then rising linearly by `slope` to full utilisation. The
    target is `max(clamp(apr, aprMin, aprMax) - spread, 0)`, where `apr` is read from an `IYieldAdapter` (see 2.6) over
    `window`. A non-positive APR is treated as `aprMin`. `fallbackTarget` replaces the target when the adapter has
    never reported (`updatedAt == 0`) or its value is older than `staleAfter`. A negative `spread` adds a premium.
  - `AdaptiveCurveBorrowRate`: `err = (u - uOpt) / (1 - uOpt)` above the optimum, `(u - uOpt) / uOpt` below it. The
    target rate adapts as `target = clamp(lastTarget * exp(adjustmentSpeed * lastErr * elapsed), targetRateMin,
    targetRateMax)`, starting from `initialTargetRate`. The rate is `target * (1 + (curveMultiplier - 1) * err)` above
    the optimum and `target * (1 + (1 - 1 / curveMultiplier) * err)` below it. `isValid` bounds `targetRateMin >= 0.1%`,
    `curveMultiplier` within `[1.01, 100]`, `adjustmentSpeed` within `[2, 1,000]` per year, and
    `targetRateMax * curveMultiplier <= 1,000%`.
- **Retention.** `FIXED` returns a configured rate of at most 100%.
- **Conditions.** `ALWAYS_APPLICABLE` is true for everyone. `TOKEN_BALANCE` is true when
  `IBalanceOf(token).balanceOf(account) >= minimumBalance`, where the token can be any contract with
  `balanceOf(address)`, including an ERC-721 or the pool's own debt token. `WhitelistCondition` is true for accounts
  that `WHITELIST_CONFIG_ROLE` has whitelisted.
- **Timing.** The debt token stores the rates an IRM returns at the end of each pool operation, and they apply until
  the next one. A configuration change therefore applies from the next pool operation or `syncInterestRate`, and a
  condition change applies to an account from its next sync.
- **External modules.** Params are `abi.encode(module, moduleParams)`. `isValid` requires at least 96 bytes, ERC-165
  support for the module interface, and `module.isValid(moduleParams)`. `borrowRate` is a state-changing call;
  `previewBorrowRate`, `retentionRate` and `isApplicable` are static calls.

#### Expected inputs & caller responsibilities

- Each `ComposedIRM` serves one debt token, its `borrowRateCaller`. An `AdaptiveCurveBorrowRate` serves one
  `ComposedIRM`, its own `borrowRateCaller`. Neither is shared, since their state belongs to one pool.
- The operator chooses parameters that make sense for the asset, within the ranges `isValid` accepts. Examples: a
  `YIELD_TRACKING` window the adapter supports and a `staleAfter` matching how often it is poked, or `aprMin`/`aprMax`
  and `spread` with the intended sign.
- External modules are chosen by the operator and trusted. They must not revert, must not consume unbounded gas, and
  must not call back into the pool.

#### Edge cases & intentional behaviour

- `aprMin`/`aprMax` bound only the adapter's APR, before the spread, so a `YIELD_TRACKING` target can fall outside
  them. With a negative spread it can exceed `aprMax`.
- An adapter value with `updatedAt` in the future is treated as fresh.
- Switching an IRM away from an `AdaptiveCurveBorrowRate` and back later resumes from its old recorded state. The
  elapsed time is then applied at the old recorded utilisation.
- A `TOKEN_BALANCE` condition reads the balance at one instant. Anyone who can move the balance (transfers, flash
  loans, repaying someone's debt) can change which IRM applies, as of the account's next sync.
- An adapter or external module that reverts makes every pool operation that recomputes rates revert, and a reverting
  condition module or token does the same to every account sync. Accrual uses the stored rates, so share transfers,
  flash loans and fee claims still work.
- `isValid` runs only when parameters are set. An external module whose behaviour changes later is not rechecked.

#### Areas of concern (review targets, not known issues)

- `AdaptiveCurveBorrowRate` arithmetic: signed casts, `err` normalisation, overflow bounds and clamping, compared with
  the reference.
- Whether any valid configuration can return a rate the caps do not bound, or make `borrowRate` revert for some
  reachable `(idleLiquidity, totalDebt)`.
- Whether the `YIELD_TRACKING` staleness, fallback and spread logic always produces the documented target.

### 2.5 Fees

Files: `src/onlend-managed/fees/OnlendFeeRegistry.sol`, `src/pool/lib/FeeConstants.sol`, and the fee functions of
`src/pool/abstract/Borrowable.sol` (`_accrueInterest`, `_feeShares`, `_pendingFeeShares`, `claimFeeShares`) and
`src/pool/lib/InterestMath.sol` (`calcFees`)

#### Purpose

Interest accrued in a borrowable pool is split three ways: depositors, the operator and Onlend. The IRMs decide the
retained part (see 2.4). `OnlendFeeRegistry` decides Onlend's cut. It is deployed once by Onlend and shared by every
pool in every lending app, with a default configuration and optional per-pool overrides. Both fees are paid as pool
shares rather than underlying, so they earn the deposit rate and bear write-off losses like any other share.

#### Mechanics & math

- **Split.** For interest `A` accrued since the last accrual, of which `R` is retained (the per-IRM sum of
  `floor(A_irm * retentionRate_irm / 1e18)`):
  - `fixedFee = floor(A * fixedFeeBps / 1e4)`
  - `cappedR = min(R, A - fixedFee)`
  - `splitFee = floor(cappedR * splitFeeBps / 1e4)`
  - `onlendFee = fixedFee + splitFee`
  - `operatorFee = cappedR - splitFee`
  - depositors receive `A - onlendFee - operatorFee` through the share price.

  The fixed fee is taken on top of the retention, from depositors. The split fee is taken out of the retention, from
  the operator. When retention plus the fixed fee exceed 100%, the shortfall comes out of the operator's cut.
- **Conversion to shares.** Each fee is converted with `ShareMath.toShares(fee, S, T - operatorFee - onlendFee,
  Floor)`. Here `S` is the supply already issued (held balances plus stored fee shares), and `T` is `totalAssets()`
  after accrual, which already includes both fees as debt. Pricing both fees against the assets the existing shares
  are entitled to means neither fee dilutes the other, and depositors keep the rounding remainder. If the fee shares
  would push the supply past `MAX_TOTAL_SHARES`, both fees are forfeited to depositors (`ShareMath.sharesFit`).
- **Booking.** `_accrueInterest` adds the fee shares to `_storedOperatorFeeShares` and `_storedOnlendFeeShares`.
  `totalSupply()` also counts fee shares on interest pending since the last pool operation, computed in the same way,
  so a pending fee and the same fee once booked buy the same number of shares.
- **Configuration timing.** The pool reads `feeConfig(pool)` from the registry at every rate update and stores it, so
  a registry change applies from that pool's next operation and never to interest already accruing.
- **Claim.** `claimFeeShares()` is permissionless. It accrues, then mints both stored balances as ERC-20 pool shares:
  the operator's to the pool's `operatorFeeRecipient`, Onlend's to the registry's `feeRecipient()` at claim time. It
  reverts `ZeroAmount` when both are zero. `totalSupply` is unchanged by the claim, since the shares were already
  counted. Recipients redeem like any other holder, subject to idle liquidity.
- **Registry.** `FEE_CONFIG_ROLE` sets the default configuration, per-pool overrides (`setPoolFeeConfigs`,
  `removePoolFeeConfigs`) and the fee recipient. Each fee must be at most `MAX_FEE_BPS = 10,000`. The recipient cannot
  be the zero address.

#### Expected inputs & caller responsibilities

- The registry is trusted: pools use its configuration and recipient without further bounds checks, and a reverting
  registry would block every pool operation that recomputes rates, as well as fee claims.
- The operator sets a recipient that can hold pool shares. `setOperatorFeeRecipient` (`OPERATOR_FEE_CONFIG_ROLE`)
  rejects the zero address, and a new recipient also receives fees already accrued but not yet claimed.

#### Edge cases & intentional behaviour

- `totalSupply` exceeds the sum of `balanceOf` by the unclaimed fee shares.
- `claimFeeShares` accrues interest but does not recompute rates.
- Both fees are always claimed together, so a hook that blocks one blocks both.
- Fee amounts round down, and fee shares round down again. The remainder stays with depositors.
- A per-pool override can be set for any address. The registry does not check that it is a pool.
- Nothing stops someone avoiding the Onlend fee, e.g. by cloning an implementation directly instead of through the
  factories, and this is accepted.

#### Areas of concern (review targets, not known issues)

- Fee share pricing: whether booking fee shares can ever move the share price for depositors by more than rounding,
  or let one fee dilute the other.
- Whether pending and booked fee shares always agree, so that `totalSupply()`, `convertTo*` and the previews match what
  an operation will actually do.

### 2.6 Yield Adapters

Files: `src/onlend-managed/yield/FeedYieldAdapter.sol`, `src/onlend-managed/yield/IndexYieldAdapter.sol`

#### Purpose

A yield adapter reports an external APR for `YieldTrackingBorrowRate` (see 2.4) to track. An example is a pool lending
an LST that charges borrowers the staking yield. Adapters are deployed by Onlend, one per source, and shared by every
lending app that tracks that source. They are immutable, with no roles and no admin. Each implements
`apr(window) -> (int256 apr, uint256 updatedAt)`, where `updatedAt == 0` means no APR is available, and
`isValidWindow(window)`.

#### Mechanics & math

- **`FeedYieldAdapter`.** Reads `latestRoundData()` from an `AggregatorV3`-style feed whose answer is the APR itself,
  with `APR_DECIMALS` fixed at deployment. It rescales the answer to 18dp, rounding toward zero, and returns the
  feed's `updatedAt` unchanged. `roundId`, `startedAt` and `answeredInRound` are ignored. The only valid window is
  `0`, since the publisher has already measured the APR. The constructor reads the feed once, so deployment fails on a
  broken feed. Later feed reverts bubble up.
- **`IndexYieldAdapter`.** Records checkpoints of an on-chain index that grows with yield, e.g. an ERC-4626 vault's
  `convertToAssets(1e30)`, wstETH's `stEthPerToken`, or Aave's `getReserveNormalizedIncome`. The index is read by a
  static call to `TARGET` with fixed `callData`, and must fit in `uint128` and be non-zero.
  - `poke()` is permissionless. It records `(uint48 timestamp, uint128 index)` into a ring buffer of fixed `capacity`
    at most once per `MIN_SPACING`, and returns `false` without reading the source when called too early.
  - Valid windows run from `MIN_SPACING` to `(capacity - 1) * MIN_SPACING`, the shortest span a full buffer covers.
  - `apr(window)` takes the newest checkpoint and binary-searches for the newest older checkpoint at or before
    `newest.timestamp - window`. It returns `apr = (newIndex - oldIndex) * 1e18 * SECONDS_IN_YEAR / (oldIndex * (newTs -
    oldTs))`, a simple annualised growth rate rounded toward zero, with `updatedAt = newTs`. It returns `(0, 0)` while
    no checkpoint is old enough, and never reverts or reads the source.
  - The constructor records the first checkpoint, so deployment fails on a source that cannot be read.

#### Expected inputs & caller responsibilities

- Each `IYieldAdapter` call must have its `window` accepted by `isValidWindow`. `YieldTrackingBorrowRate.isValid`
  checks this when the parameters are set.
- Someone must call `IndexYieldAdapter.poke` often enough for the APR to stay within the borrow rate's `staleAfter`.
  The keeper is expected to be the operator.
- The operator chooses sources that suit the adapter. For a feed: a trusted publisher that reports an APR (not an APY
  or a price) in stable units. For an index: one that cannot be spiked by donations or reward drops within the window,
  that is consistent whenever it can be read (no read-only reentrancy), and that has enough precision for growth over
  one `MIN_SPACING` to register. The operator also chooses a window long enough that a short-lived spike cannot move
  the rate much.

#### Edge cases & intentional behaviour

- The APR can be negative if the source lost value. `YieldTrackingBorrowRate` treats a non-positive APR as `aprMin`.
- An `IndexYieldAdapter` APR is only as fresh as the last `poke`. A source that starts reverting stops new
  checkpoints, but the recorded history stays readable until the borrow rate treats it as stale.
- A spike in the index, such as a donation, is reported as yield until it leaves the window.
- A feed that later changes its decimals or units is misreported until a new adapter replaces this one.
- `FeedYieldAdapter` passes the feed's `updatedAt` through unchanged, so a feed that reports 0 for an incomplete round
  reads as no APR to `YieldTrackingBorrowRate`.

#### Areas of concern (review targets, not known issues)

- The `IndexYieldAdapter` ring buffer and binary search: whether `apr(window)` always measures across at least
  `window` and never reads an overwritten or unrecorded slot.
- Whether anyone can manipulate a reported APR, by poke timing or otherwise, beyond what the source itself allows.

### 2.7 Loan Evaluators

Files: `src/loan/FactorLoanEvaluator.sol`, `src/loan/NoCollateralLoanEvaluator.sol`,
`src/oracle-consumer/abstract/OracleConsumer.sol`

#### Purpose

A loan evaluator turns a loan, as built by `LendingCore.loanOf`, into a health figure. From that it answers whether the
loan is healthy (checked after `withdrawCollateral` and `borrow`) and whether it is liquidatable (checked by
`liquidate`). The `ILoanEvaluator` interface requires:
- health is monotonic: adding collateral or reducing debt never lowers it, never makes a healthy loan unhealthy, and
  never makes a loan liquidatable;
- a healthy loan is never liquidatable;
- a loan with no borrows has health `type(uint256).max` and is healthy;
- health is 18dp, with the solvency boundary at `1e18`.

Evaluators value positions but never move them. `OracleConsumer` is the shared base that holds the oracle and converts
underlying amounts into the oracle's numeraire. `TargetHealthLiquidationEngine` uses it too (see 2.8).

#### Mechanics & math

- **Valuation (`OracleConsumer`).** `value(pool, amount) = amount * price / 10^assetDecimals`, where
  `oracle.getPrice(pool)` returns `(price, assetDecimals)`. The price is the value of one whole unit at 18dp. The caller
  picks the rounding direction. `ORACLE_UPDATER_ROLE` can swap the oracle for any contract that supports `IOracle`,
  and the oracle can never be unset.
- **`FactorLoanEvaluator`.** Each pool must be added with a `collateralFactor` (4dp, at most `1e4`) and a
  `borrowFactor` (4dp, at least `1e4`, `uint32`, so it can be raised high to force liquidations in a deprecated pool).
  Every rounding goes against the borrower:
  - `effectiveCollateral = sum(floor(floor(value(col)) * collateralFactor / 1e4))`
  - `effectiveBorrow = sum(ceil(ceil(value(bor)) * borrowFactor / 1e4))`
  - `health = floor(effectiveCollateral * 1e18 / effectiveBorrow)`, or `type(uint256).max` when there are no borrows
    or every borrowed asset is priced at zero
  - healthy when `health >= minHealthFactor`, which is at least `1e18`. Liquidatable when `health < 1e18`. The gap
    between the two is the safety margin.
- **Configuration** (`FACTOR_CONFIG_ROLE`): `addPool` (once per pool), `updateCollateralFactor`,
  `updateBorrowFactor` and `updateMinHealthFactor`. A pool cannot be removed. All changes apply immediately to every
  loan.
- **`NoCollateralLoanEvaluator`.** Stateless. Every loan is healthy and never liquidatable, with health
  `type(uint256).max`. It is meant for lending apps that require no collateral, paired with
  `DisabledLiquidationEngine` and a `WhitelistHookReceiver` restricting who may borrow. Borrowers are trusted to repay.

#### Expected inputs & caller responsibilities

- Every pool listed in the `LendingCore` must be added to the evaluator, and priced by its oracle, before it is
  listed. `FactorLoanEvaluator` reverts `PoolUnknown` rather than value an unknown pool, so a listed pool missing here
  makes every evaluation of a loan holding it revert.
- The oracle must return prices in the format above, with `assetDecimals` matching the pool's asset.
- The evaluator and the liquidation engine must be configured consistently: the same oracle, and bonuses small enough
  for the factors used (see 2.8).

#### Edge cases & intentional behaviour

- `FactorLoanEvaluator` prices every position of a loan, collateral included, even when it has no borrows. A
  reverting price therefore blocks withdrawals, borrows and liquidations for every loan holding that pool.
- A zero price is accepted and values the position at zero.
- A `collateralFactor` of zero is allowed. The pool's collateral then counts for nothing.
- Lowering a collateral factor, raising a borrow factor or switching the oracle can make existing loans liquidatable
  at once.
- Under `NoCollateralLoanEvaluator` no loan can ever be liquidated, so debt can only be cleared by repayment.

#### Areas of concern (review targets, not known issues)

- Whether `FactorLoanEvaluator` keeps the monotonicity `LendingCore` relies on in every reachable case, including a
  `CollateralisableBorrowablePool` used for both collateral and borrow, where `collateralOf` is a share conversion that
  rounds down.
- Rounding in `getLoanHealth` near the `1e18` boundary and at `minHealthFactor`.

### 2.8 Liquidation Engines

Files: `src/liquidation/TargetHealthLiquidationEngine.sol`, `src/liquidation/FullLiquidationEngine.sol`,
`src/liquidation/DisabledLiquidationEngine.sol`, `src/lib/LoanPositionLib.sol`

#### Purpose

`LendingCore.liquidate` checks that a loan is liquidatable, then asks the engine which collateral to seize and which
borrows to repay (see 2.1). An engine only computes or validates those amounts. It moves no funds and changes no state.
`ILiquidationEngine` requires every engine that permits liquidation to uphold three properties:

1. **Rounding favours the pool.** Every rounding runs against the liquidator, and no non-zero collateral is released
   against a repayment valued at zero.
2. **Close-out stays reachable.** While a loan is liquidatable, some sequence of requests must close out one side of
   it, repaying all of its debt or seizing all of its collateral. Closing out must never depend on a health the loan
   cannot reach.
3. **A newly liquidatable loan can be closed out without bad debt.** This depends on the engine being configured
   consistently with the loan evaluator.

The three engines:

| Engine | Liquidation | Liquidator chooses | Bonus |
| ---- | ---- | ---- | ---- |
| `TargetHealthLiquidationEngine` | partial, bounded by a target health | which borrows to repay (maximums) and which collateral to seize (exact) | per collateral, ramping with health |
| `FullLiquidationEngine` | whole loan only | nothing; it sets bounds on what it pays and receives | all collateral left after the debt |
| `DisabledLiquidationEngine` | none; always reverts | n/a | n/a |

#### Mechanics & math: `TargetHealthLiquidationEngine`

The engine validates the liquidator's request instead of sizing the liquidation, so the search for the most profitable
liquidation stays off-chain. It values positions with its own oracle (`OracleConsumer`, see 2.7) and measures health
with the evaluator `LendingCore` passes in.

- **Resolving the request.**
  - `reqCols` amounts are exact. `type(uint256).max` means the whole position, and anything above what the loan holds
    reverts `InsufficientCollateral`. A pool the loan does not hold counts as a position of zero, so `max` resolves to
    zero and any other non-zero amount reverts.
  - `reqBors` amounts are maximums, capped at what the loan owes. A pool the loan does not owe resolves to zero.
  - At least one repayment must be non-zero (`NoRepayment`), and duplicate pools revert.
  - The engine returns one entry per request, in request order, including zero amounts.
- **Bonus.** Each collateral has `minBonus <= maxBonus` (4dp). With pre-liquidation health `h`, the bonus is
  `minBonus` when `h >= rampStart`, `maxBonus` when `h <= rampEnd`, and linear in between, rounded down.
  `rampEnd < rampStart <= 1e18`.
- **Rule 1, entitlement.** `sum(ceil(ceil(value(seize_i)) * 1e4 / (1e4 + bonus_i))) <= sum(floor(value(repay_j)))`.
  Each unit of value repaid entitles the liquidator to `1 + bonus` units of collateral from the pool being seized.
  Claiming less than the entitlement is allowed, and the remainder is forfeited to the violator.
- **Rule 2, close-out.** If the liquidation repays every borrow, the total repaid value must be at most
  `closeOutThreshold`. A larger loan must first be reduced by partial liquidations.
- **Rule 3, target health.** Otherwise, `loanEvaluator.getLoanHealth(loanAfter)` must be at most
  `targetHealthFactor`, where `targetHealthFactor >= 1e18`. This is what bounds the size of a partial liquidation.
- **Rule 4, dust.** If the liquidation leaves both borrows and collateral, each must be worth at least
  `minLeftoverValue`, valued rounding down. `minLeftoverValue == 0` disables this rule.
  `closeOutThreshold > minLeftoverValue` is enforced, so partial liquidations can always bring a loan down to a size a
  close-out accepts.
- **Seizing every collateral** while borrows remain is bound by the target health rule, which a loan with no
  collateral always satisfies, and exempt from the dust rule. `LendingCore` then writes off the remaining debt if
  socialisation is enabled.
- **Configuration** (`LIQUIDATION_CONFIG_ROLE`): `updateTargetHealthFactor`, `updateBonusRamp`,
  `updateMinLeftoverValue`, `updateCloseOutThreshold`, `addPool` (once per collateral) and `updatePoolBonuses`. A
  collateral that has not been added cannot be seized. All changes apply immediately.

#### Mechanics & math: `FullLiquidationEngine`

Stateless. It always returns the loan's own positions, so every collateral is seized and every borrow repaid in full.
`reqCols` amounts are minimums the loan must still hold, and `reqBors` amounts are maximums the debt must not exceed.
Every borrow the loan owes must be named. The checks are one-sided so a pending liquidation cannot be blocked by dust.
A collateral deposited after the request was made is simply seized too, and a borrow repaid since then is ignored. The
evaluator and `health` are unused.

#### Expected inputs & caller responsibilities

- Liquidators size `TargetHealthLiquidationEngine` requests off-chain against current prices, using `type(uint256).max`
  to name whole positions, so their request survives state changes between submission and inclusion.
- The operator keeps the engine consistent with the evaluator: the same oracle, an evaluator whose health is 18dp with
  its solvency boundary at `1e18`, and every collateral added to both. Bonuses must be small enough that a loan at the
  solvency boundary can be closed out without bad debt. For `FactorLoanEvaluator`, which values debt at par, that means
  `collateralFactor * (1 + maxBonus) < 1` for every collateral. Otherwise anyone can borrow to their limit and
  liquidate themselves at a profit once the loan tips over.
- The operator sets `closeOutThreshold` with headroom above `minLeftoverValue`, e.g. twice it, so a loan left at the
  dust floor can still be closed out after prices move.

#### Edge cases & intentional behaviour

- Target health is measured on the loan as the engine projects it, not as the pools settle it. The two can differ by
  pool rounding when converting to shares.
- A liquidation can lower health. Once a loan's collateral is worth less than `1 + bonus` times its debt, every
  liquidation does, and the target health rule no longer bounds it. Small liquidations can also lower health through
  rounding.
- The liquidator can choose which collateral to seize and which to leave. By seizing every collateral but leaving some
  borrows, they also choose which pools carry a write-off.
- With a low `minLeftoverValue`, liquidating what remains may be unprofitable, so nobody liquidates it and bad debt is
  never socialised. A user can also open a loan small enough that it is never worth liquidating.
- A violator can raise a liquidator's gas by spreading dust across many pools. For `FullLiquidationEngine` the dust is
  handed to the liquidator.
- `FullLiquidationEngine` gives a liquidator no incentive to close a loan already in bad debt.
- A liquidator can repay a tiny amount of a loan with no collateral left, which triggers the write-off when
  socialisation is enabled.

#### Areas of concern (review targets, not known issues)

- Whether the `TargetHealthLiquidationEngine` rules can be satisfied in a way that pays the liquidator more than the
  bonus ruling at the loan's health, e.g. through rounding, zero-amount entries, or positions in pools the loan does
  not hold.
- Whether the three `ILiquidationEngine` properties hold under every configuration the setters accept, or only some.
- Interaction between the projected `loanAfter` and what the pools actually settle, especially for
  `CollateralisableBorrowablePool` seizures, which round shares up.

### 2.9 Hooks

Files: `src/hooks/abstract/Hookable.sol`, `src/hooks/lib/ActionLib.sol`, `src/hooks/MultiHookReceiver.sol`,
`src/hooks/modules/PauseHookReceiver.sol`, `src/hooks/modules/WhitelistHookReceiver.sol`,
`src/hooks/modules/abstract/CapsHookReceiver.sol`, `src/hooks/modules/NominalCapsHookReceiver.sol`,
`src/hooks/modules/UsdCapsHookReceiver.sol`, `src/whitelist/abstract/Whitelistable.sol`

#### Purpose

Hooks let an operator add policy around user actions without changing the core contracts: pausing, whitelisting and
caps. `LendingCore` and every pool inherit `Hookable` and call a single hook receiver before and after each action
whose bit is enabled. Receivers can only revert. They cannot change amounts or state in the caller. The usual setup is
a per-pool `MultiHookReceiver` that fans out to the built-in receivers. Hooks are optional: with no receiver set,
nothing fires.

#### Mechanics

- **Firing.** `_fireHook(phase, action, data)` returns early if no receiver is set or the action's bit is off in that
  phase's bitmap. Otherwise it calls `receiver.onHook(address(this), phase, action, data)`. A revert bubbles up and
  aborts the whole action. There is no `try/catch` and no gas limit. `HOOK_UPDATER_ROLE` sets the receiver, which must
  support `IHookReceiver` or be the zero address, and the two bitmaps.
- **Actions** (`ActionLib`, each the bit position in a bitmap, append-only):
  - `LendingCore`: 1 `LC_DEPOSIT_COLLATERAL`, 2 `LC_WITHDRAW_COLLATERAL`, 3 `LC_BORROW`, 4 `LC_REPAY`, 5 `LC_LIQUIDATE`
  - pool, called from `LendingCore`: 16 `POOL_DEPOSIT_COLLATERAL`, 17 `POOL_WITHDRAW_COLLATERAL`,
    18 `POOL_SEIZE_COLLATERAL`, 19 `POOL_BORROW`, 20 `POOL_REPAY`, 21 `POOL_WRITE_OFF_DEBT`
  - pool, called directly: 32 `POOL_DEPOSIT`, 33 `POOL_MINT`, 34 `POOL_WITHDRAW`, 35 `POOL_REDEEM`, 36 `POOL_TRANSFER`,
    37 `POOL_FLASH_LOAN`, 38 `POOL_SYNC_ACCOUNT`, 39 `POOL_CLAIM_FEE_SHARES`
- **Hook data.** Hook data opens with `account` (whose position changes), `counterparty` (who pays in or receives) and
  `initiator` (who called), each ABI-encoded as one word. `ActionLib` documents where an action departs from this. A
  `BEFORE` hook carries the request and an `AFTER` hook carries the resolved amounts.
- **Nesting.** A `LendingCore` action fires its own hooks around the pool call, and the pool fires its own inside, so
  the order is `LC BEFORE → POOL BEFORE → POOL AFTER → LC AFTER`. A liquidation fires pool hooks for each repay, seize
  and write-off.
- **`MultiHookReceiver`.** Holds an ordered list of receivers per `(phase, action)`, set by
  `HOOK_RECEIVERS_UPDATER_ROLE`, and calls each one in turn. Only `HOOK_CALLER_ROLE` (the hookable contracts) can call
  `onHook`, and the `hookSource` they pass is forwarded unchanged so receivers can be nested.
- **`PauseHookReceiver`.** `BEFORE` only. Keeps a bitmap of paused actions per `hookSource`, plus one under
  `ALL_SOURCES` (`address(0)`) that applies to every source. `PAUSE_CONFIG_ROLE` pauses and `UNPAUSE_CONFIG_ROLE`
  unpauses, separately so that pausing can sit with a fast key. Any action can be paused, including those that reduce
  risk.
- **`WhitelistHookReceiver`.** `BEFORE` only. Checks that the party taking on a position is whitelisted: the `account`
  for `LC_DEPOSIT_COLLATERAL`, `LC_BORROW`, `POOL_DEPOSIT_COLLATERAL`, `POOL_BORROW`, `POOL_DEPOSIT` and `POOL_MINT`,
  and the `counterparty` for `LC_LIQUIDATE` (the liquidator), `POOL_SEIZE_COLLATERAL` (the receiver) and
  `POOL_TRANSFER` (the recipient). Any other action reverts `UnsupportedAction`. Funds leaving a pool are not checked.
- **`CapsHookReceiver`.** `AFTER` only. After the action, compares the pool's aggregate total with the configured cap
  for that pool. `POOL_DEPOSIT` and `POOL_MINT` check the supply cap against `totalAssets()`. `POOL_BORROW` checks the
  borrow cap against `totalDebt()`. `POOL_DEPOSIT_COLLATERAL` checks both the supply cap against `totalAssets()` and
  the collateral cap against `totalCollateral()`. Any other action reverts `UnsupportedAction`, and a pool with no cap
  of that type passes.
  `NominalCapsHookReceiver` compares in underlying units, and `UsdCapsHookReceiver` in the oracle numeraire, rounded
  up. `CAPS_CONFIG_ROLE` adds, updates and removes caps.
- The pause, whitelist and caps receivers are views anyone can call, since they change no state. They trust the
  `hookSource` they are given.

#### Expected inputs & caller responsibilities

- The operator enables each receiver only for the actions and phase it supports. Wiring one to an unsupported action
  or phase makes that action revert, e.g. `PauseHookReceiver` on an `AFTER` hook.
- Caps and whitelists only bind the actions whose bits are enabled. For example, a supply cap enabled on
  `POOL_DEPOSIT` but not `POOL_MINT` can be exceeded by minting.
- The operator grants `HOOK_CALLER_ROLE` on a `MultiHookReceiver` only to contracts that pass their own address as
  `hookSource`, and keeps receiver lists free of cycles and within gas limits. Nothing on-chain checks either.
- A receiver configured by the operator is trusted. It runs mid-operation, before state is final in the `BEFORE`
  phase, and must not reenter the protocol.

#### Edge cases & intentional behaviour

- Any receiver can block any action it is enabled for, including repayments and liquidations. Pausing can leave
  borrowers unable to avoid liquidation.
- A collateral cap or supply cap can stop a borrower adding collateral to a loan that is being liquidated.
- Caps can be set below current exposure. Actions that raise exposure then revert until it falls back under the cap.
- `max*` ERC-4626 views ignore hooks, so `maxDeposit` can report room a cap will reject.
- `UsdCapsHookReceiver` prices on every capped action, so a reverting price blocks those actions.

#### Areas of concern (review targets, not known issues)

- Whether hook data always matches the `account`/`counterparty`/`initiator` layout `ActionLib` documents, since
  `WhitelistHookReceiver` decodes fixed positions from it.
- Whether any action that should be gated can bypass its hook, e.g. by reaching the same state change through a
  different entry point whose bit is not checked.

## 3. Deployment Environment

### 3.1 Supported Chains

The same contracts are deployed on EVM chains, L1 and L2, that support the Cancun hard fork or later. `LendingCore`'s
reentrancy guard uses transient storage (EIP-1153), and the code is compiled with Solidity `0.8.34` and
`evm_version = prague`, so it uses `PUSH0`, `MCOPY`, `TLOAD` and `TSTORE`. Chains without these opcodes are not
supported. Assume a public mempool, so transactions can be front-run, unless a finding depends on a specific chain's
ordering.

### 3.2 Tokens

Each pool holds one standard ERC-20 with 6 to 18 decimals, chosen by the operator who deploys the lending app.
Non-standard tokens are not supported: fee-on-transfer, rebasing in either direction, ERC-777 or other transfer hooks,
tokens whose behaviour can change through an upgrade, and decimals outside 6–18. Issuer blocklists, pausing and
freezing (e.g. USDC, USDT) are covered under Issuer freezing in 6.1. Native ETH is not supported directly; use WETH.
Users are expected to check an app's tokens before depositing.

### 3.3 External Integrations & Dependencies

All external integrations below are treated as trusted to work correctly. The operator chooses them per lending app,
except the yield sources, which Onlend chooses when deploying an adapter.

- **Price feeds** (`AggregatorV3`-style, e.g. Chainlink, and L2 sequencer uptime feeds) are read through `NodeOracle`
  and `NodeManager` (out of scope) and used by `FactorLoanEvaluator`, `TargetHealthLiquidationEngine` and
  `UsdCapsHookReceiver` to value positions. In-scope consumers use the price as returned; freshness, staleness and L2
  sequencer checks are the job of the node graph (out of scope), configured by the operator.
- **ERC-4626 vaults** are priced by share price through `VaultSharePriceNode` (out of scope).
- **Yield sources** are read by the yield adapters (see 2.6) to drive `YieldTrackingBorrowRate`: off-chain APR feeds
  through `FeedYieldAdapter`, and on-chain indexes such as ERC-4626 `convertToAssets`, wstETH's `stEthPerToken` or
  Aave's `getReserveNormalizedIncome` through `IndexYieldAdapter`.
- **External modules** plugged in by the operator (`EXTERNAL` borrow rate, retention rate and condition modules, and
  custom hook receivers) are trusted by the app that configures them. Their own code is out of scope.
- **OpenZeppelin Contracts** `v5.7.0` (upgradeable and non-upgradeable) provide ERC-20, ERC-4626, access control,
  EIP-712, clones and the math libraries.

## 4. Roles, Permissions & Trust Model

### 4.1 Privileged Roles

Anyone can deploy a lending app, but the operator who does so is **fully trusted**, and so is every role they hold or
grant. Findings that need an operator to misconfigure their own app or act against its users are invalid. Onlend is
also **fully trusted**. Every role below is managed by its contract's `DEFAULT_ADMIN_ROLE`, which only grants and
revokes roles.

Operator roles, per lending app:

| Contract | Role | Can |
| ---- | ---- | ---- |
| `LendingCore` | `POOL_LISTING_ROLE` | list pools (`addPool`), deprecate and reactivate them |
| `LendingCore` | `LOAN_UPDATER_ROLE` | replace the loan evaluator |
| `LendingCore` | `LIQUIDATION_UPDATER_ROLE` | replace the liquidation engine |
| `LendingCore` | `BAD_DEBT_CONFIG_ROLE` | enable or disable bad debt socialisation |
| `LendingCore` | `METADATA_CONFIG_ROLE` | emit app metadata |
| `LendingCore`, every pool | `HOOK_UPDATER_ROLE` | set the hook receiver and bitmaps |
| every pool | `FLASH_LOAN_CONFIG_ROLE` | enable or disable flash loans |
| borrowable pools | `OPERATOR_FEE_CONFIG_ROLE` | set the operator fee recipient |
| `MultiInterestDebtToken` | `IRM_UPDATER_ROLE` | add, deprecate, undeprecate, remove and reorder IRMs |
| `ComposedIRM` | `BORROW_RATE_UPDATER_ROLE`, `RETENTION_RATE_UPDATER_ROLE`, `CONDITION_UPDATER_ROLE` | replace that module's type and parameters |
| `FactorLoanEvaluator` | `FACTOR_CONFIG_ROLE` | add pools, set factors and `minHealthFactor` |
| `TargetHealthLiquidationEngine` | `LIQUIDATION_CONFIG_ROLE` | add collaterals, set bonuses, the ramp, target health, `minLeftoverValue` and `closeOutThreshold` |
| `FactorLoanEvaluator`, `TargetHealthLiquidationEngine`, `UsdCapsHookReceiver` | `ORACLE_UPDATER_ROLE` | replace the oracle |
| `MultiHookReceiver` | `HOOK_RECEIVERS_UPDATER_ROLE` | set the receiver list per phase and action |
| `MultiHookReceiver` | `HOOK_CALLER_ROLE` | call `onHook`; held by the app's hookable contracts, trusted to pass their own address as `hookSource` |
| `PauseHookReceiver` | `PAUSE_CONFIG_ROLE` / `UNPAUSE_CONFIG_ROLE` | pause / unpause any action, per source or for all sources |
| `WhitelistHookReceiver`, `WhitelistCondition` | `WHITELIST_CONFIG_ROLE` | add and remove whitelisted accounts |
| `NominalCapsHookReceiver`, `UsdCapsHookReceiver` | `CAPS_CONFIG_ROLE` | add, update and remove caps |

Onlend roles, shared across all apps:

| Contract | Role | Can |
| ---- | ---- | ---- |
| `OnlendFeeRegistry` | `FEE_CONFIG_ROLE` | set the default and per-pool fees (each up to 100% of interest) and the Onlend fee recipient |
| `FeedYieldAdapter`, `IndexYieldAdapter` | none | immutable once deployed |

Contract bindings set once at initialisation, not roles: a pool accepts loan operations only from its `LendingCore`.
Debt and collateral tokens accept `mint`/`burn` only from their pool. `ComposedIRM.borrowRate` and
`AdaptiveCurveBorrowRate.borrowRate` accept calls only from their `borrowRateCaller`.

**Upgrade authority: none.** Every app contract is an EIP-1167 clone of a fixed implementation, created through
factories that cannot be upgraded. `OnlendFeeRegistry` and the yield adapters are plain deployments. No contract can
be upgraded or migrated, and there is no rescue path for funds stuck by a bug.

### 4.2 Configurable Parameters & Valid Ranges

The ranges below are what the setters enforce. Recommended relationships that the code does not enforce are listed
separately, and an operator is assumed to respect them.

**Enforced ranges**

- `MultiInterestDebtToken`: at most `32` active and `64` supported IRMs. The insertion priority is at most the number
  of active IRMs.
- `ComposedIRM` borrow rate (18dp; `MAX_BORROW_RATE = 10e18`, i.e. 1,000%):
  - `FIXED`: `rate <= 10e18`.
  - `LINEAR`: `base + slope <= 10e18`.
  - `PIECEWISE_LINEAR`: `0 < uOpt < 1e18`, `base + slope1 + slope2 <= 10e18`.
  - `DOUBLE_PIECEWISE_LINEAR`: `0 < u1 < u2 < 1e18`, `base + slope1 + slope2 + slope3 <= 10e18`.
  - `POWER`: `1 < exponent <= 10`, `base + slope <= 10e18`.
  - `YIELD_TRACKING`: `aprMin <= aprMax`, `0 < uOpt < 1e18`,
    `max(aprMax - spread, fallbackTarget) + slope <= 10e18`, and the adapter must accept `window`.
  - `AdaptiveCurveBorrowRate`: `0 < uOpt < 1e18`, `0.1% <= targetRateMin <= initialTargetRate <= targetRateMax`,
    `1.01 <= curveMultiplier <= 100`, `adjustmentSpeed` from 2 to 1,000 per year, and
    `targetRateMax * curveMultiplier <= 10e18`.
- `ComposedIRM` retention rate: `FIXED <= 1e18` (100%).
- `ComposedIRM` condition: `TOKEN_BALANCE` needs `minimumBalance > 0` and a token whose `balanceOf(address)` returns
  one word. `ALWAYS_APPLICABLE` and `WhitelistCondition` take empty params.
- `ComposedIRM` `EXTERNAL` module (any kind): params are `abi.encode(module, moduleParams)`, at least 96 bytes. The
  module must support that kind's interface (`IBorrowRateModule`, `IRetentionRateModule` or `IConditionModule`) via
  ERC-165 and accept `moduleParams` in its own `isValid`.
- `OnlendFeeRegistry`: `fixedFeeBps`, `splitFeeBps <= 10,000`. The fee recipient is not the zero address.
- Borrowable pools: the operator fee recipient is not the zero address.
- `FactorLoanEvaluator`: `minHealthFactor >= 1e18`, `collateralFactor <= 1e4`, `borrowFactor >= 1e4` (`uint32`).
- `TargetHealthLiquidationEngine`: `targetHealthFactor >= 1e18`,
  `bonusRampEndHealth < bonusRampStartHealth <= 1e18`, `minBonus <= maxBonus` (4dp, `uint16`),
  `closeOutThreshold > minLeftoverValue` (oracle numeraire, 18dp). `minLeftoverValue == 0` disables the dust rule.
- `IndexYieldAdapter`: `capacity >= 2`, `minSpacing > 0`, fixed at deployment. `FeedYieldAdapter`:
  `aprDecimals <= 94`, fixed at deployment.
- Caps, pause bitmaps, hook bitmaps and whitelists accept any value.

**Fixed constants**

- `MAX_BORROW_RATE = 1,000%`, `MAX_RETENTION_RATE = 100%`.
- `ShareMath`: `VIRTUAL_ASSETS = VIRTUAL_SHARES = 1e6`, `MAX_DEPOSIT_SHARES = 2^128 - 1`,
  `MAX_TOTAL_SHARES = 2^256 - 1 - 1e6`.
- `SECONDS_IN_YEAR = 365 days`.

**Recommended relationships (not enforced)**

- For every collateral, `collateralFactor * (1 + maxBonus) < 1`, so a newly liquidatable loan can be closed out
  without bad debt (see 2.8).
- `closeOutThreshold` comfortably above `minLeftoverValue`, e.g. twice it, and `minLeftoverValue` large enough that
  liquidating the leftover stays profitable.
- `FactorLoanEvaluator` and `TargetHealthLiquidationEngine` share the same oracle, and every pool is configured in
  both, and in the oracle, before it is listed.
- At least one active IRM applies to every account meant to be able to borrow.
- `YieldTrackingBorrowRate` `staleAfter` matches how often the adapter is updated, with `aprMin`/`aprMax` and `spread`
  as intended.
- Hook receivers are wired only to the actions and phases they support, on every entry point that reaches the same
  state change (e.g. both `POOL_DEPOSIT` and `POOL_MINT`).
- The number of listed pools, supported IRMs and hook receivers is kept small enough for every operation to fit in a
  block.

### 4.3 Off-Chain Components & Operational Assumptions

- **Keepers** call `syncInterestRate`, `syncAccount`, `claimFeeShares` and `IndexYieldAdapter.poke`. All are
  permissionless. Running them is expected to be the operator's responsibility, and the protocol stays safe if they are
  late: rates and assignments are only stale until the next pool operation or sync.
- **Liquidators** are permissionless bots that size `TargetHealthLiquidationEngine` requests off-chain. The protocol
  assumes unhealthy loans are liquidated promptly while it is profitable to do so.
- **Oracle maintenance**: the operator keeps each pool's price node configured and live in `NodeOracle` (out of
  scope).
- **Pausing**: the holder of `PAUSE_CONFIG_ROLE` is expected to respond to incidents. There is no automatic pause.

## 5. Previous Audits

None. This is the first external review of this code.

## 6. Known Issues, Accepted Risks & Design Decisions

Submissions matching an item below are invalid. Items are grouped by component, following Section 2, with two
cross-cutting groups first.

### 6.1 Known Issues by Component

#### General & Trust

- **Non-standard tokens.** Only standard ERC-20s with 6–18 decimals are supported (see 3.2). Fee-on-transfer tokens,
  or any token where the amount received can differ from the transfer amount, make a pool book underlying it never
  received. Negatively rebasing tokens make it book underlying it no longer holds. Tokens that can be upgraded to
  change their behaviour or state are treated the same way.
- **Issuer freezing.** By design, Onlend does not handle a token issuer freezing, blocklisting or pausing an
  account or token, including a pool. The resulting blocked withdrawals, repayments and liquidations, and any loss
  they cause to borrowers, depositors or liquidators of any pool, including bad debt, are intended.
- **Custom modules.** Any module the operator plugs in that is not in scope (`EXTERNAL` borrow rate, retention rate and
  condition modules, custom hook receivers, custom `IIRM`s, loan evaluators or liquidation engines) is trusted by the
  app that configures it. Findings that need such a module to be malicious or broken are invalid.
- **Missing zero-address checks.** Any setter or initialiser missing a zero-address check is accepted. Configuration
  is trusted (see 4.1).
- **EIP-1153.** The network must support transient storage. `LendingCore` does not work without it.

#### Operator Configuration

- **Configure before listing.** A pool must be configured in every module that values or acts on it (factors in
  `FactorLoanEvaluator`, bonuses in `TargetHealthLiquidationEngine`, a price in the oracle, caps, etc.) before
  `LendingCore.addPool`. Otherwise every loan touching it can revert.
- **Listed pool unknown to a module.** A listed pool missing from a module such as `FactorLoanEvaluator` or
  `TargetHealthLiquidationEngine` makes that module revert, or, for the engine, makes the pool's collateral
  unseizable. This is the operator's responsibility.
- **Unbounded growth.** Pool listing is permanent, and every listed pool adds external calls to every loan check.
  Supported IRMs (up to 64), hook receiver lists and price graphs likewise add gas to every operation that touches
  them. Keeping them within block gas limits is the operator's responsibility.
- **Incompatible modules.** Modules can be wired together incorrectly, e.g. a collateral token of the wrong kind for
  its pool, the same pool listed in several `LendingCore`s, or a pool listed in a `LendingCore` it is not bound to.
  Accepted.
- **Permissioned callers.** Modules with a permissioned caller can be wired to the wrong one, e.g. `ComposedIRM` or
  `AdaptiveCurveBorrowRate` with the wrong `borrowRateCaller`, or `MultiHookReceiver` with the wrong
  `HOOK_CALLER_ROLE` members. Accepted.
- **Engine and evaluator consistency.** The operator must pair a `LiquidationEngine` and `LoanEvaluator` with
  compatible parameters. For `TargetHealthLiquidationEngine` with `FactorLoanEvaluator`: the same oracle, an evaluator
  whose `getLoanHealth` has its solvency boundary at `1e18`, and, since debt is valued at par,
  `collateralFactor * (1 + maxBonus) < 1` for every collateral. An inconsistent pair can let anyone borrow to their
  limit and liquidate themselves at a profit. Accepted as misconfiguration.
- **Unintended values.** Setting values the code accepts but that do not make sense is accepted, e.g. a max APR of 0%
  or a spread of the wrong sign in `YieldTrackingBorrowRate`, or pausing the wrong bits in `PauseHookReceiver`.
- **Role mismanagement.** Granting roles to the wrong addresses, or revoking them and leaving the app unmanageable, is
  accepted.

#### LendingCore & Authorisation

- **Health checked only after `withdrawCollateral` and `borrow`.** `depositCollateral` and `repay` are not checked and
  need no authorisation from `onBehalfOf`. This relies on the evaluator never letting a deposit or repayment lower
  health, which `ILoanEvaluator` requires.
- **Mid-operation views.** A view read during a liquidation, e.g. by a hook receiver or a token callback, sees a
  partly liquidated loan: some borrows repaid, some collateral seized. `LendingCore` exposes no view of its
  reentrancy lock, so a reader cannot tell.
- **Gas griefing with dust.** A violator can raise the gas needed to liquidate them by spreading dust positions across
  many pools.
- **Third-party `repay(max)` can be front-run.** `repay(pool, type(uint256).max, onBehalfOf)` needs no authorisation
  and resolves the amount against the debt at execution. A borrower who sees a third party's "repay all" can borrow
  more first, and the third party pays for the new debt too, up to the borrower's borrowing room and the third party's
  approval. Third parties are expected to repay an exact amount.
- **Write-off only with no collateral.** Bad debt is written off only once a liquidation leaves the loan with no
  collateral in any listed pool. Until then the debt stays, and the user can act before a pending write-off, e.g. by
  repaying or adding collateral.
- **`CollateralisableBorrowablePool` residue skips write-off.** When a liquidation repays debt in the same
  `CollateralisableBorrowablePool` it seizes from, the repayment can move the share price by rounding. Seizing the
  whole position can then leave a residue of shares worth at least one unit. Any residue means the loan still holds
  collateral, so the write-off is skipped.
- **Write-off devalues seized shares.** For a loan that borrows from and posts collateral in the same
  `CollateralisableBorrowablePool`, a write-off in that liquidation lowers the share price of the pool shares the
  liquidator has just seized.
- **Immediate write-off.** A write-off lowers the share price at once, for every holder, which may cascade, e.g. into
  more liquidations of loans using that pool's shares as collateral.
- **Socialisation disabled.** With bad debt socialisation off, the debt stays in the pool, keeps accruing interest
  and inflates the share price until someone repays it. If no one does, the last depositors to redeem bear the loss.
- **`Authorisable` nonces.** `setAuthorisationWithSig` does not revert when the authorisation is already set, so it
  can consume a nonce as a no-op. `setAuthorisation` does not consume nonces, so a pending signature can still be
  submitted afterwards and override the direct change.

#### Pools & Share Accounting

- **Donations are lost.** Underlying sent to a pool outside a pool operation, including accrual from positively
  rebasing tokens such as stETH, is not counted in idle liquidity or the share price and cannot be recovered.
- **`max*` views ignore hooks.** `maxDeposit`, `maxMint`, `maxWithdraw` and `maxRedeem` reflect only the share caps
  and idle liquidity, not hooks. For example, `maxDeposit` reports room a `CapsHookReceiver` will reject. This is a
  deviation from ERC-4626.
- **`CollateralisableBorrowablePool` seizures pay pool shares.** A liquidator receives pool shares, not underlying,
  and may not be able to redeem them at once.
- **Share price below one.** Once the share price falls below one, the virtual shares claim less than the virtual
  assets backing them, so the real shares collectively claim more than the pool holds, by less than `1e6` units. The
  last holders to exit are left with shares they cannot redeem.
- **Repeated wipe-outs stop deposits.** After a write-off drives the share price near zero, new deposits mint many
  shares. Repeated wipe-outs, or in some cases one, push `totalSupply` to `MAX_DEPOSIT_SHARES`, after which the pool
  accepts no more deposits.
- **Fixed virtual offset.** `ShareMath` adds `1e6` virtual assets and shares whatever the token's decimals and value.
- **Flash loan callback.** During a flash loan's callback the pool's balance is below its idle liquidity, so an
  operation that pays out can fail on the transfer.
- **Protected collateral can be flash loaned.** A `CollateralisablePool`'s collateral is lent through `flashLoan`
  while flash loans are enabled.
- **Escrowed collateral is lent out.** A `CollateralisableBorrowablePool`'s collateral is held as pool shares and lent
  out like any other supply, so a collateral withdrawal can fail for lack of idle liquidity. Seizures are unaffected.

#### Debt Token & Interest Accrual

- **Overflow after years at high rates.** A borrow index overflows after about 13 years at 1,000%, and pool debt
  after about 9 years. Accrual then reverts, blocking repayment, liquidation and write-off.
- **Rounding.** The per-second rate is truncated, so compounding slightly understates continuous accrual. Debt read
  back can exceed the amount borrowed by up to `ceil((borrowIndex - 1) / 1e18)` units.
- **Leap years.** `SECONDS_IN_YEAR` is 365 days.
- **Deprecated IRM keeps taking debt.** An account already assigned to a deprecated IRM keeps borrowing on it while no
  active IRM applies to it.
- **IRM migration rounding.** A sync, or a partial repay that triggers one, restates the account's debt against the
  new IRM's index rounding up, so it can raise the debt slightly. A repayment smaller than one scaled unit burns
  nothing.
- **Sum of balances exceeds total debt.** Each account's `balanceOf` rounds up on its own, so the sum of all
  borrowers' balances can exceed the debt token's `totalSupply` by up to one unit per borrower.
- **Lazy IRM assignment.** An account's IRM is re-evaluated only when its debt changes or someone calls `syncAccount`.
  Until then it can stay on an IRM whose condition it no longer meets, or miss one it now qualifies for.

#### Interest Rate Models

- **Failing modules block operations.** An external contract that reverts or consumes too much gas blocks every pool
  operation, since rates are recomputed on each. Examples: an `EXTERNAL` borrow rate, retention rate or condition
  module, an `IYieldAdapter`, or a `TOKEN_BALANCE` token.
- **Reentrant rate modules.** A malicious external rate module can re-enter the pool during `updateBorrowRates` and
  leave stored rates stale.
- **Uncapped custom IRMs.** A custom `IIRM` added directly to a debt token, rather than a `ComposedIRM`, is not capped
  by `CappedIRM` and can return any rate.
- **Rates above 100%.** Borrow rates up to 1,000% APR are valid.
- **AdaptiveCurve adaptation.** By design, the target rate adapts only when the rate is updated, over the whole
  period since the last update, at the utilisation recorded then, ignoring any rise from interest accrued since, and
  with the parameters passed on the current update. It is clamped to the current `targetRateMin`/`targetRateMax`,
  uses `ExpLib`'s approximate exponential, starts adapting only once the pool has debt, and the curve arithmetic
  truncates toward zero. The rate returned is the rate at the update, not an average over the elapsed period, and is
  charged from that update until the next. Any resulting over- or under-charging of borrowers and depositors is
  intended.
- **AdaptiveCurve with thin liquidity.** While a pool has little liquidity, e.g. just after launch, small deposits or
  borrows can hold utilisation away from the optimum and drive the target rate to `targetRateMin` or
  `targetRateMax`. There is no bootstrap period before adaptation starts.
- **Stale state on re-adding a stateful module.** Re-adding a module that keeps state, e.g. switching an IRM back to
  an `AdaptiveCurveBorrowRate` with an old `lastUpdate`, resumes from that state.
- **`YieldTrackingBorrowRate` bounds.** `aprMin` and `aprMax` bound only the adapter's APR. The spread can put the
  borrow rate outside them.
- **`TokenBalanceCondition` reads one instant.** An account's balance can be moved, e.g. with a flash loan, to change
  which IRM applies at its next sync.
- **`TokenBalanceCondition` on debt.** When the condition reads the pool's debt token, anyone can repay part of a
  borrower's debt, and sync it if needed, to move it out of a debt-balance discount tier.

#### Fees

- **Registry trusted.** `OnlendFeeRegistry` is trusted. Its configuration and recipient are used without bounds
  checks.
- **Fee avoidance.** Avoiding Onlend's fee, e.g. by cloning an implementation directly instead of through the
  factories, is accepted.
- **Fee rounding.** Fee amounts and fee shares round down. The remainder stays with depositors and is lost to the fee
  recipients.
- **Forfeited fee shares.** Fee shares that would push the supply past `MAX_TOTAL_SHARES` are forfeited to depositors.
- **Retention plus fixed fee above 100%.** The shortfall comes out of the operator's cut.
- **Claim does not recompute rates.** `claimFeeShares` accrues interest but does not update rates.
- **Coupled claims.** Both fees are claimed together, so a hook that blocks the operator's claim also blocks Onlend's.

#### Yield Adapters

- **`FeedYieldAdapter` trusts its publisher.** The APR is whatever the publisher last wrote. Units and decimals are
  fixed at deployment, so a feed that later changes its decimals or units is misreported until a new adapter replaces
  it.
- **`IndexYieldAdapter` limitations.** Spikes such as donations are reported as yield until they leave the window.
  Sources with read-only reentrancy can be read in an inconsistent state. The index call must return enough precision
  for growth over one `MIN_SPACING` to register. The APR is only as fresh as the last `poke`.
- **Short windows.** If an operator chooses a window too short for the source, the APR can be manipulated within it.

#### Loan Evaluators & Pricing

- **Every position needs a price.** `FactorLoanEvaluator` and `TargetHealthLiquidationEngine` price every position of
  a loan, so a reverting price blocks borrows, withdrawals and liquidations of every loan holding that pool.
- **Failing prices block operations.** An oracle price that reverts or consumes too much gas blocks the operations
  that need it, whether because of an external contract or a parameter, e.g. `StalenessCircuitBreakerNode` with
  `tolerance` 0. A failing fallback price can make the whole price graph revert.
- **Zero price.** A zero price is accepted and values the position at zero.
- **Price format.** `OracleConsumer` assumes a price of one whole unit at 18dp, with `assetDecimals` set correctly.
  `NodeOracle` accepts asset decimals that do not match the pool's asset.
- **`VaultSharePriceNode`.** Using it only for suitable tokens is the operator's responsibility.
- **Different oracles per consumer.** Each `OracleConsumer` can have its own oracle, e.g. `LoanEvaluator` and
  `LiquidationEngine`.
- **Same token, different pools.** The same token can be listed in several pools, e.g. a `CollateralisablePool` and a
  `CollateralisableBorrowablePool`, each with a different price.

#### Liquidation Engines

- **Liquidations can lower health.** `TargetHealthLiquidationEngine` accepts liquidations that leave a loan less
  healthy, e.g. once its collateral is worth less than `1 + bonus` times its debt. Small liquidations can also lower
  health through rounding.
- **Unprofitable leftovers.** With zero or low `minLeftoverValue`, liquidating a loan's remainder may be
  unprofitable, so no one liquidates it and its bad debt is never socialised.
- **Close-out headroom.** `closeOutThreshold` must be set with enough headroom above `minLeftoverValue`, or a loan left
  at the dust floor may become impossible to close out after prices move.
- **Dust loans.** A user can open a loan directly that is too small ever to be worth liquidating.
- **No incentive on bad debt in `FullLiquidationEngine`.** For a loan already in bad debt, the liquidator would repay
  more than they receive, so nobody closes it.
- **Liquidator chooses where write-offs land.** In `TargetHealthLiquidationEngine`, by choosing which collaterals to
  seize and which borrows to leave, the liquidator can decide which pools carry a socialised write-off.

#### Hooks

- **Reverting hooks block operations.** A hook receiver that reverts blocks the action it is enabled for, whether
  intentionally or through misconfiguration, e.g. a `PauseHookReceiver` enabled on an `AFTER` hook.
- **Bitmap coverage.** Hooks only fire for actions enabled in the pool's bitmap. A supply cap hooked on
  `POOL_DEPOSIT` but not `POOL_MINT` can be exceeded by minting.
- **`MultiHookReceiver` limits.** No cap on receiver count or gas, no duplicate check and no cycle detection.
- **`HOOK_CALLER_ROLE` is trusted** to pass the correct `hookSource`.
- **Pausing and liquidations.** Pausing actions can leave borrowers unable, or less able, to avoid liquidation.
- **Caps block collateral top-ups.** `CapsHookReceiver` can stop a user adding collateral while liquidations stay
  open.
- **Caps below exposure.** A cap can be set below current exposure. Actions that raise exposure then revert.
- **Whitelist scope.** `WhitelistHookReceiver` only checks the party taking on a position. Funds leaving a pool are
  not checked.

## 7. Build, Test & PoC Setup

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation). Clone with submodules
(`git clone --recurse-submodules`).

**Build**

```bash
forge build
```

**Run the test suite**

```bash
forge test
```

Tests live under `test/unit/`, mirroring `src/`, with the type in the suffix: `.unit.t.sol`, `.fuzz.t.sol`,
`.invariants.t.sol`. To run one category:

```bash
forge test --match-path "test/unit/**/*.unit.t.sol"
forge test --match-path "test/unit/**/*.fuzz.t.sol"
forge test --match-path "test/unit/**/*.invariants.t.sol"
```

Profiles: `default` runs 1,000 fuzz runs and 256 invariant runs at depth 64, `FOUNDRY_PROFILE=fast` runs 10,000 fuzz
runs, and `FOUNDRY_PROFILE=full` runs 1,024 invariant runs.

**Fork tests / environment variables:** none. All tests run locally with no RPC URL or `.env`.

**Compiler:** Solidity `0.8.34`, `via_ir = true`, optimizer with 200 runs, `evm_version = prague`. Under `via_ir`,
read `block.timestamp` after a `vm.warp` with `vm.getBlockTimestamp()`, since the compiler may reuse an earlier read.

**Integer overflow:** Solidity ≥0.8 checked arithmetic everywhere in scope. The only `unchecked` blocks are in
`ExpLib` (out of scope), and the only inline assembly in scope is `LoanPositionLib.truncate`, which only shrinks an
array's length.

**Where to put a PoC and which base test to inherit**

`test/poc/PoCBase.t.sol` deploys one lending app from the real implementations, as EIP-1167 clones initialised the
way an operator would:

- `usdcPool`: a `CollateralisableBorrowablePool` of a 6-decimal stablecoin, with its `MultiInterestDebtToken`,
  `BorrowableCollateralToken` and a piecewise-linear `ComposedIRM`.
- `wethPool`: a `CollateralisablePool` of an 18-decimal asset, with its `ProtectedCollateralToken`.
- `lendingCore` with a `FactorLoanEvaluator` and a `TargetHealthLiquidationEngine` sharing a `MockOracle`.
- A shared `OnlendFeeRegistry`.
- Every role held by `operator`. Bad debt socialisation enabled, hooks disabled.
- Funded users: `alice` (lender) and `carol` (liquidator) hold the stablecoin, and `bob` (borrower) holds the asset.

The parameters are constants at the top of the file and respect the recommended relationships in 4.2. Copy
`test/poc/PoC.t.sol`, which shows the pattern with a liquidation after a price drop, and run it with
`forge test --match-path test/poc/PoC.t.sol`.

```solidity
// test/poc/PoCBase.t.sol sets up: lendingCore, usdcPool, wethPool, loanEvaluator, liquidationEngine, oracle,
// feeRegistry, and funded alice / bob / carol.
contract PoC is PoCBase {
    function test_PoC() public {
        // Helpers: _supply, _depositCollateral, _withdrawCollateral, _borrow, _repay, _liquidate, _setPrice, _skip,
        // _health, _isLiquidatable, _loan. Deploy extra pools with _deployCollateralisableBorrowablePool or
        // _deployCollateralisablePool, then configure them in the evaluator, engine and oracle and list them.
    }
}
```