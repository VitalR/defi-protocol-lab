// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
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

contract StaticATokenTest is Test {
    PoolHarness pool;
    PoolAddressProvider provider;
    PoolConfigurator configurator;
    StaticAToken stataToken;
    StaticAToken stataUSDC;
    ScaledSupplyToken aUSDC;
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

    event Deposit(address indexed sender, address indexed owner, uint256 assets, uint256 shares);
    event Withdraw(
        address indexed sender, address indexed receiver, address indexed owner, uint256 assets, uint256 shares
    );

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

    function _setupStaticAToken() internal {
        aUSDC = ScaledSupplyToken(pool.getReserveData(address(usdc)).supplyToken);
        stataUSDC = new StaticAToken(usdc, pool, aUSDC);
    }

    function test_deposit_suppliesUnderlyingToPool() public {
        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();
        _setupStaticAToken();

        // User USDC
        //     ↓
        // StaticAToken receives USDC
        //     ↓
        // Pool.supply(USDC, assets, StaticAToken)
        //     ↓
        // aUSDC minted to StaticAToken
        //     ↓
        // StaticAToken mints stataUSDC to receiver

        usdc.mint(bob, 1000e6);
        assertEq(usdc.balanceOf(bob), 1000e6);
        assertEq(aUSDC.balanceOf(bob), 0);
        assertEq(stataUSDC.balanceOf(bob), 0);

        uint256 shares = stataUSDC.previewDeposit(1000e6);

        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 1000e6);

        vm.expectEmit(true, true, false, true, address(stataUSDC));
        emit Deposit(bob, bob, 1000e6, 1000e6);
        stataUSDC.deposit(1000e6, bob);
        vm.stopPrank();

        assertEq(aUSDC.balanceOf(bob), 0);
        assertEq(aUSDC.balanceOf(address(stataUSDC)), 1000e6);
        assertEq(aUSDC.scaledBalanceOf(address(stataUSDC)), 1000e6);

        assertEq(stataUSDC.balanceOf(bob), 1000e6);
        assertEq(usdc.balanceOf(bob), 0e6);
        assertEq(usdc.balanceOf(address(pool)), 0e6);
        assertEq(usdc.balanceOf(address(aUSDC)), 1000e6);

        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));

        assertEq(usdcReserve.state.availableLiquidity, shares);
    }

    function _setupFundedStaticPosition() internal {
        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();
        _setupStaticAToken();

        usdc.mint(bob, 1000e6);
        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 1000e6);
        stataUSDC.deposit(1000e6, bob);
        vm.stopPrank();
    }

    function test_redeem_withdrawsUnderlying() public {
        _setupFundedStaticPosition();

        assertEq(aUSDC.balanceOf(bob), 0);
        assertEq(aUSDC.balanceOf(address(stataUSDC)), 1000e6);
        assertEq(aUSDC.scaledBalanceOf(address(stataUSDC)), 1000e6);

        assertEq(stataUSDC.balanceOf(bob), 1000e6);
        assertEq(usdc.balanceOf(bob), 0e6);
        assertEq(usdc.balanceOf(address(pool)), 0e6);
        assertEq(usdc.balanceOf(address(aUSDC)), 1000e6);

        vm.startPrank(bob);
        // usdc.approve(address(stataUSDC), 1000e6);

        vm.expectEmit(true, true, false, true, address(stataUSDC));
        emit Withdraw(bob, bob, address(stataUSDC), 1000e6, 1000e6);
        stataUSDC.withdraw(1000e6, bob, bob);
        vm.stopPrank();

        // User burns stataUSDC
        //     ↓
        // StaticAToken calls Pool.withdraw()
        //     ↓
        // Pool burns StaticAToken's aUSDC shares
        //     ↓
        // USDC transferred to StaticAToken
        //     ↓
        // StaticAToken transfers USDC to receiver

        assertEq(stataUSDC.balanceOf(bob), 0e6);

        assertEq(aUSDC.balanceOf(bob), 0);
        assertEq(aUSDC.balanceOf(address(stataUSDC)), 0e6);
        assertEq(aUSDC.scaledBalanceOf(address(stataUSDC)), 0e6);

        assertEq(usdc.balanceOf(address(pool)), 0e6);
        assertEq(usdc.balanceOf(address(aUSDC)), 0e6);

        assertEq(usdc.balanceOf(bob), 1000e6);
    }

    function _setupUsdcLoanViaStaticAToken() internal {
        _registerMarketContracts();
        _setupWethReserve();
        _setupUsdcReserve();
        _setupStaticAToken();

        // Alice supplies collateral.
        weth.mint(alice, 1 ether);

        vm.startPrank(alice);
        weth.approve(address(pool), 1 ether);
        pool.supply(address(weth), 1 ether, alice);
        pool.setUserUseReserveAsCollateral(address(weth), true);
        vm.stopPrank();

        // Bob provides lending liquidity through StaticAToken.
        usdc.mint(bob, 2000e6);

        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 2000e6);
        stataUSDC.deposit(2000e6, bob);
        vm.stopPrank();

        // Alice borrows and creates utilization.
        vm.prank(alice);
        pool.borrow(address(usdc), 1000e6, alice);
    }

    function _advanceOneYear() internal {
        skip(365 days);

        wethFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 2000e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );

        usdcFeed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 2, answer: 1e8, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 2
            })
        );
    }

    function test_indexGrowth_doesNotRebaseStaticBalance() public {
        _setupUsdcLoanViaStaticAToken();

        assertEq(pool.currentLiquidityIndex(address(usdc)), 1e18);

        uint256 sharesBefore = stataUSDC.balanceOf(bob);
        uint256 assetsBefore = stataUSDC.totalAssets();

        uint256 claimBefore = stataUSDC.convertToAssets(sharesBefore);

        _advanceOneYear();

        uint256 claimAfter = stataUSDC.convertToAssets(sharesBefore);

        // Static shares unchanged  & Redeemable value increased
        assertGt(claimAfter, claimBefore);
        assertEq(stataUSDC.balanceOf(bob), sharesBefore);

        assertEq(pool.currentLiquidityIndex(address(usdc)), 1.02025e18);

        assertEq(stataUSDC.balanceOf(bob), sharesBefore);
        assertGt(stataUSDC.totalAssets(), assetsBefore);

        assertGt(stataUSDC.convertToAssets(sharesBefore), stataUSDC.convertToAssets(sharesBefore - 1));
    }

    function test_deposit_atRaisedLiquidityIndex() public {
        _setupUsdcLoanViaStaticAToken();

        uint256 bobSharesBefore = stataUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stataUSDC.convertToAssets(bobSharesBefore);

        _advanceOneYear();

        uint256 indexBefore = pool.currentLiquidityIndex(address(usdc));

        assertGt(indexBefore, 1e18);

        uint256 bobClaimAfter = stataUSDC.convertToAssets(bobSharesBefore);

        assertGt(bobClaimAfter, bobClaimBefore);

        // Charlie joins AFTER lending interest has accrued.
        usdc.mint(charlie, 1000e6);

        uint256 preview = stataUSDC.previewDeposit(1000e6);

        uint256 backingBefore = stataUSDC.totalAssets();
        uint256 supplyBefore = stataUSDC.totalSupply();

        vm.startPrank(charlie);
        usdc.approve(address(stataUSDC), 1000e6);
        uint256 mintedShares = stataUSDC.deposit(1000e6, charlie);
        vm.stopPrank();

        assertEq(mintedShares, preview);
        assertEq(stataUSDC.balanceOf(charlie), mintedShares);

        uint256 backingAfter = stataUSDC.totalAssets();
        uint256 supplyAfter = stataUSDC.totalSupply();

        assertEq(supplyAfter - supplyBefore, mintedShares);

        // Underlying reserve backing must increase.
        assertGt(backingAfter, backingBefore);

        // Charlie must not receive 1:1 shares at an increased share price.
        assertLt(mintedShares, 1000e6);

        // Bob's existing shares must not be diluted by Charlie.
        assertEq(stataUSDC.balanceOf(bob), bobSharesBefore);

        // Check exact backing and rounding separately.
        assertGt(stataUSDC.totalAssets(), 2000e6);
    }

    function test_mint_atRaisedLiquidityIndex() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        // Bob deposits 2,000 USDC
        //     ↓
        // Alice borrows 1,000 USDC
        //     ↓
        // 365 days → liquidityIndex > 1e18
        //     ↓
        // Charlie calls mint(500e6, charlie)
        //     ↓
        // Charlie receives exactly 500e6 stataUSDC shares

        assertGt(pool.currentLiquidityIndex(address(usdc)), 1e18);

        uint256 requestedShares = 500e6;
        uint256 requiredAssets = stataUSDC.previewMint(requestedShares);

        uint256 backingBefore = stataUSDC.totalAssets();
        uint256 supplyBefore = stataUSDC.totalSupply();

        uint256 bobSharesBefore = stataUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stataUSDC.previewRedeem(bobSharesBefore);
        uint256 cashBefore = pool.availableLiquidity(address(usdc));
        uint256 redeemClaimBobBefore = stataUSDC.maxRedeem(bob);

        // Charlie mints 500e6 static shares.
        usdc.mint(charlie, requiredAssets);

        vm.startPrank(charlie);
        usdc.approve(address(stataUSDC), requiredAssets);

        uint256 spentAssets = stataUSDC.mint(requestedShares, charlie);
        vm.stopPrank();

        assertEq(spentAssets, requiredAssets);
        assertEq(stataUSDC.balanceOf(charlie), requestedShares);
        assertEq(stataUSDC.totalSupply() - supplyBefore, requestedShares);

        uint256 backingAfter = stataUSDC.totalAssets();
        assertGt(backingAfter, backingBefore);

        uint256 bobSharesAfter = stataUSDC.balanceOf(bob);
        uint256 bobClaimAfter = stataUSDC.previewRedeem(bobSharesAfter);

        assertEq(bobSharesAfter, bobSharesBefore);
        assertGe(bobClaimAfter, bobClaimBefore);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore + spentAssets);

        assertGt(stataUSDC.maxRedeem(bob), redeemClaimBobBefore);
    }

    function test_withdraw_atRaisedLiquidityIndex() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 assetsToWithdraw = 300e6;
        uint256 expectedShares = stataUSDC.previewWithdraw(assetsToWithdraw);

        uint256 sharesBefore = stataUSDC.balanceOf(bob);
        uint256 usdcBefore = usdc.balanceOf(bob);

        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        // Snapshot BEFORE withdrawal.
        uint256 indexBefore = pool.currentLiquidityIndex(address(usdc));
        uint256 scaledBefore = aUSDC.scaledBalanceOf(address(stataUSDC));

        vm.prank(bob);
        uint256 burnedShares = stataUSDC.withdraw(assetsToWithdraw, bob, bob);

        // Snapshot AFTER withdrawal.
        uint256 scaledAfter = aUSDC.scaledBalanceOf(address(stataUSDC));

        uint256 expectedScaledBurn = Math.mulDiv(assetsToWithdraw, 1e18, indexBefore, Math.Rounding.Ceil);

        assertEq(burnedShares, expectedShares);

        assertEq(stataUSDC.balanceOf(bob), sharesBefore - burnedShares);

        assertEq(usdc.balanceOf(bob), usdcBefore + assetsToWithdraw);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore - assetsToWithdraw);

        assertEq(scaledBefore - scaledAfter, expectedScaledBurn);
    }

    function test_redeem_atRaisedLiquidityIndex() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 sharesToRedeem = 250e6;
        uint256 expectedAssets = stataUSDC.previewRedeem(sharesToRedeem);

        uint256 bobSharesBefore = stataUSDC.balanceOf(bob);
        uint256 bobUsdcBefore = usdc.balanceOf(bob);

        vm.prank(bob);
        uint256 receivedAssets = stataUSDC.redeem(sharesToRedeem, bob, bob);

        assertEq(receivedAssets, expectedAssets);
        assertEq(stataUSDC.balanceOf(bob), bobSharesBefore - sharesToRedeem);
        assertEq(usdc.balanceOf(bob), bobUsdcBefore + receivedAssets);
    }

    function test_maxWithdraw_maxRedeem_respectAvailableLiquidity() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 cash = pool.availableLiquidity(address(usdc));

        uint256 maxShares = stataUSDC.maxRedeem(bob);
        uint256 maxAssets = stataUSDC.maxWithdraw(bob);

        // The maximum redeemable shares must not
        // correspond to more USDC than available.
        assertLe(stataUSDC.previewRedeem(maxShares), cash);

        // Cannot withdraw more than available reserve cash.
        assertLe(maxAssets, cash);

        // Must not require burning more shares than Bob owns.
        assertLe(stataUSDC.previewWithdraw(maxAssets), stataUSDC.balanceOf(bob));

        // The computed maximums should be usable.
        assertGt(maxShares, 0);
        assertGt(maxAssets, 0);
    }

    function test_maxWithdraw_isExecutable() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 maxAssets = stataUSDC.maxWithdraw(bob);

        assertGt(maxAssets, 0);

        vm.prank(bob);
        stataUSDC.withdraw(maxAssets, bob, bob);
    }

    function test_maxRedeem_isExecutable() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 maxShares = stataUSDC.maxRedeem(bob);

        assertGt(maxShares, 0);

        vm.prank(bob);
        stataUSDC.redeem(maxShares, bob, bob);
    }

    function test_secondDepositor_doesNotCapturePriorYield() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 bobShares = stataUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stataUSDC.previewRedeem(bobShares);

        uint256 charlieDeposit = 1000e6;
        uint256 charlieUSDCBefore = charlieDeposit;

        usdc.mint(charlie, charlieDeposit);

        vm.startPrank(charlie);
        usdc.approve(address(stataUSDC), charlieDeposit);

        uint256 charlieShares = stataUSDC.deposit(charlieDeposit, charlie);

        vm.stopPrank();

        uint256 bobClaimAfter = stataUSDC.previewRedeem(bobShares);
        uint256 charlieClaim = stataUSDC.previewRedeem(charlieShares);

        assertEq(stataUSDC.balanceOf(bob), bobShares);

        // Existing depositor must not lose redeemable value.
        assertGe(bobClaimAfter, bobClaimBefore);

        // New depositor must not capture historical yield.
        assertLe(charlieClaim, charlieUSDCBefore);

        // Share price is above 1 after interest accrual.
        assertLt(charlieShares, charlieDeposit);
    }

    function testFuzz_depositRedeem_noInstantProfit(uint256 amount) public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        amount = bound(amount, 1e6, 100_000e6);

        usdc.mint(charlie, amount);

        uint256 balanceBefore = usdc.balanceOf(charlie);

        vm.startPrank(charlie);
        usdc.approve(address(stataUSDC), amount);

        uint256 shares = stataUSDC.deposit(amount, charlie);

        assertGt(shares, 0);

        // Redeem only if the reserve has enough liquidity.
        uint256 expectedOut = stataUSDC.previewRedeem(shares);

        if (expectedOut <= pool.availableLiquidity(address(usdc))) {
            stataUSDC.redeem(shares, charlie, charlie);

            uint256 balanceAfter = usdc.balanceOf(charlie);

            assertLe(balanceAfter, balanceBefore);
        }

        vm.stopPrank();
    }

    function test_donation_doesNotAllowValueExtraction() public {
        _setupFundedStaticPosition();

        // Bob already owns 1,000 stataUSDC shares.
        uint256 bobShares = stataUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stataUSDC.previewRedeem(bobShares);

        // Alice supplies USDC directly to Pool, receiving aUSDC.
        uint256 donation = 100e6;

        usdc.mint(alice, donation);

        vm.startPrank(alice);
        usdc.approve(address(pool), donation);
        pool.supply(address(usdc), donation, alice);

        // Donate aUSDC directly to StaticAToken.
        aUSDC.transfer(address(stataUSDC), donation);
        vm.stopPrank();

        uint256 bobClaimAfterDonation = stataUSDC.previewRedeem(bobShares);

        assertGt(bobClaimAfterDonation, bobClaimBefore);

        // Charlie enters AFTER the donation.
        uint256 depositAmount = 200e6;
        usdc.mint(charlie, depositAmount);

        vm.startPrank(charlie);
        usdc.approve(address(stataUSDC), depositAmount);

        uint256 shares = stataUSDC.deposit(depositAmount, charlie);

        uint256 redeemed = stataUSDC.redeem(shares, charlie, charlie);
        vm.stopPrank();

        // Charlie must not extract the donated value.
        assertLe(redeemed, depositAmount);
    }

    function test_delegatedWithdraw_requiresAllowance() public {
        _setupFundedStaticPosition();

        uint256 bobSharesBefore = stataUSDC.balanceOf(bob);
        uint256 assets = 100e6;

        // Charlie attempts unauthorized withdrawal.
        vm.startPrank(charlie);

        vm.expectRevert();
        stataUSDC.withdraw(assets, charlie, bob);

        vm.stopPrank();

        assertEq(stataUSDC.balanceOf(bob), bobSharesBefore);

        // Bob explicitly approves Charlie to spend static shares.
        uint256 requiredShares = stataUSDC.previewWithdraw(assets);

        vm.prank(bob);
        stataUSDC.approve(charlie, requiredShares);

        vm.prank(charlie);
        uint256 burnedShares = stataUSDC.withdraw(assets, charlie, bob);

        assertEq(burnedShares, requiredShares);
        assertEq(stataUSDC.balanceOf(bob), bobSharesBefore - burnedShares);
        assertEq(usdc.balanceOf(charlie), assets);
    }

    function test_redeemATokens_returnsATokensWithoutWithdrawingUSDC() public {
        _setupFundedStaticPosition();

        uint256 shares = 400e6;
        uint256 expectedAssets = stataUSDC.previewRedeem(shares);

        uint256 cashBefore = pool.availableLiquidity(address(usdc));
        uint256 bobUSDCBefore = usdc.balanceOf(bob);
        uint256 bobATokenBefore = aUSDC.balanceOf(bob);

        vm.prank(bob);
        uint256 received = stataUSDC.redeemATokens(shares, bob, bob);

        assertEq(received, expectedAssets);
        assertEq(stataUSDC.balanceOf(bob), 600e6);

        assertEq(aUSDC.balanceOf(bob), bobATokenBefore + received);

        assertEq(usdc.balanceOf(bob), bobUSDCBefore);
        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);
    }

    function test_redeemATokens_withHithLiquidityIndex() public {
        _setupUsdcLoanViaStaticAToken();
        _advanceOneYear();

        uint256 shares = 300e6;
        uint256 expectedAssets = stataUSDC.previewRedeem(shares);

        uint256 scaledBefore = aUSDC.scaledBalanceOf(address(stataUSDC));

        uint256 backingBefore = stataUSDC.totalAssets();
        uint256 supplyBefore = stataUSDC.totalSupply();
        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        vm.prank(bob);
        uint256 received = stataUSDC.redeemATokens(shares, bob, bob);

        uint256 scaledAfter = aUSDC.scaledBalanceOf(address(stataUSDC));

        assertEq(received, expectedAssets);
        assertEq(stataUSDC.totalSupply(), supplyBefore - shares);

        assertLt(scaledAfter, scaledBefore);
        assertLt(stataUSDC.totalAssets(), backingBefore);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);

        uint256 index = pool.currentLiquidityIndex(address(usdc));

        uint256 expectedScaled = Math.mulDiv(received, 1e18, index, Math.Rounding.Ceil);

        assertEq(scaledBefore - scaledAfter, expectedScaled);
    }
}
