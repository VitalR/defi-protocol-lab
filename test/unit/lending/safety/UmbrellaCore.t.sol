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

import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
import { StakeToken } from "src/lending/safety/StakeToken.sol";
import { UmbrellaCore } from "src/lending/safety/UmbrellaCore.sol";

contract UmbrellaCoreTest is Test {
    PoolHarness pool;
    PoolAddressProvider provider;
    PoolConfigurator configurator;

    ScaledSupplyToken aUSDC;
    StaticAToken stataUSDC;
    StakeToken stkUSDC;
    UmbrellaCore umbrella;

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
    address dave = address(0x1004);
    address eve = address(0x1005);

    event DeficitCreated(address indexed asset, address indexed user, uint256 amount);
    event DeficitCovered(address indexed asset, address indexed backstop, uint256 amount, uint256 scaledSharesBurned);
    event DeficitBackstopUpdated(address indexed previous, address indexed current);

    // 1. Deploy Pool, Provider, StaticAToken
    //                  ↓
    // 2. Deploy UmbrellaCore(provider, USDC, StaticAToken)
    //                  ↓
    // 3. Deploy StakeToken(stataUSDC, UmbrellaCore, minAssets)
    //                  ↓
    // 4. UmbrellaCore.initializeStakeToken(StakeToken)
    //                  ↓
    // 5. Configurator → Pool.setDeficitBackstop(UmbrellaCore)
    //                  ↓
    // 6. Integration ready

    function setUp() public {
        provider = new PoolAddressProvider(admin);
        configurator = new PoolConfigurator(admin, address(provider));
        pool = new PoolHarness(address(provider));

        router = new AssetOracleRouter(admin);
        weth = new MockWETH();
        wbtc = new MockWBTC();
        usdc = new MockUSDC();

        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();

        aUSDC = ScaledSupplyToken(pool.getReserveData(address(usdc)).supplyToken);
        stataUSDC = new StaticAToken(usdc, pool, aUSDC);

        umbrella = new UmbrellaCore(admin, provider, usdc, stataUSDC);

        stkUSDC = new StakeToken(stataUSDC, address(umbrella), 100e6, provider);
    }

    function _initializeStakeToken() internal {
        vm.prank(admin);
        umbrella.initializeStakeToken(stkUSDC);
    }

    function _setDeficitBackstop() internal {
        vm.prank(address(configurator));
        pool.setDeficitBackstop(address(umbrella));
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
        // _registerMarketContracts();
        // _setupWethReserve();
        // _setupUsdcReserve();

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

    // Supply → Borrow → Liquidation → Deficit Recognition → Deficit Coverage

    // End-to-end flow:
    //
    // Staker deposits USDC into StaticAToken
    //    │
    //    ▼
    // StaticAToken supplies USDC to Pool
    //    │
    //    ▼
    // Pool mints rebasing aUSDC to StaticAToken
    //    │
    //    ▼
    // StaticAToken mints non-rebasing stataUSDC shares to Staker
    //    │
    //    ▼
    // Staker deposits stataUSDC into StakeToken
    //    │
    //    ▼
    // StakeToken holds stataUSDC and mints stkUSDC shares to Staker
    //    │
    //    ▼
    // Borrower becomes insolvent after liquidation
    //    │
    //    ▼
    // Pool recognizes remaining bad debt as reserve deficit
    //    │
    //    ▼
    // Keeper calls UmbrellaCore.coverDeficit()
    //    │
    //    ▼
    // UmbrellaCore calls StakeToken.slash()
    //    │
    //    ▼
    // StakeToken transfers stataUSDC to UmbrellaCore
    // (stkUSDC shares remain unchanged; backing per share decreases)
    //    │
    //    ▼
    // UmbrellaCore calls StaticAToken.redeemATokens()
    //    │
    //    ▼
    // StaticAToken burns stataUSDC shares
    // and transfers rebasing aUSDC to UmbrellaCore
    // (no underlying USDC withdrawal)
    //    │
    //    ▼
    // UmbrellaCore measures received scaled aUSDC
    //    │
    //    ▼
    // UmbrellaCore calls Pool.coverDeficit(scaledShares)
    //    │
    //    ▼
    // Pool burns UmbrellaCore's scaled aUSDC claims
    //    │
    //    ▼
    // Reserve deficit decreases by actual liabilities burned
    //    │
    //    ▼
    // Result:
    // - Ordinary suppliers retain their aUSDC claims
    // - Pool available liquidity remains unchanged during coverage
    // - Stakers absorb the loss through reduced stkUSDC share value
    // - All coverage operations execute atomically

    function test_coverDeficit_e2e() public {
        _initializeStakeToken();
        _setDeficitBackstop();

        usdc.mint(dave, 600e6);
        vm.startPrank(dave);
        usdc.approve(address(stataUSDC), 600e6);
        stataUSDC.deposit(600e6, dave);

        stataUSDC.approve(address(stkUSDC), 600e6);
        stkUSDC.deposit(600e6, dave);
        vm.stopPrank();

        _setupRecognizedUsdcDeficit();

        (uint256 deficit, uint256 maxSlashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, 600e6);
        assertEq(maxSlashable, 500e6);

        uint256 expectedCoverage = umbrella.previewCoverage(maxSlashable);

        assertEq(expectedCoverage, 500e6);

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        assertEq(reserve.state.deficit, 600e6);

        uint256 deficitBefore = reserve.state.deficit;
        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 bobClaimsBefore = aUSDC.balanceOf(bob);
        uint256 totalClaimsBefore = aUSDC.totalSupply();

        uint256 daveSharesBefore = stkUSDC.balanceOf(dave);
        uint256 daveStakeValueBefore = stkUSDC.previewRedeem(daveSharesBefore);

        uint256 stakeAssetsBefore = stkUSDC.totalAssets();
        uint256 stakeSupplyBefore = stkUSDC.totalSupply();

        uint256 covered = umbrella.coverDeficit(maxSlashable);

        assertEq(covered, expectedCoverage);

        // Deficit reduced by actual coverage.
        assertEq(pool.getReserveData(address(usdc)).state.deficit, deficitBefore - covered);

        // No USDC liquidity was withdrawn.
        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);

        // Ordinary supplier retains their claims.
        assertEq(aUSDC.balanceOf(bob), bobClaimsBefore);

        // Total lending liabilities decrease.
        assertEq(aUSDC.totalSupply(), totalClaimsBefore - covered);

        // StakeToken loses slashable capital.
        assertEq(stkUSDC.totalAssets(), stakeAssetsBefore - 500e6);

        // Staking shares are not burned.
        assertEq(stkUSDC.totalSupply(), stakeSupplyBefore);
        assertEq(stkUSDC.balanceOf(dave), daveSharesBefore);

        // Staker bears the economic loss.
        assertLt(stkUSDC.previewRedeem(daveSharesBefore), daveStakeValueBefore);

        // No unaccounted scaled aUSDC remains in UmbrellaCore.
        assertEq(aUSDC.scaledBalanceOf(address(umbrella)), 0);

        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);

        // Keeper lifecycle:

        // Query capacity
        //     ↓
        // Preview selected slash
        //     ↓
        // Execute coverage
        //     ↓
        // Verify actual == preview
        //     ↓
        // Query remaining capacity

        (uint256 deficitAfter, uint256 maxSlashableAfter) = umbrella.getCoverageCapacity();

        assertEq(deficitAfter, 100e6);
        assertEq(maxSlashableAfter, 0);
    }

    function test_coverDeficit_revertsWhenSlashExceedsLimit() public {
        _initializeStakeToken();
        _setDeficitBackstop();

        usdc.mint(dave, 600e6);
        vm.startPrank(dave);
        usdc.approve(address(stataUSDC), 600e6);
        stataUSDC.deposit(600e6, dave);

        stataUSDC.approve(address(stkUSDC), 600e6);
        stkUSDC.deposit(600e6, dave);
        vm.stopPrank();

        _setupRecognizedUsdcDeficit();

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 600e6);

        vm.expectRevert(abi.encodeWithSelector(StakeToken.SlashExceedsLimit.selector, 600e6, 500e6));
        umbrella.coverDeficit(600e6);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 600e6);
    }

    function test_coverDeficit_e2e_atRaisedIndex() public {
        _initializeStakeToken();
        _setDeficitBackstop();

        usdc.mint(dave, 600e6);
        vm.startPrank(dave);
        usdc.approve(address(stataUSDC), 600e6);
        stataUSDC.deposit(600e6, dave);

        stataUSDC.approve(address(stkUSDC), 600e6);
        stkUSDC.deposit(600e6, dave);
        vm.stopPrank();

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

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        assertEq(reserve.state.deficit, 639_230_770);

        uint256 deficitBefore = reserve.state.deficit;
        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 bobClaimsBefore = aUSDC.balanceOf(bob);
        uint256 totalClaimsBefore = aUSDC.totalSupply();

        uint256 daveSharesBefore = stkUSDC.balanceOf(dave);
        uint256 daveStakeValueBefore = stkUSDC.previewRedeem(daveSharesBefore);

        uint256 stakeAssetsBefore = stkUSDC.totalAssets();
        uint256 stakeSupplyBefore = stkUSDC.totalSupply();

        assertGt(pool.currentLiquidityIndex(address(usdc)), 1e18);

        (uint256 deficit, uint256 maxSlashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, reserve.state.deficit);
        assertEq(maxSlashable, 500e6);

        uint256 quotedCoverage = umbrella.previewCoverage(maxSlashable);

        uint256 covered = umbrella.coverDeficit(maxSlashable);

        assertEq(covered, quotedCoverage);

        assertGt(reserve.state.liquidityIndex, 1e18);
        assertGt(reserve.state.deficit, 0);

        assertGt(covered, maxSlashable);
        assertEq(covered, quotedCoverage);

        // Deficit reduced by actual coverage.
        assertEq(pool.getReserveData(address(usdc)).state.deficit, deficitBefore - covered);

        // No USDC liquidity was withdrawn.
        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);

        // Ordinary supplier retains their claims.
        assertEq(aUSDC.balanceOf(bob), bobClaimsBefore);

        // Total lending liabilities decrease.
        assertEq(aUSDC.totalSupply(), totalClaimsBefore - covered);

        // StakeToken loses slashable capital.
        assertEq(stkUSDC.totalAssets(), stakeAssetsBefore - 500e6);

        // Staking shares are not burned.
        assertEq(stkUSDC.totalSupply(), stakeSupplyBefore);
        assertEq(stkUSDC.balanceOf(dave), daveSharesBefore);

        // Staker bears the economic loss.
        assertLt(stkUSDC.previewRedeem(daveSharesBefore), daveStakeValueBefore);

        // No unaccounted scaled aUSDC remains in UmbrellaCore.
        assertEq(aUSDC.scaledBalanceOf(address(umbrella)), 0);

        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);
    }

    function _depositStatic(address user, uint256 amount) internal {
        usdc.mint(user, amount);

        vm.startPrank(user);
        usdc.approve(address(stataUSDC), amount);
        stataUSDC.deposit(amount, user);
        vm.stopPrank();
    }

    function test_coverDeficit_raisedIndex_preservesStaticBacking() public {
        _initializeStakeToken();
        _setDeficitBackstop();

        usdc.mint(dave, 600e6);
        vm.startPrank(dave);
        usdc.approve(address(stataUSDC), 600e6);
        stataUSDC.deposit(600e6, dave);

        stataUSDC.approve(address(stkUSDC), 600e6);
        stkUSDC.deposit(600e6, dave);
        vm.stopPrank();

        _depositStatic(eve, 500e6);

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

        uint256 eveShares = stataUSDC.balanceOf(eve);

        uint256 eveValueBefore = stataUSDC.previewRedeem(eveShares);

        uint256 staticAssetsBefore = stataUSDC.totalAssets();
        uint256 staticSupplyBefore = stataUSDC.totalSupply();

        uint256 wrapperScaledBefore = aUSDC.scaledBalanceOf(address(stataUSDC));

        uint256 indexBefore = pool.currentLiquidityIndex(address(usdc));

        assertGe(stataUSDC.totalAssets(), stataUSDC.previewRedeem(stataUSDC.totalSupply()));

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(usdc));

        uint256 covered = umbrella.coverDeficit(500e6);

        assertGt(reserve.state.liquidityIndex, 1e18);
        assertGt(reserve.state.deficit, 0);

        assertEq(covered, 505_244_537);

        // No unaccounted scaled aUSDC remains in UmbrellaCore.
        assertEq(aUSDC.scaledBalanceOf(address(umbrella)), 0);

        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);

        // Eve
        uint256 eveValueAfter = stataUSDC.previewRedeem(eveShares);

        uint256 wrapperScaledAfter = aUSDC.scaledBalanceOf(address(stataUSDC));

        assertEq(pool.currentLiquidityIndex(address(usdc)), indexBefore);

        // Eve's static shares were not touched.
        assertEq(stataUSDC.balanceOf(eve), eveShares);

        // Slashing Dave must not dilute Eve.
        assertGe(eveValueAfter, eveValueBefore);

        // The wrapper lost aUSDC backing corresponding to redeemed shares.
        assertLt(wrapperScaledAfter, wrapperScaledBefore);

        // Exact number of static shares burned.
        assertEq(stataUSDC.totalSupply(), staticSupplyBefore - 500e6);

        assertLt(stataUSDC.totalAssets(), staticAssetsBefore);

        assertGt(covered, 0);
    }

    function test_coverDeficit_revertsAtomically_whenCoverageExceedsDeficit() public {
        _initializeStakeToken();
        _setDeficitBackstop();

        _depositStatic(dave, 1000e6);

        vm.startPrank(dave);
        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, dave);
        vm.stopPrank();

        _setupRecognizedUsdcDeficit();

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 600e6);

        uint256 stakeAssetsBefore = stkUSDC.totalAssets();
        uint256 stakeSharesBefore = stkUSDC.balanceOf(dave);
        uint256 staticSharesBefore = stataUSDC.totalSupply();
        uint256 aTokenSupplyBefore = aUSDC.scaledTotalSupply();
        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 stakedTokensBefore = stataUSDC.balanceOf(address(stkUSDC));

        (uint256 deficit, uint256 maxSlashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, 600e6);
        assertEq(maxSlashable, 900e6);

        vm.expectRevert(abi.encodeWithSelector(UmbrellaCore.CoverageExceedsAvailableDeficit.selector, 700e6, 600e6));

        umbrella.previewCoverage(700e6);

        vm.expectRevert(abi.encodeWithSelector(Pool.CoverageExceedsDeficit.selector, 700e6, 600e6));
        umbrella.coverDeficit(700e6);

        // Every intermediate change must be rolled back.
        assertEq(stkUSDC.totalAssets(), stakeAssetsBefore);
        assertEq(stkUSDC.balanceOf(dave), stakeSharesBefore);

        assertEq(stataUSDC.balanceOf(address(stkUSDC)), stakedTokensBefore);

        assertEq(stataUSDC.totalSupply(), staticSharesBefore);
        assertEq(aUSDC.scaledTotalSupply(), aTokenSupplyBefore);

        assertEq(aUSDC.scaledBalanceOf(address(umbrella)), 0);
        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 600e6);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);
    }

    function test_getCoverageCapacity_returnsZeroWhenNotConfigured() public {
        // StakeToken exists, but is not registered in UmbrellaCore.
        (uint256 deficit, uint256 slashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, 0);
        assertEq(slashable, 0);

        _initializeStakeToken();

        // Pool has not registered UmbrellaCore as deficitBackstop.
        (deficit, slashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, 0);
        assertEq(slashable, 0);

        _setDeficitBackstop();

        // No recognized bad debt yet.
        (deficit, slashable) = umbrella.getCoverageCapacity();

        assertEq(deficit, 0);
        assertEq(slashable, 0);
    }
}
