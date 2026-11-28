// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";
import { ERC4626 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
import { StakeToken } from "src/lending/safety/StakeToken.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { LiquidationMath } from "src/lending/libraries/LiquidationMath.sol";
import { DecimalMath, Math } from "src/common/math/DecimalMath.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";
import { MockWBTC } from "test/mocks/MockWBTC.sol";
import { MockRWD } from "test/mocks/MockRWD.sol";
import { MockERC20Decimals } from "test/mocks/MockERC20Decimals.sol";
import { MockFeeOnTransferERC20 } from "test/mocks/MockFeeOnTransferERC20.sol";
import { PoolHarness } from "test/helpers/PoolHarness.sol";

import { AssetOracleRouter } from "src/lending/oracles/AssetOracleRouter.sol";
import { PushOracleAdapter } from "src/lending/oracles/adapters/PushOracleAdapter.sol";
import { IPriceOracle } from "src/lending/oracles/interfaces/IPriceOracle.sol";
import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";

contract StakeTokenTest is Test {
    PoolHarness pool;
    PoolAddressProvider provider;
    PoolConfigurator configurator;
    ScaledSupplyToken aUSDC;
    StaticAToken stataToken;
    StaticAToken stataUSDC;
    StakeToken stkUSDC;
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
    address umbrella = address(0x1004);

    event CooldownActivated(address indexed user, uint256 shares, uint40 end);
    event Slashed(uint256 assets, uint256 remainingAssets);

    function setUp() public {
        provider = new PoolAddressProvider(admin);
        configurator = new PoolConfigurator(admin, address(provider));
        pool = new PoolHarness(address(provider));
        router = new AssetOracleRouter(admin);
        weth = new MockWETH();
        usdc = new MockUSDC();
        wbtc = new MockWBTC();

        vm.etch(umbrella, hex"00"); // EVM opcode STOP => umbrella.code.length > 0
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

    function _setupFundedStaticPosition() internal {
        _registerMarketContracts();
        _setupUsdcReserve();
        _setupStaticAToken();

        usdc.mint(bob, 1000e6);
        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 1000e6);
        stataUSDC.deposit(1000e6, bob);
        vm.stopPrank();
    }

    function _setupStakeToken() internal {
        stkUSDC = new StakeToken(stataUSDC, umbrella, 100e6, provider);
    }

    function test_stake_mintsShares() public {
        _setupFundedStaticPosition();
        _setupStakeToken();

        assertEq(stataUSDC.balanceOf(bob), 1000e6);
        assertEq(stkUSDC.balanceOf(bob), 0e6);

        vm.startPrank(bob);
        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, bob);
        vm.stopPrank();

        assertEq(stataUSDC.balanceOf(bob), 0e6);
        assertEq(stkUSDC.balanceOf(bob), 1000e6);

        assertEq(stkUSDC.totalAssets(), 1000e6);
    }

    function _setupDepositInStakeToken() public {
        _setupFundedStaticPosition();
        _setupStakeToken();
        vm.startPrank(bob);
        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, bob);
        vm.stopPrank();
    }

    function test_withdraw_beforeCooldown_reverts() public {
        _setupDepositInStakeToken();

        assertEq(stkUSDC.balanceOf(bob), 1000e6);
        assertEq(stkUSDC.maxWithdraw(bob), 0e6);
        assertEq(stkUSDC.maxRedeem(bob), 0e6);

        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, bob, 100e6, 0));
        stkUSDC.withdraw(100e6, bob, bob);
        vm.stopPrank();

        assertEq(stkUSDC.balanceOf(bob), 1000e6);
        assertEq(stkUSDC.totalAssets(), 1000e6);
    }

    function test_withdraw_afterCooldown_succeeds() public {
        _setupDepositInStakeToken();

        uint40 endCooldown = uint40(block.timestamp + stkUSDC.COOLDOWN_SECONDS());

        vm.prank(bob);
        vm.expectEmit(true, false, false, true);
        emit CooldownActivated(bob, 1000e6, endCooldown);
        stkUSDC.cooldown();

        assertEq(stkUSDC.maxRedeem(bob), 0);

        skip(20 days);

        assertEq(stkUSDC.maxRedeem(bob), 1000e6);

        uint256 sharesToRedeem = 400e6;
        uint256 expectedAssets = stkUSDC.previewRedeem(sharesToRedeem);

        vm.prank(bob);
        uint256 received = stkUSDC.redeem(sharesToRedeem, bob, bob);

        assertEq(expectedAssets, received);
        assertEq(stkUSDC.balanceOf(bob), 600e6);
        assertEq(stkUSDC.totalAssets(), 600e6);

        assertEq(stataUSDC.balanceOf(bob), 400e6);

        StakeToken.Cooldown memory cd = stkUSDC.getCooldown(bob);
        assertEq(cd.shares, 600e6);
    }

    function test_cooldown_revertsZeroStake() public {
        _registerMarketContracts();
        _setupUsdcReserve();
        _setupStaticAToken();
        _setupStakeToken();

        assertEq(stkUSDC.balanceOf(bob), 0e6);

        vm.prank(bob);
        vm.expectRevert(StakeToken.ZeroStake.selector);
        stkUSDC.cooldown();

        StakeToken.Cooldown memory cd = stkUSDC.getCooldown(bob);
        assertEq(cd.shares, 0);
    }

    function test_withdraw_zeroAmount_withoutCooldown_reverts() public {
        _setupDepositInStakeToken();

        vm.prank(bob);
        vm.expectRevert(StakeToken.CooldownNotActive.selector);
        stkUSDC.withdraw(0, bob, bob);
    }

    function test_withdraw_afterWindowExpired_reverts() public {
        _setupDepositInStakeToken();

        vm.prank(bob);
        stkUSDC.cooldown();

        skip(22 days + 1);

        assertEq(stkUSDC.maxWithdraw(bob), 0);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, bob, 100e6, 0));
        stkUSDC.withdraw(100e6, bob, bob);
    }

    function test_cooldown_transferReducesAllowedShares() public {
        _setupDepositInStakeToken();

        vm.prank(bob);
        stkUSDC.cooldown();
        skip(21 days);

        assertEq(stkUSDC.maxWithdraw(bob), 1000e6);
        assertEq(stkUSDC.balanceOf(alice), 0);

        vm.prank(bob);
        stkUSDC.transfer(alice, 400e6);

        assertEq(stkUSDC.balanceOf(alice), 400e6);
        assertEq(stkUSDC.balanceOf(bob), 600e6);

        StakeToken.Cooldown memory cd = stkUSDC.getCooldown(bob);
        assertEq(cd.shares, 600e6);

        assertEq(stkUSDC.maxWithdraw(bob), 600e6);
        assertEq(stkUSDC.maxRedeem(bob), 600e6);

        assertEq(stkUSDC.maxRedeem(alice), 0e6);

        usdc.mint(bob, 500e6);
        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 500e6);
        stataUSDC.deposit(500e6, bob);
        stataUSDC.approve(address(stkUSDC), 500e6);
        stkUSDC.deposit(500e6, bob);

        assertEq(stkUSDC.balanceOf(bob), 1100e6);

        assertEq(stkUSDC.maxWithdraw(bob), 600e6);
        assertEq(stkUSDC.maxRedeem(bob), 600e6);

        stkUSDC.redeem(600e6, bob, bob);

        vm.stopPrank();

        assertEq(stkUSDC.balanceOf(bob), 500e6);

        assertEq(stkUSDC.maxWithdraw(bob), 0e6);
        assertEq(stkUSDC.maxRedeem(bob), 0e6);

        assertEq(stataUSDC.maxRedeem(bob), 600e6);

        uint256 redeemable = stkUSDC.maxRedeem(alice);

        vm.prank(alice);
        vm.expectRevert(StakeToken.CooldownNotActive.selector);
        stkUSDC.redeem(redeemable, alice, alice);

        assertEq(stkUSDC.balanceOf(alice), 400e6);
    }

    // Before:
    //     accountedAssets = 1,000
    //     totalSupply     = 1,000 stkUSDC

    // slash(200)

    // After:
    //     accountedAssets = 800
    //     totalSupply     = 1,000 stkUSDC

    // PricePerShare: 1.0 => 0.8
    function test_slash_reducesExchangeRate() public {
        _registerMarketContracts();
        _setupUsdcReserve();
        _setupStaticAToken();
        _setupStakeToken();

        usdc.mint(bob, 1000e6);
        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 1000e6);
        stataUSDC.deposit(1000e6, bob);

        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, bob);

        vm.stopPrank();

        assertEq(stataUSDC.balanceOf(bob), 0e6);
        assertEq(stkUSDC.balanceOf(bob), 1000e6);

        assertEq(stkUSDC.totalAssets(), 1000e6);

        usdc.mint(alice, 1000e6);
        vm.startPrank(alice);
        usdc.approve(address(stataUSDC), 1000e6);
        stataUSDC.deposit(1000e6, alice);

        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, alice);

        vm.stopPrank();

        assertEq(stataUSDC.balanceOf(alice), 0e6);

        assertEq(stkUSDC.balanceOf(alice), 1000e6);
        assertEq(stkUSDC.balanceOf(bob), 1000e6);

        assertEq(stkUSDC.totalAssets(), 2000e6);

        // slashing
        uint256 umbrellaBefore = stataUSDC.balanceOf(address(umbrella));
        uint256 bobShares = stkUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stkUSDC.previewRedeem(bobShares);

        uint256 supplyBefore = stkUSDC.totalSupply();
        uint256 assetsBefore = stkUSDC.totalAssets();

        vm.prank(umbrella);
        vm.expectEmit(false, false, false, true);
        emit Slashed(200e6, 1800e6);
        stkUSDC.slash(200e6);

        assertEq(stkUSDC.totalAssets(), assetsBefore - 200e6);
        assertEq(stkUSDC.totalSupply(), supplyBefore);

        assertEq(stkUSDC.balanceOf(bob), bobShares);
        assertLt(stkUSDC.previewRedeem(bobShares), bobClaimBefore);

        assertEq(stataUSDC.balanceOf(address(stkUSDC)), assetsBefore - 200e6);
        assertEq(stataUSDC.balanceOf(address(umbrella)), umbrellaBefore + 200e6);
    }

    function test_slash_revertsUnauthorized() public {
        _setupDepositInStakeToken();

        assertEq(stataUSDC.balanceOf(bob), 0e6);
        assertEq(stkUSDC.balanceOf(bob), 1000e6);
        assertEq(stkUSDC.totalAssets(), 1000e6);

        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);

        vm.expectRevert(StakeToken.OnlyUmbrellaCore.selector);
        stkUSDC.slash(200e6);

        assertEq(stkUSDC.balanceOf(bob), 1000e6);
        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);
    }

    function test_slash_cannotExceedMaximum() public {
        _setupDepositInStakeToken();

        // Backing = 1000, minimum remaining = 100.
        vm.prank(umbrella);
        vm.expectRevert(abi.encodeWithSelector(StakeToken.SlashExceedsLimit.selector, 901e6, 900e6));
        stkUSDC.slash(901e6);

        assertEq(stkUSDC.totalAssets(), 1000e6);
    }

    function test_rescue_underlyingExcessOnly() public {
        _setupDepositInStakeToken();

        uint256 accountedBefore = stkUSDC.totalAssets();
        uint256 supplyBefore = stkUSDC.totalSupply();
        uint256 bobShares = stkUSDC.balanceOf(bob);
        uint256 bobClaimBefore = stkUSDC.previewRedeem(bobShares);

        assertEq(accountedBefore, 1000e6);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        // Simulate an accidental transfer.
        usdc.mint(alice, 150e6);

        vm.startPrank(alice);
        usdc.approve(address(stataUSDC), 150e6);
        stataUSDC.deposit(150e6, alice);
        stataUSDC.transfer(address(stkUSDC), 150e6);
        vm.stopPrank();

        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), 1150e6);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 150e6);

        // In unit tests, simulate the registered configurator.
        vm.prank(address(configurator));
        stkUSDC.rescueToken(address(stataUSDC), alice, 150e6);

        assertEq(stataUSDC.balanceOf(alice), 150e6);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        // Nothing changed in ERC-4626 accounting.
        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stkUSDC.totalSupply(), supplyBefore);
        assertEq(stkUSDC.balanceOf(bob), bobShares);
        assertEq(stkUSDC.previewRedeem(bobShares), bobClaimBefore);
    }

    // Governance invokes rescue
    //             ↓
    // Attempts to withdraw staker backing
    //             ↓
    // Revert
    function test_rescue_cannotWithdrawAccountedBacking() public {
        _setupDepositInStakeToken();

        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        vm.prank(address(configurator));
        vm.expectRevert(abi.encodeWithSelector(StakeToken.RescueExceedsAvailable.selector, 1, 0));

        stkUSDC.rescueToken(address(stataUSDC), admin, 1);

        assertEq(stkUSDC.totalAssets(), 1000e6);
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), 1000e6);
    }

    function test_rescue_revertsUnauthorized() public {
        _setupDepositInStakeToken();

        vm.prank(alice);
        vm.expectRevert(StakeToken.OnlyConfigurator.selector);

        stkUSDC.rescueToken(address(stataUSDC), alice, 100e6);
    }

    function test_rescue_reverts() public {
        _setupDepositInStakeToken();

        vm.prank(address(configurator));
        vm.expectRevert();

        stkUSDC.rescueToken(address(this), alice, 100e6);

        vm.prank(address(configurator));
        vm.expectRevert();

        stkUSDC.rescueToken(address(stataUSDC), address(0), 100e6);
    }

    function test_rescue_foreignERC20() public {
        _setupDepositInStakeToken();

        MockRWD rewardToken = new MockRWD();
        rewardToken.mint(address(stkUSDC), 100e18);

        assertEq(stkUSDC.maxRescue(address(rewardToken)), 100e18);

        vm.prank(address(configurator));
        stkUSDC.rescueToken(address(rewardToken), admin, 100e18);

        assertEq(rewardToken.balanceOf(admin), 100e18);
        assertEq(rewardToken.balanceOf(address(stkUSDC)), 0);

        assertEq(stkUSDC.totalAssets(), 1000e6);
        assertEq(stkUSDC.balanceOf(bob), 1000e6);
    }
}

