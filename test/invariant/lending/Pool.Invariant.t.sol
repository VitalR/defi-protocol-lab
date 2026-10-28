// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { StdInvariant } from "@forge-std/StdInvariant.sol";
import { Test } from "@forge-std/Test.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { AssetOracleRouter } from "src/lending/oracles/AssetOracleRouter.sol";
import { PushOracleAdapter } from "src/lending/oracles/adapters/PushOracleAdapter.sol";
import { IPriceOracle } from "src/lending/oracles/interfaces/IPriceOracle.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";
import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";
import { PoolHandler } from "test/invariant/lending/handlers/PoolHandler.sol";

contract PoolInvariantTest is StdInvariant, Test {
    address internal constant ADMIN = address(0x1000);
    address internal constant ALICE = address(0x1001);
    address internal constant BOB = address(0x1002);
    address internal constant CHARLIE = address(0x1003);
    address internal constant TREASURY = address(0x2000);

    Pool internal pool;
    MockWETH internal weth;
    MockUSDC internal usdc;
    PoolHandler internal handler;
    ScaledSupplyToken internal aWETH;
    ScaledSupplyToken internal aUSDC;
    ScaledDebtToken internal vdWETH;
    ScaledDebtToken internal vdUSDC;

    function setUp() public {
        PoolAddressProvider provider = new PoolAddressProvider(ADMIN);
        PoolConfigurator configurator = new PoolConfigurator(ADMIN, address(provider));
        AssetOracleRouter router = new AssetOracleRouter(ADMIN);
        pool = new Pool(address(provider));
        weth = new MockWETH();
        usdc = new MockUSDC();

        MockAggregatorV3 wethFeed = new MockAggregatorV3(1, 8, "WETH/USD");
        MockAggregatorV3 usdcFeed = new MockAggregatorV3(1, 8, "USDC/USD");
        _setPrice(wethFeed, 2000e8);
        _setPrice(usdcFeed, 1e8);

        PushOracleAdapter wethAdapter =
            new PushOracleAdapter(address(wethFeed), bytes32("ETH"), bytes32("USD"), 1 hours);
        PushOracleAdapter usdcAdapter =
            new PushOracleAdapter(address(usdcFeed), bytes32("USDC"), bytes32("USD"), 1 hours);

        vm.startPrank(ADMIN);
        provider.setPool(address(pool));
        provider.setPoolConfigurator(address(configurator));
        provider.setPriceOracle(address(router));
        provider.setTreasury(TREASURY);
        configurator.initReserve(address(weth));
        configurator.configureReserve(address(weth), 0.75e18, 0.8e18, 1.05e18, false);
        configurator.initReserve(address(usdc));
        configurator.configureReserve(address(usdc), 0, 0, 0, true);
        router.setOracleConfig(address(weth), IPriceOracle(address(wethAdapter)), bytes32("ETH"), 18);
        router.setOracleConfig(address(usdc), IPriceOracle(address(usdcAdapter)), bytes32("USDC"), 6);
        vm.stopPrank();

        DataTypes.ReserveData memory w = pool.getReserveData(address(weth));
        DataTypes.ReserveData memory u = pool.getReserveData(address(usdc));
        aWETH = ScaledSupplyToken(w.supplyToken);
        aUSDC = ScaledSupplyToken(u.supplyToken);
        vdWETH = ScaledDebtToken(w.debtToken);
        vdUSDC = ScaledDebtToken(u.debtToken);

        weth.mint(ALICE, 10 ether);
        usdc.mint(BOB, 1_000_000e6);
        usdc.mint(CHARLIE, 1_000_000e6);
        usdc.mint(ALICE, 1_000_000e6);

        vm.startPrank(ALICE);
        weth.approve(address(pool), type(uint256).max);
        usdc.approve(address(pool), type(uint256).max);
        pool.supply(address(weth), 1 ether, ALICE);
        pool.setUserUseReserveAsCollateral(address(weth), true);
        vm.stopPrank();
        vm.startPrank(BOB);
        usdc.approve(address(pool), type(uint256).max);
        pool.supply(address(usdc), 2000e6, BOB);
        vm.stopPrank();
        vm.prank(CHARLIE);
        usdc.approve(address(pool), type(uint256).max);
        vm.prank(ALICE);
        pool.borrow(address(usdc), 500e6, ALICE);

        handler = new PoolHandler(pool, usdc, weth, usdcFeed, wethFeed, ALICE, BOB, CHARLIE, TREASURY);
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = PoolHandler.supplyUsdc.selector;
        selectors[1] = PoolHandler.supplyWeth.selector;
        selectors[2] = PoolHandler.withdrawUsdc.selector;
        selectors[3] = PoolHandler.borrowUsdc.selector;
        selectors[4] = PoolHandler.repayUsdc.selector;
        selectors[5] = PoolHandler.transferUsdc.selector;
        selectors[6] = PoolHandler.mintTreasury.selector;
        selectors[7] = PoolHandler.advanceTime.selector;
        targetSelector(FuzzSelector({ addr: address(handler), selectors: selectors }));
        targetContract(address(handler));
    }

    function _setPrice(MockAggregatorV3 feed, int256 price) internal {
        feed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: price, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );
    }

    function invariant_scaledSupplyConservation() public view {
        _checkSupply(aUSDC);
        _checkSupply(aWETH);
    }

    function _checkSupply(ScaledSupplyToken token) internal view {
        uint256 sum = token.scaledBalanceOf(ALICE) + token.scaledBalanceOf(BOB) + token.scaledBalanceOf(CHARLIE)
            + token.scaledBalanceOf(TREASURY);
        assertEq(sum, token.scaledTotalSupply(), "scaled supply conservation");
    }

    function invariant_scaledDebtConservation() public view {
        _checkDebt(vdUSDC);
        _checkDebt(vdWETH);
    }

    function _checkDebt(ScaledDebtToken token) internal view {
        uint256 sum = token.scaledBalanceOf(ALICE) + token.scaledBalanceOf(BOB) + token.scaledBalanceOf(CHARLIE)
            + token.scaledBalanceOf(TREASURY);
        assertEq(sum, token.scaledTotalSupply(), "scaled debt conservation");
    }

    function invariant_cashMatchesCustodyAndGhostLedger() public view {
        uint256 usdcCash = pool.availableLiquidity(address(usdc));
        uint256 wethCash = pool.availableLiquidity(address(weth));
        assertEq(usdc.balanceOf(address(aUSDC)), usdcCash, "USDC custody vs accounted");
        assertEq(weth.balanceOf(address(aWETH)), wethCash, "WETH custody vs accounted");
        assertEq(handler.ghostUsdcCash(), usdcCash, "USDC ghost cash");
        assertEq(handler.ghostWethCash(), wethCash, "WETH ghost cash");
    }

    /// @dev Candidate economic property at stored indexes (not preview indexes).
    function invariant_storedBackingIncludesPendingTreasury() public view {
        _checkBacking(address(usdc));
        _checkBacking(address(weth));
    }

    function _checkBacking(address asset) internal view {
        DataTypes.ReserveData memory r = pool.getReserveData(asset);
        uint256 scaledSupply = ScaledSupplyToken(r.supplyToken).scaledTotalSupply();
        uint256 scaledDebt = ScaledDebtToken(r.debtToken).scaledTotalSupply();
        uint256 debt = Math.mulDiv(scaledDebt, r.state.borrowIndex, 1e18, Math.Rounding.Ceil);
        uint256 claims = Math.mulDiv(
            scaledSupply + r.state.accruedToTreasuryScaled, r.state.liquidityIndex, 1e18, Math.Rounding.Floor
        );
        assertGe(r.state.availableLiquidity + debt, claims, "stored reserve underbacked");
    }

    function invariant_nonVacuousInitialFixture() public view {
        assertGt(aWETH.scaledBalanceOf(ALICE), 0);
        assertGt(vdUSDC.scaledTotalSupply() + aUSDC.scaledTotalSupply(), 0);
    }

    function invariant_previewIndexesNeverBelowStored() public view {
        _checkIndexes(address(usdc));
        _checkIndexes(address(weth));
    }

    function _checkIndexes(address asset) internal view {
        DataTypes.ReserveData memory reserve = pool.getReserveData(asset);

        assertGe(pool.currentBorrowIndex(asset), reserve.state.borrowIndex, "preview borrow index below stored");

        assertGe(
            pool.currentLiquidityIndex(asset), reserve.state.liquidityIndex, "preview liquidity index below stored"
        );
    }

    function afterInvariant() public {
        emit log_named_uint("Successful supplies", handler.supplyCalls());
        emit log_named_uint("Successful borrows", handler.borrowCalls());
        emit log_named_uint("Successful repays", handler.repayCalls());
        emit log_named_uint("Successful withdrawals", handler.withdrawCalls());
        emit log_named_uint("Successful transfers", handler.transferCalls());
        emit log_named_uint("Effective treasury mints", handler.effectiveTreasuryMints());
        emit log_named_uint("Skipped actions", handler.skips());
    }
}
