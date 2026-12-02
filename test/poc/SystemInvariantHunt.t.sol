// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Test} from "forge-std/Test.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LendingCore} from "src/lending-core/LendingCore.sol";
import {ILendingCore} from "src/lending-core/interfaces/ILendingCore.sol";
import {TargetHealthLiquidationEngine} from "src/liquidation/TargetHealthLiquidationEngine.sol";
import {FactorLoanEvaluator} from "src/loan/FactorLoanEvaluator.sol";
import {OnlendFeeRegistry} from "src/onlend-managed/fees/OnlendFeeRegistry.sol";
import {IndexYieldAdapter} from "src/onlend-managed/yield/IndexYieldAdapter.sol";
import {CollateralisableBorrowablePool} from "src/pool/CollateralisableBorrowablePool.sol";
import {CollateralisablePool} from "src/pool/CollateralisablePool.sol";
import {BorrowableCollateralToken} from "src/pool/collateral/BorrowableCollateralToken.sol";
import {ProtectedCollateralToken} from "src/pool/collateral/ProtectedCollateralToken.sol";
import {MultiInterestDebtToken} from "src/pool/debt/MultiInterestDebtToken.sol";
import {IPool} from "src/pool/interfaces/IPool.sol";
import {ComposedIRM} from "src/pool/irm/ComposedIRM.sol";
import {AdaptiveCurveBorrowRate} from "src/pool/irm/modules/borrow-rate/AdaptiveCurveBorrowRate.sol";
import {YieldTrackingBorrowRate} from "src/pool/irm/libraries/borrow-rate/YieldTrackingBorrowRate.sol";
import {IYieldAdapter} from "src/pool/irm/interfaces/IYieldAdapter.sol";

import {MockOracle} from "../mocks/MockOracle.sol";
import {MockToken} from "../mocks/MockToken.sol";

contract MockVaultIndex {
    uint256 public index = 1e18;
    function setIndex(uint256 newIndex) external { index = newIndex; }
    function getIndex() external view returns (uint256) { return index; }
}

contract SystemHandler is Test {
    LendingCore public lendingCore;
    FactorLoanEvaluator public loanEvaluator;
    TargetHealthLiquidationEngine public engine;
    MockOracle public oracle;
    MockToken public usdc;
    MockToken public wbtc;
    MockToken public weth;
    CollateralisableBorrowablePool public usdcPool;
    CollateralisableBorrowablePool public wbtcPool;
    CollateralisablePool public wethPool;
    MultiInterestDebtToken public usdcDebt;
    MultiInterestDebtToken public wbtcDebt;
    ComposedIRM[] public usdcIrms;
    IndexYieldAdapter public yieldAdapter;
    MockVaultIndex public vaultIndex;
    address public operator;
    address[] public actors;

    constructor(
        LendingCore _lendingCore,
        FactorLoanEvaluator _loanEvaluator,
        TargetHealthLiquidationEngine _engine,
        MockOracle _oracle,
        MockToken _usdc,
        MockToken _wbtc,
        MockToken _weth,
        CollateralisableBorrowablePool _usdcPool,
        CollateralisableBorrowablePool _wbtcPool,
        CollateralisablePool _wethPool,
        ComposedIRM[] memory _usdcIrms,
        IndexYieldAdapter _yieldAdapter,
        MockVaultIndex _vaultIndex,
        address _operator,
        address[] memory _actors
    ) {
        lendingCore = _lendingCore;
        loanEvaluator = _loanEvaluator;
        engine = _engine;
        oracle = _oracle;
        usdc = _usdc;
        wbtc = _wbtc;
        weth = _weth;
        usdcPool = _usdcPool;
        wbtcPool = _wbtcPool;
        wethPool = _wethPool;
        usdcDebt = MultiInterestDebtToken(_usdcPool.debtToken());
        wbtcDebt = MultiInterestDebtToken(_wbtcPool.debtToken());
        for (uint256 i; i < _usdcIrms.length; i++) usdcIrms.push(_usdcIrms[i]);
        yieldAdapter = _yieldAdapter;
        vaultIndex = _vaultIndex;
        operator = _operator;
        actors = _actors;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _borrowablePool(uint256 seed) internal view returns (CollateralisableBorrowablePool, MockToken) {
        return seed % 2 == 0 ? (usdcPool, usdc) : (wbtcPool, wbtc);
    }

    function warp(uint256 secs) external {
        uint256 dt = bound(secs, 1, 7 days);
        vm.warp(block.timestamp + dt);
        uint256 cur = vaultIndex.index();
        vaultIndex.setIndex(cur + Math.mulDiv(cur, dt * 0.05e18, 365 days * 1e18));
        yieldAdapter.poke();
    }

    function deposit(uint256 poolSeed, uint256 actorSeed, uint256 rawAssets) external {
        (CollateralisableBorrowablePool pool, MockToken tok) = _borrowablePool(poolSeed);
        address a = _actor(actorSeed);
        uint256 unit = 10 ** tok.decimals();
        uint256 assets = bound(rawAssets, unit, 100_000 * unit);
        uint256 maxDep = pool.maxDeposit(a);
        if (assets > maxDep) assets = maxDep;
        if (assets == 0 || pool.previewDeposit(assets) == 0) return;
        tok.mint(a, assets);
        vm.startPrank(a);
        tok.approve(address(pool), assets);
        pool.deposit(assets, a);
        vm.stopPrank();
    }

    function redeem(uint256 poolSeed, uint256 actorSeed, uint256 bps) external {
        (CollateralisableBorrowablePool pool,) = _borrowablePool(poolSeed);
        address a = _actor(actorSeed);
        uint256 maxSh = pool.maxRedeem(a);
        if (maxSh == 0) return;
        uint256 sh = Math.mulDiv(maxSh, bound(bps, 1, 10_000), 10_000);
        if (sh == 0 || pool.previewRedeem(sh) == 0) return;
        vm.prank(a);
        pool.redeem(sh, a, a);
    }

    function depositCol(uint256 poolSeed, uint256 actorSeed, uint256 rawAssets, bool byShares) external {
        uint256 which = poolSeed % 3;
        address a = _actor(actorSeed);
        if (which == 2) {
            uint256 assets = bound(rawAssets, 1e15, 50e18);
            weth.mint(a, assets);
            vm.startPrank(a);
            weth.approve(address(wethPool), assets);
            lendingCore.depositCollateral(wethPool, assets, 0, a);
            vm.stopPrank();
        } else {
            (CollateralisableBorrowablePool pool, MockToken tok) = _borrowablePool(which);
            uint256 unit = 10 ** tok.decimals();
            uint256 assets = bound(rawAssets, unit, 50_000 * unit);
            if (!byShares) {
                if (assets > pool.maxDeposit(address(pool)) || pool.previewDeposit(assets) == 0) return;
                tok.mint(a, assets);
                vm.startPrank(a);
                tok.approve(address(pool), assets);
                lendingCore.depositCollateral(pool, assets, 0, a);
                vm.stopPrank();
            } else {
                uint256 shares = pool.previewDeposit(assets);
                if (shares == 0 || shares > pool.maxMint(address(pool))) return;
                uint256 needed = pool.previewMint(shares);
                tok.mint(a, needed);
                vm.startPrank(a);
                tok.approve(address(pool), needed);
                lendingCore.depositCollateral(pool, 0, shares, a);
                vm.stopPrank();
            }
        }
    }

    function withdrawCol(uint256 poolSeed, uint256 actorSeed, uint256 bps) external {
        address a = _actor(actorSeed);
        uint256 which = poolSeed % 3;
        IPool pool = which == 2 ? IPool(address(wethPool)) : (which == 0 ? IPool(address(usdcPool)) : IPool(address(wbtcPool)));
        uint256 col = pool.collateralOf(a);
        if (col == 0) return;
        uint256 amount = Math.mulDiv(col, bound(bps, 1, 10_000), 10_000);
        if (amount == 0) return;
        vm.prank(a);
        try lendingCore.withdrawCollateral(pool, amount, 0, a, a) {} catch {}
    }

    function borrow(uint256 poolSeed, uint256 actorSeed, uint256 rawAmount) external {
        (CollateralisableBorrowablePool pool, MockToken tok) = _borrowablePool(poolSeed);
        address a = _actor(actorSeed);
        uint256 idle = pool.idleLiquidity();
        if (idle < 10) return;
        uint256 unit = 10 ** tok.decimals();
        uint256 maxTry = Math.min(idle, 50_000 * unit);
        uint256 amt = bound(rawAmount, 1, maxTry);
        vm.prank(a);
        try lendingCore.borrow(pool, amt, a, a) {} catch {}
    }

    function repay(uint256 poolSeed, uint256 actorSeed, uint256 bps) external {
        (CollateralisableBorrowablePool pool, MockToken tok) = _borrowablePool(poolSeed);
        address a = _actor(actorSeed);
        uint256 debt = pool.debtOf(a);
        if (debt == 0) return;
        uint256 amt = Math.mulDiv(debt, bound(bps, 1, 10_000), 10_000);
        if (amt == 0) amt = 1;
        tok.mint(a, amt);
        vm.startPrank(a);
        tok.approve(address(pool), amt);
        lendingCore.repay(pool, amt, a);
        vm.stopPrank();
    }

    function syncAndClaim(uint256 actorSeed) external {
        address a = _actor(actorSeed);
        usdcPool.syncAccount(a);
        wbtcPool.syncAccount(a);
        try usdcPool.claimFeeShares() {} catch {}
        try wbtcPool.claimFeeShares() {} catch {}
    }

    function toggleIrm(uint256 irmSeed, uint256 prioritySeed, bool deprecate) external {
        address irm = address(usdcIrms[irmSeed % usdcIrms.length]);
        MultiInterestDebtToken.IrmData memory d = usdcDebt.getIrmData(irm);
        vm.startPrank(operator);
        if (deprecate && d.status == MultiInterestDebtToken.IrmStatus.ACTIVE) {
            if (usdcDebt.getActiveIrmIds().length > 1) usdcDebt.deprecateIrm(irm);
        } else if (!deprecate && d.status == MultiInterestDebtToken.IrmStatus.DEPRECATED) {
            uint8 prio = uint8(prioritySeed % (usdcDebt.getActiveIrmIds().length + 1));
            usdcDebt.undeprecateIrm(irm, prio);
        }
        vm.stopPrank();
    }

    function movePrice(uint256 poolSeed, uint256 pct) external {
        uint256 which = poolSeed % 3;
        uint256 factor = bound(pct, 30, 150);
        if (which == 0) oracle.setPrice(usdcPool, Math.mulDiv(1e18, factor, 100), 6);
        else if (which == 1) oracle.setPrice(wbtcPool, Math.mulDiv(60_000e18, factor, 100), 8);
        else oracle.setPrice(wethPool, Math.mulDiv(2000e18, factor, 100), 18);
    }

    function liquidateFullAll(uint256 violatorSeed, uint256 liqSeed) external {
        address v = _actor(violatorSeed);
        address l = _actor(liqSeed);
        ILendingCore.Loan memory loan = lendingCore.loanOf(v);
        (bool liq,) = loanEvaluator.isLoanLiquidatable(loan);
        if (!liq || loan.borrows.length == 0) return;

        ILendingCore.LoanPosition[] memory reqCols = new ILendingCore.LoanPosition[](loan.collaterals.length);
        for (uint256 i; i < loan.collaterals.length; i++) {
            reqCols[i] = ILendingCore.LoanPosition({pool: loan.collaterals[i].pool, amount: type(uint256).max});
        }
        ILendingCore.LoanPosition[] memory reqBors = new ILendingCore.LoanPosition[](loan.borrows.length);
        for (uint256 i; i < loan.borrows.length; i++) {
            reqBors[i] = ILendingCore.LoanPosition({pool: loan.borrows[i].pool, amount: type(uint256).max});
        }

        usdc.mint(l, 1_000_000e6);
        wbtc.mint(l, 1_000e8);
        vm.startPrank(l);
        usdc.approve(address(usdcPool), type(uint256).max);
        wbtc.approve(address(wbtcPool), type(uint256).max);
        try lendingCore.liquidate(v, reqCols, reqBors) {} catch {}
        vm.stopPrank();
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }
}

contract SystemInvariantHuntTest is Test {
    address internal operator = makeAddr("operator");
    address internal onlend = makeAddr("onlend");

    MockToken internal usdc;
    MockToken internal wbtc;
    MockToken internal weth;
    MockOracle internal oracle;
    OnlendFeeRegistry internal feeRegistry;
    LendingCore internal lendingCore;
    FactorLoanEvaluator internal loanEvaluator;
    TargetHealthLiquidationEngine internal engine;
    CollateralisableBorrowablePool internal usdcPool;
    CollateralisableBorrowablePool internal wbtcPool;
    CollateralisablePool internal wethPool;
    MockVaultIndex internal vaultIndex;
    IndexYieldAdapter internal yieldAdapter;
    ComposedIRM[] internal usdcIrms;
    SystemHandler internal handler;
    address[] internal actors;

    function setUp() public {
        usdc = new MockToken("USDC", "USDC", 6);
        wbtc = new MockToken("WBTC", "WBTC", 8);
        weth = new MockToken("WETH", "WETH", 18);
        oracle = new MockOracle();
        feeRegistry = new OnlendFeeRegistry(onlend, onlend, 100, 2000, onlend);
        vaultIndex = new MockVaultIndex();
        yieldAdapter = new IndexYieldAdapter(address(vaultIndex), abi.encodeCall(MockVaultIndex.getIndex, ()), 24, 1 hours);
        vm.warp(block.timestamp + 2 hours);
        vaultIndex.setIndex(1.001e18);
        yieldAdapter.poke();

        LendingCore lcImpl = new LendingCore();
        FactorLoanEvaluator leImpl = new FactorLoanEvaluator();
        TargetHealthLiquidationEngine engImpl = new TargetHealthLiquidationEngine();
        CollateralisableBorrowablePool cbpImpl = new CollateralisableBorrowablePool();
        CollateralisablePool cpImpl = new CollateralisablePool();
        BorrowableCollateralToken bctImpl = new BorrowableCollateralToken();
        ProtectedCollateralToken pctImpl = new ProtectedCollateralToken();
        MultiInterestDebtToken dtImpl = new MultiInterestDebtToken();
        ComposedIRM irmImpl = new ComposedIRM();
        AdaptiveCurveBorrowRate acImpl = new AdaptiveCurveBorrowRate();

        lendingCore = LendingCore(Clones.clone(address(lcImpl)));

        // Deploy usdcPool with 3 IRMs: TokenBalanceCondition(usdc), YieldTracking, AdaptiveCurve
        usdcPool = CollateralisableBorrowablePool(Clones.clone(address(cbpImpl)));
        MultiInterestDebtToken usdcDt = MultiInterestDebtToken(Clones.clone(address(dtImpl)));
        BorrowableCollateralToken usdcCt = BorrowableCollateralToken(Clones.clone(address(bctImpl)));

        {
            ComposedIRM irm0 = ComposedIRM(Clones.clone(address(irmImpl)));
            AdaptiveCurveBorrowRate ac = AdaptiveCurveBorrowRate(Clones.clone(address(acImpl)));
            ac.initialize(address(irm0));
            AdaptiveCurveBorrowRate.Params memory acParams = AdaptiveCurveBorrowRate.Params({
                optimalUtilisation: 0.8e18,
                initialTargetRate: 0.05e18,
                targetRateMin: 0.005e18,
                targetRateMax: 0.5e18,
                curveMultiplier: 4e18,
                adjustmentSpeed: 50e18 / uint256(365 days)
            });
            irm0.initialize(
                address(usdcDt),
                ComposedIRM.BorrowRateType.EXTERNAL,
                abi.encode(address(ac), abi.encode(acParams)),
                ComposedIRM.RetentionRateType.FIXED,
                abi.encode(uint256(0.1e18)),
                ComposedIRM.ConditionType.TOKEN_BALANCE,
                abi.encode(address(usdc), uint256(10_000e6)),
                operator, operator, operator, operator
            );

            ComposedIRM irm1 = ComposedIRM(Clones.clone(address(irmImpl)));
            YieldTrackingBorrowRate.Params memory ytParams = YieldTrackingBorrowRate.Params({
                adapter: IYieldAdapter(address(yieldAdapter)),
                window: 1 hours,
                spread: 0,
                aprMin: 0.01e18,
                aprMax: 0.5e18,
                staleAfter: 7 days,
                fallbackTarget: 0.04e18,
                optimalUtilisation: 0.8e18,
                slope: 0.5e18
            });
            irm1.initialize(
                address(usdcDt),
                ComposedIRM.BorrowRateType.YIELD_TRACKING,
                abi.encode(ytParams),
                ComposedIRM.RetentionRateType.FIXED,
                abi.encode(uint256(0.1e18)),
                ComposedIRM.ConditionType.TOKEN_BALANCE,
                abi.encode(address(usdcDt), uint256(5_000e6)),
                operator, operator, operator, operator
            );

            ComposedIRM irm2 = ComposedIRM(Clones.clone(address(irmImpl)));
            irm2.initialize(
                address(usdcDt),
                ComposedIRM.BorrowRateType.PIECEWISE_LINEAR,
                abi.encode(uint256(0.01e18), uint256(0.8e18), uint256(0.04e18), uint256(0.6e18)),
                ComposedIRM.RetentionRateType.FIXED,
                abi.encode(uint256(0.1e18)),
                ComposedIRM.ConditionType.ALWAYS_APPLICABLE,
                "",
                operator, operator, operator, operator
            );

            usdcIrms.push(irm0);
            usdcIrms.push(irm1);
            usdcIrms.push(irm2);
        }

        address[] memory irmIds = new address[](3);
        irmIds[0] = address(usdcIrms[0]);
        irmIds[1] = address(usdcIrms[1]);
        irmIds[2] = address(usdcIrms[2]);
        usdcDt.initialize(address(usdcPool), "dUSDC", "dUSDC", 6, operator, operator, irmIds);
        usdcCt.initialize(address(usdcPool), "cUSDC", "cUSDC", 6);
        usdcPool.initialize(
            operator, operator, operator, operator, address(0), 0, 0,
            address(lendingCore), true, IERC20Metadata(address(usdc)), "oUSDC", "oUSDC",
            address(usdcCt), address(usdcDt), address(feeRegistry), operator
        );

        // Deploy wbtcPool
        wbtcPool = CollateralisableBorrowablePool(Clones.clone(address(cbpImpl)));
        MultiInterestDebtToken wbtcDt = MultiInterestDebtToken(Clones.clone(address(dtImpl)));
        BorrowableCollateralToken wbtcCt = BorrowableCollateralToken(Clones.clone(address(bctImpl)));
        ComposedIRM wbtcIrm = ComposedIRM(Clones.clone(address(irmImpl)));
        wbtcIrm.initialize(
            address(wbtcDt),
            ComposedIRM.BorrowRateType.PIECEWISE_LINEAR,
            abi.encode(uint256(0.01e18), uint256(0.8e18), uint256(0.04e18), uint256(0.6e18)),
            ComposedIRM.RetentionRateType.FIXED,
            abi.encode(uint256(0.1e18)),
            ComposedIRM.ConditionType.ALWAYS_APPLICABLE,
            "",
            operator, operator, operator, operator
        );
        address[] memory wbtcIrmIds = new address[](1);
        wbtcIrmIds[0] = address(wbtcIrm);
        wbtcDt.initialize(address(wbtcPool), "dWBTC", "dWBTC", 8, operator, operator, wbtcIrmIds);
        wbtcCt.initialize(address(wbtcPool), "cWBTC", "cWBTC", 8);
        wbtcPool.initialize(
            operator, operator, operator, operator, address(0), 0, 0,
            address(lendingCore), true, IERC20Metadata(address(wbtc)), "oWBTC", "oWBTC",
            address(wbtcCt), address(wbtcDt), address(feeRegistry), operator
        );

        // Deploy wethPool
        wethPool = CollateralisablePool(Clones.clone(address(cpImpl)));
        ProtectedCollateralToken wethCt = ProtectedCollateralToken(Clones.clone(address(pctImpl)));
        wethCt.initialize(address(wethPool), "cWETH", "cWETH", 18);
        wethPool.initialize(
            operator, operator, operator, address(0), 0, 0, address(lendingCore), true,
            IERC20Metadata(address(weth)), address(wethCt)
        );

        oracle.setPrice(usdcPool, 1e18, 6);
        oracle.setPrice(wbtcPool, 60_000e18, 8);
        oracle.setPrice(wethPool, 2000e18, 18);

        loanEvaluator = FactorLoanEvaluator(Clones.clone(address(leImpl)));
        FactorLoanEvaluator.PoolFactorConfig[] memory fConfigs = new FactorLoanEvaluator.PoolFactorConfig[](3);
        fConfigs[0] = FactorLoanEvaluator.PoolFactorConfig({pool: usdcPool, collateralFactor: 0.9e4, borrowFactor: 1e4});
        fConfigs[1] = FactorLoanEvaluator.PoolFactorConfig({pool: wbtcPool, collateralFactor: 0.8e4, borrowFactor: 1e4});
        fConfigs[2] = FactorLoanEvaluator.PoolFactorConfig({pool: wethPool, collateralFactor: 0.8e4, borrowFactor: 1e4});
        loanEvaluator.initialize(operator, operator, operator, address(oracle), 1.05e18, fConfigs);

        engine = TargetHealthLiquidationEngine(Clones.clone(address(engImpl)));
        TargetHealthLiquidationEngine.CollateralBonusConfig[] memory eConfigs =
            new TargetHealthLiquidationEngine.CollateralBonusConfig[](3);
        eConfigs[0] =
            TargetHealthLiquidationEngine.CollateralBonusConfig({pool: usdcPool, minBonus: 0.01e4, maxBonus: 0.05e4});
        eConfigs[1] =
            TargetHealthLiquidationEngine.CollateralBonusConfig({pool: wbtcPool, minBonus: 0.01e4, maxBonus: 0.05e4});
        eConfigs[2] =
            TargetHealthLiquidationEngine.CollateralBonusConfig({pool: wethPool, minBonus: 0.02e4, maxBonus: 0.1e4});
        engine.initialize(
            operator, operator, operator, address(oracle),
            1.02e18, 1e18, 0.9e18, 10e18, 100e18, eConfigs
        );

        address[] memory pools = new address[](3);
        pools[0] = address(usdcPool);
        pools[1] = address(wbtcPool);
        pools[2] = address(wethPool);
        lendingCore.initialize(
            address(loanEvaluator), address(engine),
            operator, operator, address(0), 0, 0,
            operator, operator, operator, operator, operator,
            true, "{}", pools
        );

        actors.push(makeAddr("u0"));
        actors.push(makeAddr("u1"));
        actors.push(makeAddr("u2"));
        actors.push(makeAddr("u3"));

        handler = new SystemHandler(
            lendingCore, loanEvaluator, engine, oracle,
            usdc, wbtc, weth, usdcPool, wbtcPool, wethPool,
            usdcIrms, yieldAdapter, vaultIndex, operator, actors
        );
        targetContract(address(handler));
    }

    function invariant_BalancesAndEscrow() public view {
        assertGe(usdc.balanceOf(address(usdcPool)), usdcPool.idleLiquidity(), "usdc idle > bal");
        assertGe(wbtc.balanceOf(address(wbtcPool)), wbtcPool.idleLiquidity(), "wbtc idle > bal");
        assertGe(weth.balanceOf(address(wethPool)), wethPool.totalCollateral(), "weth col > bal");

        BorrowableCollateralToken usdcCt = BorrowableCollateralToken(usdcPool.collateralToken());
        BorrowableCollateralToken wbtcCt = BorrowableCollateralToken(wbtcPool.collateralToken());
        assertGe(usdcPool.balanceOf(address(usdcPool)), usdcCt.totalSupply(), "usdc escrow < ct");
        assertGe(wbtcPool.balanceOf(address(wbtcPool)), wbtcCt.totalSupply(), "wbtc escrow < ct");
    }

    function invariant_DebtTokenIrmAccounting() public view {
        MultiInterestDebtToken[2] memory dts = [
            MultiInterestDebtToken(usdcPool.debtToken()),
            MultiInterestDebtToken(wbtcPool.debtToken())
        ];
        for (uint256 p; p < 2; p++) {
            MultiInterestDebtToken dt = dts[p];
            address[] memory irms = dt.getSupportedIrmIds();
            for (uint256 k; k < irms.length; k++) {
                uint256 sumScaled;
                for (uint256 i; i < actors.length; i++) {
                    uint256 sb = dt.scaledBalanceOf(actors[i]);
                    if (sb == 0) {
                        assertEq(dt.accountIrmId(actors[i]), address(0), "zero debt has irm");
                    } else {
                        assertTrue(dt.isIrmSupported(dt.accountIrmId(actors[i])), "unsupported irm");
                        if (dt.accountIrmId(actors[i]) == irms[k]) sumScaled += sb;
                    }
                }
                assertEq(sumScaled, dt.getIrmData(irms[k]).totalScaledDebt, "irm scaled mismatch");
            }
        }
    }
}
