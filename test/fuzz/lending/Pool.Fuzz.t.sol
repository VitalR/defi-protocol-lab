// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { LiquidationMath } from "src/lending/libraries/LiquidationMath.sol";
import { PoolHarness } from "test/helpers/PoolHarness.sol";

import { AssetOracleRouter } from "src/lending/oracles/AssetOracleRouter.sol";
import { PushOracleAdapter } from "src/lending/oracles/adapters/PushOracleAdapter.sol";
import { IPriceOracle } from "src/lending/oracles/interfaces/IPriceOracle.sol";

import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";

contract LiquidationMathHarness {
    function quote(LiquidationMath.QuoteParams memory params)
        external
        pure
        returns (uint256 debtRepaid, uint256 collateralSeized)
    {
        return LiquidationMath.calculateAmounts(params);
    }
}

contract PoolFuzzTest is Test {
    uint256 internal constant WAD = 1e18;

    address internal admin = address(0x1000);
    address internal alice = address(0x1001);

    PoolHarness internal pool;
    PoolAddressProvider internal provider;
    PoolConfigurator internal configurator;
    MockUSDC internal usdc;
    ScaledSupplyToken internal supplyToken;

    function setUp() public {
        provider = new PoolAddressProvider(admin);
        configurator = new PoolConfigurator(admin, address(provider));
        pool = new PoolHarness(address(provider));
        usdc = new MockUSDC();

        vm.startPrank(admin);
        provider.setPool(address(pool));
        provider.setPoolConfigurator(address(configurator));
        configurator.initReserve(address(usdc));
        vm.stopPrank();

        supplyToken = ScaledSupplyToken(pool.getReserveData(address(usdc)).supplyToken);
    }

    /// @notice A round-trip at an unchanged elevated index cannot create underlying profit.
    /// @dev This tests share conversion and rounding, not organic interest accrual.
    function testFuzz_supplyThenFullWithdrawAtRaisedIndex(uint256 amountSeed, uint256 indexSeed) public {
        uint256 amount = bound(amountSeed, 1e6, 1_000_000e6);
        uint256 index = bound(indexSeed, WAD, 3 * WAD);

        // Set the synthetic index before any deposits; no economic yield is manufactured.
        pool.setLiquidityIndexForTest(address(usdc), index);

        usdc.mint(alice, amount);
        vm.startPrank(alice);
        usdc.approve(address(pool), amount);
        pool.supply(address(usdc), amount, alice);

        uint256 shares = supplyToken.scaledBalanceOf(alice);
        uint256 expectedShares = Math.mulDiv(amount, WAD, index, Math.Rounding.Floor);
        uint256 expectedWithdrawn = Math.mulDiv(expectedShares, index, WAD, Math.Rounding.Floor);

        assertEq(shares, expectedShares, "incorrect shares minted");
        assertGt(shares, 0, "zero shares");
        assertEq(usdc.balanceOf(address(supplyToken)), amount, "custody after supply");
        assertEq(pool.availableLiquidity(address(usdc)), amount, "accounted cash after supply");

        uint256 withdrawn = pool.withdraw(address(usdc), type(uint256).max, alice);
        vm.stopPrank();

        uint256 dust = amount - withdrawn;
        uint256 maxDust = Math.mulDiv(index, 1, WAD, Math.Rounding.Ceil);

        assertEq(withdrawn, expectedWithdrawn, "incorrect full withdrawal");
        assertLe(withdrawn, amount, "round-trip profit");
        assertLe(dust, maxDust, "excessive rounding dust");

        assertEq(supplyToken.scaledBalanceOf(alice), 0, "shares not fully burned");
        assertEq(supplyToken.scaledTotalSupply(), 0, "scaled supply not cleared");
        assertEq(supplyToken.balanceOf(alice), 0, "actual claim not cleared");
        assertEq(usdc.balanceOf(alice), withdrawn, "recipient cash mismatch");
        assertEq(usdc.balanceOf(address(supplyToken)), dust, "custody cash mismatch");
        assertEq(pool.availableLiquidity(address(usdc)), dust, "accounted cash mismatch");
        assertEq(pool.unaccountedCash(address(usdc)), 0, "unexpected unaccounted cash");
    }

    /// @dev A real USDC loan, followed by natural debt-index accrual.
    ///      Oracle data is fresh during borrowing; repay does not depend on it.
    function _setupBorrowedUsdc() internal returns (ScaledDebtToken debtToken) {
        MockWETH weth = new MockWETH();
        AssetOracleRouter router = new AssetOracleRouter(admin);
        MockAggregatorV3 wethFeed = new MockAggregatorV3(1, 8, "Mock WETH/USD");
        MockAggregatorV3 usdcFeed = new MockAggregatorV3(1, 8, "Mock USDC/USD");

        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: 2000e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );
        usdcFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: 1e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );

        PushOracleAdapter wethAdapter =
            new PushOracleAdapter(address(wethFeed), bytes32("ETH"), bytes32("USD"), 1 hours);
        PushOracleAdapter usdcAdapter =
            new PushOracleAdapter(address(usdcFeed), bytes32("USDC"), bytes32("USD"), 1 hours);

        vm.startPrank(admin);
        provider.setPriceOracle(address(router));
        configurator.initReserve(address(weth));
        configurator.configureReserve(address(weth), 0.75e18, 0.8e18, 1.05e18, false);
        configurator.configureReserve(address(usdc), 0, 0, 0, true);
        router.setOracleConfig(address(weth), IPriceOracle(address(wethAdapter)), bytes32("ETH"), 18);
        router.setOracleConfig(address(usdc), IPriceOracle(address(usdcAdapter)), bytes32("USDC"), 6);
        vm.stopPrank();

        weth.mint(alice, 1 ether);
        vm.startPrank(alice);
        weth.approve(address(pool), 1 ether);
        pool.supply(address(weth), 1 ether, alice);
        pool.setUserUseReserveAsCollateral(address(weth), true);
        vm.stopPrank();

        address bob = address(0x1002);
        usdc.mint(bob, 2000e6);
        vm.startPrank(bob);
        usdc.approve(address(pool), 2000e6);
        pool.supply(address(usdc), 2000e6, bob);
        vm.stopPrank();

        vm.prank(alice);
        pool.borrow(address(usdc), 1000e6, alice);

        debtToken = ScaledDebtToken(pool.getReserveData(address(usdc)).debtToken);
    }

    /// @notice Repayment must debit exactly the payment and must not forgive more actual debt.
    /// @dev One-year index growth is generated by actual reserve accrual, not a harness setter.
    function testFuzz_partialOrFullRepayAtRaisedBorrowIndex(uint256 requestedSeed) public {
        ScaledDebtToken debtToken = _setupBorrowedUsdc();
        skip(365 days);

        uint256 requested = bound(requestedSeed, 1, 1200e6);
        uint256 index = pool.currentBorrowIndex(address(usdc));
        uint256 debtBefore = debtToken.balanceOf(alice);
        uint256 sharesBefore = debtToken.scaledBalanceOf(alice);
        uint256 cashBefore = pool.availableLiquidity(address(usdc));
        uint256 custodyBefore = usdc.balanceOf(address(supplyToken));

        assertGt(index, WAD, "borrow index must grow");
        assertEq(index, 1.045e18, "unexpected accrual fixture");
        assertEq(debtBefore, 1045e6, "unexpected initial debt");

        // Borrow proceeds alone are insufficient for full repayment plus interest.
        usdc.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc.approve(address(pool), type(uint256).max);

        uint256 payment = Math.min(requested, debtBefore);
        bool full = payment == debtBefore;
        uint256 expectedBurn = full ? sharesBefore : Math.mulDiv(payment, WAD, index, Math.Rounding.Floor);
        uint256 aliceCashBefore = usdc.balanceOf(alice);

        if (expectedBurn == 0) {
            vm.expectRevert(abi.encodeWithSelector(Pool.RepayTooSmall.selector, payment));
            pool.repay(address(usdc), requested, alice);
            vm.stopPrank();

            assertEq(usdc.balanceOf(alice), aliceCashBefore, "revert took funds");
            assertEq(pool.availableLiquidity(address(usdc)), cashBefore, "revert changed cash");
            assertEq(usdc.balanceOf(address(supplyToken)), custodyBefore, "revert changed custody");
            assertEq(debtToken.scaledBalanceOf(alice), sharesBefore, "revert burned shares");
            return;
        }

        uint256 repaid = pool.repay(address(usdc), requested, alice);
        vm.stopPrank();

        uint256 sharesAfter = debtToken.scaledBalanceOf(alice);
        uint256 debtAfter = debtToken.balanceOf(alice);
        uint256 forgiven = debtBefore - debtAfter;

        assertEq(repaid, payment, "incorrect payment");
        assertEq(sharesBefore - sharesAfter, expectedBurn, "incorrect scaled burn");
        assertEq(aliceCashBefore - usdc.balanceOf(alice), payment, "payer cash delta");
        assertEq(pool.availableLiquidity(address(usdc)) - cashBefore, payment, "accounted inflow");
        assertEq(usdc.balanceOf(address(supplyToken)) - custodyBefore, payment, "custody inflow");
        assertLe(forgiven, payment, "excessive debt forgiveness");

        if (full) {
            assertEq(sharesAfter, 0, "full repayment left shares");
            assertEq(debtAfter, 0, "full repayment left debt");
        } else {
            assertGt(sharesAfter, 0, "partial repayment unexpectedly closed debt");
            assertLe(payment - forgiven, Math.mulDiv(index, 1, WAD, Math.Rounding.Ceil), "rounding gap");
        }
    }

    /// @notice Liquidation quotes must respect debt budgets, collateral availability,
    ///         and the liquidation bonus under varying prices and token decimals.
    function testFuzz_liquidationQuoteEconomicBounds(
        uint256 debtSeed,
        uint256 collateralSeed,
        uint256 debtPriceSeed,
        uint256 collateralPriceSeed,
        uint256 bonusSeed,
        uint8 decimalsSeed
    ) public {
        uint8 debtDecimals = decimalsSeed % 2 == 0 ? 6 : 8;
        uint8 collateralDecimals = decimalsSeed % 3 == 0 ? 8 : 18;

        uint256 debtUnit = 10 ** uint256(debtDecimals);
        uint256 collateralUnit = 10 ** uint256(collateralDecimals);

        LiquidationMath.QuoteParams memory p = LiquidationMath.QuoteParams({
            debtBudget: bound(debtSeed, debtUnit, 10_000 * debtUnit),
            collateralBalance: bound(collateralSeed, 1, 100 * collateralUnit),
            debtPriceWad: bound(debtPriceSeed, 0.5e18, 2e18),
            collateralPriceWad: bound(collateralPriceSeed, 500e18, 100_000e18),
            liquidationBonusWad: bound(bonusSeed, 1.01e18, 1.2e18),
            debtDecimals: debtDecimals,
            collateralDecimals: collateralDecimals
        });

        LiquidationMathHarness mathHarness = new LiquidationMathHarness();

        try mathHarness.quote(p) returns (uint256 debtRepaid, uint256 collateralSeized) {
            _assertLiquidationQuoteBounds(p, debtRepaid, collateralSeized);
        } catch (bytes memory reason) {
            // Tiny amounts can round to zero and are intentionally rejected.
            assertGe(reason.length, 4, "unexpected empty revert");

            bytes4 selector;
            assembly {
                selector := mload(add(reason, 32))
            }

            assertEq(selector, LiquidationMath.LiquidationTooSmall.selector, "unexpected liquidation revert");
        }
    }

    /// @notice Force collateral-limited quotes and verify conservative repayment.
    function testFuzz_liquidationQuoteCollateralLimited(
        uint256 debtSeed,
        uint256 debtPriceSeed,
        uint256 collateralPriceSeed,
        uint256 bonusSeed
    ) public {
        LiquidationMathHarness mathHarness = new LiquidationMathHarness();

        LiquidationMath.QuoteParams memory p = LiquidationMath.QuoteParams({
            debtBudget: bound(debtSeed, 100e6, 100_000e6),
            collateralBalance: type(uint256).max,
            debtPriceWad: bound(debtPriceSeed, 0.5e18, 2e18),
            collateralPriceWad: bound(collateralPriceSeed, 500e18, 10_000e18),
            liquidationBonusWad: bound(bonusSeed, 1.01e18, 1.2e18),
            debtDecimals: 6,
            collateralDecimals: 18
        });

        // First obtain an unrestricted quote.
        (uint256 fullDebtRepaid, uint256 fullCollateralSeized) = mathHarness.quote(p);

        assertEq(fullDebtRepaid, p.debtBudget);

        // Make collateral insufficient by construction.
        p.collateralBalance = fullCollateralSeized / 2;

        assertGt(p.collateralBalance, 0, "invalid limited fixture");

        (uint256 debtRepaid, uint256 collateralSeized) = mathHarness.quote(p);

        _assertLiquidationQuoteBounds(p, debtRepaid, collateralSeized);

        assertLt(debtRepaid, fullDebtRepaid, "repayment not reduced");

        // Independently derive the debt-value ceiling from available collateral.
        uint256 availableCollateralValue = Math.mulDiv(
            p.collateralBalance, p.collateralPriceWad, 10 ** uint256(p.collateralDecimals), Math.Rounding.Floor
        );

        uint256 supportedDebtValue =
            Math.mulDiv(availableCollateralValue, WAD, p.liquidationBonusWad, Math.Rounding.Floor);

        uint256 actualRepaidValue =
            Math.mulDiv(debtRepaid, p.debtPriceWad, 10 ** uint256(p.debtDecimals), Math.Rounding.Floor);

        assertLe(actualRepaidValue, supportedDebtValue, "repayment exceeds collateral-backed value");
    }

    /// @dev Common economic bounds, independent of the library's branch selection.
    function _assertLiquidationQuoteBounds(
        LiquidationMath.QuoteParams memory p,
        uint256 debtRepaid,
        uint256 collateralSeized
    ) internal pure {
        assertGt(debtRepaid, 0, "zero repayment");
        assertGt(collateralSeized, 0, "zero collateral seizure");

        assertLe(debtRepaid, p.debtBudget, "debt budget exceeded");
        assertLe(collateralSeized, p.collateralBalance, "collateral exceeded");

        uint256 debtValue = Math.mulDiv(debtRepaid, p.debtPriceWad, 10 ** uint256(p.debtDecimals), Math.Rounding.Floor);

        uint256 seizedCollateralValue = Math.mulDiv(
            collateralSeized, p.collateralPriceWad, 10 ** uint256(p.collateralDecimals), Math.Rounding.Floor
        );

        uint256 maxSeizureValue = Math.mulDiv(debtValue, p.liquidationBonusWad, WAD, Math.Rounding.Floor);

        assertLe(seizedCollateralValue, maxSeizureValue, "seized value exceeds debt plus bonus");
    }
}
