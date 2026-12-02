# Known-issue match — my Phase 2 findings vs. the engagement context

Source of truth checked:
- `context/Onlend_Context_File_final.md` §6 "Known Issues, Accepted Risks & Design Decisions" (the doc says
  "Submissions matching an item below are invalid").
- `context/statements.json` (`known` dimension; `decisive` = clearly disclosed, `leans_accepted` = disclosed but weaker).
- `context/judging-guidelines.md` §3.3 (known = same defect **and** impact as an acknowledged, unfixed issue).

## TL;DR

**Every core issue I reported matches a §6 disclosure or a §2 "intentional behaviour" sentence.** None of them is a
new submission. The strongest-looking one (F-1, "manufactured bad debt") is *explicitly described as intended* in
§2.8 and repeated in §6 (S180). The zero-price finding (F-3) is disclosed too, but only `leans_accepted`, so it is the
one item that is not automatically dead.

## Mapping

| My finding | Closest disclosure | Statement / line | Verdict |
|---|---|---|---|
| **F-1** liquidator seizes all collateral, repays less than debt, remainder written off | "The liquidator can choose which collateral to seize and which to leave. By seizing every collateral but leaving some borrows, they also choose which pools carry a write-off." + "Seizing every collateral while borrows remain … exempt from the dust rule. `LendingCore` then writes off the remaining debt if socialisation is enabled." + "Liquidations can lower health… once collateral is worth less than `1 + bonus` times its debt" | S78/S82 (§2.8 prose), **S180 decisive**, **S176 decisive**, **S127 decisive** | **KNOWN / intentional** |
| **F-2** `collateralFactor * (1 + maxBonus) < 1` not enforced | "Engine and evaluator consistency… An inconsistent pair can let anyone borrow to their limit and liquidate themselves at a profit. **Accepted as misconfiguration.**" | **S120 decisive**, S75 | **KNOWN / accepted** |
| **F-3** zero price → health max / 1-wei seizure | "Zero price. A zero price is accepted and values the position at zero." | S171 (`known: leans_accepted`, fails [2]), S67 | **KNOWN (leans accepted)** — only escalates at High/Critical and only for harm beyond “values at zero” |
| **F-4** oracle staleness, future `updatedAt`, fallback unchecked, `assetDecimals` | "Price format… `NodeOracle` accepts asset decimals that do not match the pool's asset." + "Failing prices block operations" + node graph out of scope | S172, S170, S174, S96, S108 | **KNOWN / OUT OF SCOPE** (`src/oracle/**`, `NodeManager` not in `scope.json`) |
| **F-5** broken/deprecated IRM bricks repay/liquidate/write-off | "Failing modules block operations", "Deprecated IRM keeps taking debt", "Lazy IRM assignment", "Reentrant rate modules" | **S149, S145, S148, S150 decisive**; S112 | **KNOWN** |
| **F-6** `BasePool._lendingCore` unvalidated/immutable | "Missing zero-address checks… accepted" + "Incompatible modules… a pool listed in a `LendingCore` it is not bound to. Accepted." | S113, S118 | **KNOWN** |
| **F-7** dust-gift bricks an account if a listed pool is unconfigured | "Configure before listing" + "Listed pool unknown to a module" | **S115, S116 decisive**; S169 | **KNOWN** |
| **F-8** `_checkTargetHealth` never requires improvement | "Liquidations can lower health" | **S176 decisive** | **KNOWN** |
| **H-01** collateral exit frozen by full utilisation | "Escrowed collateral is lent out… a collateral withdrawal can fail for lack of idle liquidity. Seizures are unaffected." | **S141 decisive**, S135 | **KNOWN** |
| **M-01** caps exceeded by accrued interest | "Caps can be set below current exposure. Actions that raise exposure then revert…" | **S187 decisive**; §2.9 line 920 | **KNOWN** |
| **L-01** donated underlying stranded | "Donations are lost… cannot be recovered." | **S133 decisive** | **KNOWN** |
| `removeIrm` `delete` mapping | not a bug (delete resets to `NONE`) | — | not a finding |
| `calcUtilisation` virtual-liquidity worry | not a bug (`_idleLiquidity` is real) | — | not a finding |

## What this means

- F-1's PoC is correct, but it re-demonstrates documented behaviour: the write-off equals the liquidator's bonus,
  which `ILiquidationEngine`'s own NatSpec says "the pool's depositors bear". §2.8 literally says "seizing every
  collateral while borrows remain … exempt from the dust rule. `LendingCore` then writes off the remaining debt."
- F-2 is "accepted as misconfiguration" and also fails 3.1.3 (admin/config issue), so it is not a true finding.
- F-4 lives mostly in `src/oracle/**`, which is **not in `scope.json`**.
- Zero price is the only one with a soft `known` level (`leans_accepted`). To survive you would need an impact that
  is *not* "values the position at zero" — e.g. a zero **debt** price turning `effectiveBorrow` into 0 and health into
  `type(uint256).max`, letting a borrower drain idle liquidity with no collateral. That is arguably a different harm
  from "values the position at zero", but it is a thin argument because §2.7 already states zero price is accepted.

## Where a genuinely new finding can still live

§2 has explicit "Areas of concern (review targets, **not** known issues)" lists. These are the sanctioned hunting
grounds. I checked several and found the code defensively correct (notes below), but I have not exhausted them:

- §2.2 escrow coverage — I traced deposits/withdrawals/seizures/write-offs; `pool.balanceOf(pool)` tracks
  `collateralToken.totalSupply()` 1:1, direct ERC-4626 deposits only add surplus. No break found.
- §2.2 rounding in `seizeCollateral`/`collateralOf` — `previewWithdraw(convertToAssets(balance)) <= balance`, and
  the liquidator receives shares worth `<=` the priced assets. Conservative.
- §2.3 scaled-conversion rounding — burning `balanceOf` clears exactly while `index >= 1e18`; `index` never decreases.
  No unclearable remainder found.
- §2.6 `IndexYieldAdapter` binary search — the `ceilDiv(window, MIN_SPACING) + 1` bound is correct; it never reads a
  stale/overwritten slot. No bug found.
- §2.8 "pays the liquidator more than the bonus ruling" — entitlement rounds `seizeValue` up and `repayValue` down, so
  `seize/repay <= 1 + bonus` always. No rounding leak found.
- §2.1/§2.2 same-pool liquidation and write-off **with share price below one** — only partly explored; still open.
- §2.3 IRM migration: whether an account can move buckets to avoid interest or shift it to others — still open.
- §2.5 fee-share pricing: whether booking fees can move the share price for depositors by more than rounding — open.
- §2.9 hook-data layout and hook bypass — encodings looked consistent; still worth a systematic pass.
