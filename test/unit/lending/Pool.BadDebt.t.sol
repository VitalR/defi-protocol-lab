// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { LiquidationMath } from "src/lending/libraries/LiquidationMath.sol";
import { DecimalMath, Math } from "src/common/math/DecimalMath.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";
import { MockWBTC } from "test/mocks/MockWBTC.sol";
import { MockERC20Decimals } from "test/mocks/MockERC20Decimals.sol";
import { MockFeeOnTransferERC20 } from "test/mocks/MockFeeOnTransferERC20.sol";
import { PoolHarness } from "test/helpers/PoolHarness.sol";

import { AssetOracleRouter } from "src/lending/oracles/AssetOracleRouter.sol";
import { PushOracleAdapter } from "src/lending/oracles/adapters/PushOracleAdapter.sol";
import { IPriceOracle } from "src/lending/oracles/interfaces/IPriceOracle.sol";
import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";

contract PoolBadDebtTest is Test {
    PoolHarness pool;
    PoolAddressProvider provider;
    PoolConfigurator configurator;
    AssetOracleRouter router;
    MockAggregatorV3 wethFeed;
    MockAggregatorV3 wbtcFeed;
    MockAggregatorV3 usdcFeed;
    MockWETH weth;
    MockUSDC usdc;
    MockWBTC wbtc;

    address admin = address(0x1000);
    address alice = address(0x1001);
    address bob = address(0x1002);
    address charlie = address(0x1003);

    event DeficitCreated(address indexed asset, address indexed user, uint256 amount);
    event DeficitCovered(address indexed asset, address indexed backstop, uint256 amount, uint256 scaledSharesBurned);
    event DeficitBackstopUpdated(address indexed previous, address indexed current);

    function setUp() public {
        provider = new PoolAddressProvider(admin);
        configurator = new PoolConfigurator(admin, address(provider));
        pool = new PoolHarness(address(provider));
        router = new AssetOracleRouter(admin);
        weth = new MockWETH();
        usdc = new MockUSDC();
        wbtc = new MockWBTC();
    }

    function _deployUsdcOracleAdapter() internal returns (PushOracleAdapter) {
        usdcFeed = new MockAggregatorV3(1, 8, "MockAggregatorV3::USDC/USD");

        usdcFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: 1e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );

        return new PushOracleAdapter(address(usdcFeed), bytes32("USDC"), bytes32("USD"), 1 hours);
    }

    function _configureUsdcOracle() internal {
        PushOracleAdapter usdcAdapter = _deployUsdcOracleAdapter();

        vm.prank(admin);
        router.setOracleConfig(address(usdc), IPriceOracle(address(usdcAdapter)), bytes32("USDC"), 6);
    }

    function _deployWbtcOracleAdapter() internal returns (PushOracleAdapter) {
        wbtcFeed = new MockAggregatorV3(1, 8, "MockAggregatorV3::WBTC/USD");

        wbtcFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: 50_000e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );

        return new PushOracleAdapter(address(wbtcFeed), bytes32("WBTC"), bytes32("USD"), 1 hours);
    }

    function _configureWbtcOracle() internal {
        PushOracleAdapter wbtcAdapter = _deployWbtcOracleAdapter();

        vm.prank(admin);
        router.setOracleConfig(address(wbtc), IPriceOracle(address(wbtcAdapter)), bytes32("WBTC"), 8);
    }

    function _deployWethOracleAdapter() internal returns (PushOracleAdapter) {
        wethFeed = new MockAggregatorV3(1, 8, "MockAggregatorV3::ETH/USD");

        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: 2000e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );

        return new PushOracleAdapter(address(wethFeed), bytes32("ETH"), bytes32("USD"), 1 hours);
    }

    function _configureWethOracle() internal {
        PushOracleAdapter wethAdapter = _deployWethOracleAdapter();

        vm.prank(admin);
        router.setOracleConfig(address(weth), IPriceOracle(address(wethAdapter)), bytes32("ETH"), 18);
    }

    function _registerMarketContracts() internal {
        vm.startPrank(admin);
        provider.setPool(address(pool));
        provider.setPoolConfigurator(address(configurator));
        provider.setPriceOracle(address(router));
        vm.stopPrank();
    }

    function _initializeWethReserve() internal {
        vm.startPrank(admin);
        configurator.initReserve(address(weth));
        configurator.configureReserve(address(weth), 0.75e18, 0.8e18, 1.05e18, false);
        vm.stopPrank();
    }

    function _initializeWbtcReserve() internal {
        vm.startPrank(admin);
        configurator.initReserve(address(wbtc));
        configurator.configureReserve(address(wbtc), 0.7e18, 0.75e18, 1.05e18, true);
        vm.stopPrank();
    }

    function _initializeUsdcReserve() internal {
        vm.startPrank(admin);
        configurator.initReserve(address(usdc));
        configurator.configureReserve(address(usdc), 0, 0, 0, true);
        vm.stopPrank();
    }

    function _setupWethReserve() internal {
        _configureWethOracle();
        _initializeWethReserve();
    }

    function _setupWbtcReserve() internal {
        _configureWbtcOracle();
        _initializeWbtcReserve();
    }

    function _setupUsdcReserve() internal {
        _configureUsdcOracle();
        _initializeUsdcReserve();
    }

    function _setupUsdcLoan() internal {
        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();

        weth.mint(alice, 1 ether);

        vm.startPrank(alice);
        weth.approve(address(pool), 1 ether);
        pool.supply(address(weth), 1 ether, alice);
        pool.setUserUseReserveAsCollateral(address(weth), true);
        vm.stopPrank();

        usdc.mint(bob, 2000e6);

        vm.startPrank(bob);
        usdc.approve(address(pool), 2000e6);
        pool.supply(address(usdc), 2000e6, bob);
        vm.stopPrank();

        vm.prank(alice);
        pool.borrow(address(usdc), 1000e6, alice);
    }

    function test_recognizeBadDebt_afterCollateralExhaustion() public {
        _setupUsdcLoan();

        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));

        DataTypes.ReserveData memory wethReserve = pool.getReserveData(address(weth));

        ScaledDebtToken debtToken = ScaledDebtToken(usdcReserve.debtToken);

        ScaledSupplyToken supplyToken = ScaledSupplyToken(wethReserve.supplyToken);

        // WETH price collapses from $2,000 to $420.
        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 420e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        // Charlie funds the liquidation.
        usdc.mint(charlie, 400e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 400e6);

        vm.expectEmit(true, true, false, true);
        emit DeficitCreated(address(usdc), alice, 600e6);

        (uint256 repaid, uint256 seized) =
            pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);
        vm.stopPrank();

        assertEq(repaid, 400e6);
        assertEq(seized, 1 ether);

        // All borrower collateral has been exhausted.
        assertEq(supplyToken.scaledBalanceOf(alice), 0);
        assertFalse(pool.isUsingAsCollateral(alice, address(weth)));

        // Remaining bad debt is written off from the borrower's position.
        assertEq(debtToken.scaledBalanceOf(alice), 0);
        assertEq(debtToken.balanceOf(alice), 0);
        assertEq(pool.totalDebt(address(usdc)), 0);

        // The uncollectible debt is recognized at reserve level.
        DataTypes.ReserveData memory reserveAfter = pool.getReserveData(address(usdc));

        assertEq(reserveAfter.state.deficit, 600e6);

        // Recognition does not transfer underlying or restore missing liquidity.
        assertEq(pool.availableLiquidity(address(usdc)), 1400e6);
        assertEq(usdc.balanceOf(usdcReserve.supplyToken), 1400e6);

        // Suppliers still hold their original claims until deficit coverage.
        ScaledSupplyToken aUSDC = ScaledSupplyToken(usdcReserve.supplyToken);

        assertEq(aUSDC.totalSupply(), 2000e6);
    }

    function test_noRecognition_whenCollateralRemains() public {
        _setupUsdcLoan();

        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));

        DataTypes.ReserveData memory wethReserve = pool.getReserveData(address(weth));

        ScaledDebtToken vdUSDC = ScaledDebtToken(usdcReserve.debtToken);

        ScaledSupplyToken aWETH = ScaledSupplyToken(wethReserve.supplyToken);

        // WETH price collapses from $2,000 to $1000.
        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 1000e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        assertEq(pool.getUserAccountData(alice).healthFactorWad, 0.8e18);

        usdc.mint(charlie, 200e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 200e6);

        (uint256 repaid, uint256 seized) = pool.liquidationCall(address(weth), address(usdc), alice, 200e6, false);

        vm.stopPrank();

        assertEq(repaid, 200e6);
        assertEq(seized, 0.21 ether);

        assertEq(aWETH.balanceOf(alice), 0.79 ether);
        assertEq(vdUSDC.balanceOf(alice), 800e6);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 0);

        assertEq(pool.getUserAccountData(alice).healthFactorWad, 0.79e18);
    }

    function test_recognition_handlesMultipleDebtReserves() public {
        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();
        _setupWbtcReserve();

        weth.mint(alice, 1 ether);

        vm.startPrank(alice);
        weth.approve(address(pool), 1 ether);
        pool.supply(address(weth), 1 ether, alice);
        pool.setUserUseReserveAsCollateral(address(weth), true);
        vm.stopPrank();

        usdc.mint(bob, 2000e6);
        wbtc.mint(bob, 0.05e8);

        vm.startPrank(bob);
        usdc.approve(address(pool), 2000e6);
        pool.supply(address(usdc), 2000e6, bob);

        wbtc.approve(address(pool), 0.05e8);
        pool.supply(address(wbtc), 0.05e8, bob);
        vm.stopPrank();

        vm.startPrank(alice);
        pool.borrow(address(usdc), 500e6, alice);
        pool.borrow(address(wbtc), 0.01e8, alice); //~500usdc
        vm.stopPrank();

        DataTypes.ReserveData memory wethReserve = pool.getReserveData(address(weth));
        ScaledSupplyToken aWETH = ScaledSupplyToken(wethReserve.supplyToken);

        assertEq(aWETH.scaledBalanceOf(alice), 1 ether);
        assertTrue(pool.isUsingAsCollateral(alice, address(weth)));

        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));
        DataTypes.ReserveData memory wbtcReserve = pool.getReserveData(address(wbtc));

        ScaledDebtToken vdUSDC = ScaledDebtToken(usdcReserve.debtToken);
        ScaledDebtToken vdWBTC = ScaledDebtToken(wbtcReserve.debtToken);

        assertEq(vdUSDC.scaledBalanceOf(alice), 500e6);
        assertEq(vdWBTC.scaledBalanceOf(alice), 0.01e8);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 0e6);
        assertEq(pool.getReserveData(address(wbtc)).state.deficit, 0e8);

        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 420e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        // Charlie funds the liquidation.
        usdc.mint(charlie, 400e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 400e6);

        (uint256 repaid, uint256 seized) =
            pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);
        vm.stopPrank();

        assertEq(repaid, 400e6);
        assertEq(seized, 1 ether);

        // All borrower collateral has been exhausted.
        assertEq(aWETH.scaledBalanceOf(alice), 0);
        assertFalse(pool.isUsingAsCollateral(alice, address(weth)));

        assertEq(vdUSDC.scaledBalanceOf(alice), 0);
        assertEq(vdWBTC.scaledBalanceOf(alice), 0);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 100e6);
        assertEq(pool.getReserveData(address(wbtc)).state.deficit, 0.01e8);

        // Alice supplies WETH
        //         ↓
        // Alice borrows USDC + WBTC
        //         ↓
        // WETH price collapses
        //         ↓
        // Liquidator exhausts WETH collateral
        //         ↓
        // Remaining USDC debt recognized
        // Remaining WBTC debt recognized
    }

    function test_recognition_preventsRepeatedWriteOff() public {
        _setupUsdcLoan();

        DataTypes.ReserveData memory wethReserve = pool.getReserveData(address(weth));
        ScaledSupplyToken aWETH = ScaledSupplyToken(wethReserve.supplyToken);

        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));
        ScaledDebtToken vdUSDC = ScaledDebtToken(usdcReserve.debtToken);

        assertEq(usdcReserve.state.deficit, 0e6);

        // WETH price collapses from $2,000 to $420.
        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 420e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        // Charlie funds the liquidation.
        usdc.mint(charlie, 400e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 400e6);

        (uint256 repaid, uint256 seized) =
            pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);
        vm.stopPrank();

        assertEq(repaid, 400e6);
        assertEq(seized, 1 ether);

        // All borrower collateral has been exhausted.
        assertEq(aWETH.scaledBalanceOf(alice), 0);
        assertFalse(pool.isUsingAsCollateral(alice, address(weth)));

        // Remaining bad debt is written off from the borrower's position.
        assertEq(vdUSDC.scaledBalanceOf(alice), 0);
        assertEq(vdUSDC.balanceOf(alice), 0);
        assertEq(pool.totalDebt(address(usdc)), 0);

        // The uncollectible debt is recognized at reserve level.
        DataTypes.ReserveData memory reserveAfter = pool.getReserveData(address(usdc));

        assertEq(reserveAfter.state.deficit, 600e6);

        // Recognition does not transfer underlying or restore missing liquidity.
        assertEq(pool.availableLiquidity(address(usdc)), 1400e6);
        assertEq(usdc.balanceOf(usdcReserve.supplyToken), 1400e6);

        // Suppliers still hold their original claims until deficit coverage.
        ScaledSupplyToken aUSDC = ScaledSupplyToken(usdcReserve.supplyToken);

        assertEq(aUSDC.totalSupply(), 2000e6);

        uint256 deficitBefore = pool.getReserveData(address(usdc)).state.deficit;

        vm.prank(charlie);
        vm.expectRevert(abi.encodeWithSelector(Pool.NoDebtPosition.selector, alice, address(usdc)));

        pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, deficitBefore);

        assertEq(vdUSDC.scaledBalanceOf(alice), 0);
    }

    // Supply → Borrow → Liquidation → Deficit Recognition → Deficit Coverage

    // Stakers
    // │
    // ▼
    // StakeToken holds stataUSDC
    // │
    // ▼
    // UmbrellaCore calls StakeToken.slash()
    // │
    // ▼
    // UmbrellaCore receives stataUSDC
    // │
    // ▼
    // StaticAToken.redeemATokens()
    // │
    // ▼
    // UmbrellaCore receives aUSDC
    // │
    // ▼
    // Pool.coverDeficit()
    // │
    // ▼
    // aUSDC claims burned

    address umbrella = address(0x1004);

    function _setupRecognizedUsdcDeficit() internal {
        _setupUsdcLoan();

        // Price collapse.
        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 420e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        usdc.mint(charlie, 400e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 400e6);

        pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);

        vm.stopPrank();
    }

    function _setupUmbrellaStake() internal {
        usdc.mint(umbrella, 600e6);

        vm.startPrank(umbrella);
        usdc.approve(address(pool), 600e6);
        pool.supply(address(usdc), 600e6, umbrella);
        vm.stopPrank();
    }

    function test_coverDeficit_burnsOwnClaims() public {
        _setupRecognizedUsdcDeficit();
        _setupUmbrellaStake();

        // The uncollectible debt is recognized at reserve level.
        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        assertEq(reserve.state.deficit, 600e6);

        // Recognition does not transfer underlying or restore missing liquidity.
        assertEq(pool.availableLiquidity(address(usdc)), 2000e6);
        assertEq(usdc.balanceOf(reserve.supplyToken), 2000e6);

        ScaledSupplyToken aUSDC = ScaledSupplyToken(reserve.supplyToken);

        assertEq(aUSDC.totalSupply(), 2600e6);

        assertEq(aUSDC.balanceOf(bob), 2000e6);

        uint256 deficitBefore = pool.getReserveData(address(usdc)).state.deficit;

        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 bobClaimsBefore = aUSDC.balanceOf(bob);

        uint256 totalClaimsBefore = aUSDC.totalSupply();

        uint256 scaledToBurn = aUSDC.scaledBalanceOf(umbrella);

        vm.prank(address(configurator));
        pool.setDeficitBackstop(umbrella);

        vm.prank(umbrella);
        uint256 covered = pool.coverDeficit(address(usdc), scaledToBurn);

        assertEq(covered, 600e6);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, deficitBefore - covered);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);

        assertEq(aUSDC.balanceOf(bob), bobClaimsBefore);

        assertEq(aUSDC.totalSupply(), totalClaimsBefore - covered);

        assertEq(aUSDC.scaledBalanceOf(umbrella), 0);
    }

    function test_coverDeficit_revertsUnauthorized() public {
        _setupRecognizedUsdcDeficit();
        _setupUmbrellaStake();

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        assertEq(reserve.state.deficit, 600e6);

        assertEq(pool.availableLiquidity(address(usdc)), 2000e6);
        assertEq(usdc.balanceOf(reserve.supplyToken), 2000e6);

        vm.prank(address(configurator));
        pool.setDeficitBackstop(umbrella);

        vm.prank(charlie);
        vm.expectRevert(abi.encodeWithSelector(Pool.OnlyDeficitBackstop.selector, address(charlie)));
        pool.coverDeficit(address(usdc), 600e6);
    }

    function test_coverDeficit_atRaisedIndex() public {
        _setupUsdcLoan();

        skip(365 days);

        // Price collapse.
        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 420e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        usdcFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 1e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        usdc.mint(charlie, 400e6);

        vm.startPrank(charlie);
        usdc.approve(address(pool), 400e6);

        pool.liquidationCall(address(weth), address(usdc), alice, type(uint256).max, false);

        vm.stopPrank();

        _setupUmbrellaStake();

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        ScaledSupplyToken aUSDC = ScaledSupplyToken(reserve.supplyToken);

        uint256 index = pool.currentLiquidityIndex(address(usdc));

        assertGt(index, 1e18);

        uint256 deficitBefore = reserve.state.deficit;
        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 bobClaimsBefore = aUSDC.balanceOf(bob);
        uint256 totalClaimsBefore = aUSDC.totalSupply();

        uint256 scaledToBurn = aUSDC.scaledBalanceOf(umbrella);

        assertGt(deficitBefore, 0);
        assertGt(scaledToBurn, 0);

        vm.prank(address(configurator));
        pool.setDeficitBackstop(umbrella);

        vm.prank(umbrella);
        uint256 covered = pool.coverDeficit(address(usdc), scaledToBurn);

        uint256 deficitAfter = pool.getReserveData(address(usdc)).state.deficit;

        uint256 totalClaimsAfter = aUSDC.totalSupply();

        assertGt(covered, 0);

        assertEq(covered, totalClaimsBefore - totalClaimsAfter);

        assertEq(deficitBefore - deficitAfter, covered);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);

        assertEq(aUSDC.balanceOf(bob), bobClaimsBefore);

        assertEq(aUSDC.scaledBalanceOf(umbrella), 0);
    }
}
