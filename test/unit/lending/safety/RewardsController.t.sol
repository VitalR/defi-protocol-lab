// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";
import { ERC4626 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
import { StakeToken } from "src/lending/safety/StakeToken.sol";
import { UmbrellaCore } from "src/lending/safety/UmbrellaCore.sol";
import { RewardsController } from "src/lending/safety/RewardsController.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { LiquidationMath } from "src/lending/libraries/LiquidationMath.sol";
import { DecimalMath, Math } from "src/common/math/DecimalMath.sol";
import { MockRWD } from "test/mocks/MockRWD.sol";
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

contract RewardsControllerTest is Test {
    PoolHarness pool;
    PoolAddressProvider provider;
    PoolConfigurator configurator;

    ScaledSupplyToken aUSDC;
    StaticAToken stataUSDC;
    StakeToken stkUSDC;
    UmbrellaCore umbrella;
    RewardsController rwdController;

    AssetOracleRouter router;
    MockAggregatorV3 wethFeed;
    MockAggregatorV3 wbtcFeed;
    MockAggregatorV3 usdcFeed;

    MockWETH weth;
    MockUSDC usdc;
    MockWBTC wbtc;
    MockRWD rwdt;

    address admin = address(0x1000);
    address alice = address(0x1001);
    address bob = address(0x1002);
    address charlie = address(0x1003);
    address dave = address(0x1004);
    address eve = address(0x1005);

    event RewardScheduleStarted(uint256 fundedAmount, uint256 rewardRate, uint256 periodFinish);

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

        rwdt = new MockRWD();

        rwdController = new RewardsController(admin, rwdt, stkUSDC);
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
        usdc.mint(bob, 1000e6);
        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), 1000e6);
        stataUSDC.deposit(1000e6, bob);
        vm.stopPrank();
    }

    function _setupDepositInStakeToken() public {
        _setupFundedStaticPosition();
        vm.startPrank(bob);
        stataUSDC.approve(address(stkUSDC), 1000e6);
        stkUSDC.deposit(1000e6, bob);
        vm.stopPrank();
    }

    function _initializeRewards() internal {
        vm.prank(admin);
        configurator.configureStakeRewards(address(stkUSDC), address(rwdController));

        assertEq(address(stkUSDC.REWARDS_CONTROLLER()), address(rwdController));
    }

    function _fundRewards(uint256 amount, uint256 duration) internal {
        rwdt.mint(admin, amount);

        vm.startPrank(admin);
        rwdt.approve(address(rwdController), amount);
        rwdController.notifyRewardAmount(amount, duration);
        vm.stopPrank();
    }

    function _stake(address user, uint256 amount) internal {
        usdc.mint(user, amount);

        vm.startPrank(user);
        usdc.approve(address(stataUSDC), amount);
        stataUSDC.deposit(amount, user);

        stataUSDC.approve(address(stkUSDC), amount);
        stkUSDC.deposit(amount, user);
        vm.stopPrank();
    }

    function test_notifyRewardAmount_startsFundedSchedule() public {
        assertEq(rwdController.rewardRate(), 0);
        assertEq(rwdController.lastUpdateTime(), 0);
        assertEq(rwdController.periodFinish(), 0);

        assertEq(rwdt.balanceOf(address(rwdController)), 0);

        uint256 amount = 1000e18;
        uint256 duration = 100 days;
        uint256 periodFinish = block.timestamp + 100 days;
        uint256 rate = amount / duration;

        rwdt.mint(admin, amount);

        vm.startPrank(admin);
        rwdt.approve(address(rwdController), amount);
        vm.expectEmit(false, false, false, true);
        emit RewardScheduleStarted(amount, rate, periodFinish);
        rwdController.notifyRewardAmount(amount, duration);
        vm.stopPrank();

        assertEq(rwdt.balanceOf(address(rwdController)), amount);

        assertEq(rwdController.rewardRate(), rate);
        assertEq(rwdController.lastUpdateTime(), block.timestamp);
        assertEq(rwdController.periodFinish(), periodFinish);
    }

    function test_notifyRewardAmount_revertsWithoutFunding() public {
        assertEq(rwdController.rewardRate(), 0);
        assertEq(rwdController.lastUpdateTime(), 0);
        assertEq(rwdController.periodFinish(), 0);

        assertEq(rwdt.balanceOf(address(rwdController)), 0);

        uint256 amount = 1000e18;
        uint256 duration = 100 days;

        rwdt.mint(admin, amount);

        vm.startPrank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(rwdController), 0, amount)
        );
        rwdController.notifyRewardAmount(amount, duration);
        vm.stopPrank();

        assertEq(rwdt.balanceOf(address(rwdController)), 0);
    }

    // Fund RWD → Stake stataUSDC → Accrue RWD → Transfer / Cooldown / Withdraw → Claim RWD

    // Day 0:
    //     Alice stakes 600 stataUSDC
    //     Bob stakes 400 stataUSDC

    //     Reward schedule starts:
    //     100 RWD over 10 days

    // Day 10:
    //     Alice earns 60 RWD
    //     Bob earns 40 RWD
    function test_rewards_accrueProRata() public {
        _initializeRewards();

        _stake(alice, 600e6);
        _stake(bob, 400e6);

        uint256 duration = 10 days;
        uint256 amount = duration * 10e18;

        _fundRewards(amount, duration);

        skip(duration);

        uint256 aliceEarned = rwdController.earned(alice);
        uint256 bobEarned = rwdController.earned(bob);

        assertEq(aliceEarned, amount * 60 / 100);
        assertEq(bobEarned, amount * 40 / 100);

        assertEq(aliceEarned + bobEarned, amount);
    }

    // Day 0:
    //     Alice stakes 1,000
    //     Reward schedule starts

    // Day 5:
    //     Bob stakes 1,000

    // Day 10:
    //     Alice earned 75% of total emission
    //     Bob earned 25%
    function test_rewards_lateDepositorCannotCapturePast() public {
        _initializeRewards();

        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        uint256 amount = duration * 10e18;

        _fundRewards(amount, duration);

        skip(5 days);

        _stake(bob, 1000e6);

        assertEq(rwdController.earned(bob), 0);

        skip(5 days);

        assertEq(rwdController.earned(alice), amount * 75 / 100);

        assertEq(rwdController.earned(bob), amount * 25 / 100);
    }

    function test_rewards_stopAfterPeriodFinish() public {
        _initializeRewards();

        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        uint256 amount = duration * 10e18;

        _fundRewards(amount, duration);

        skip(duration);

        uint256 earnedAtFinish = rwdController.earned(alice);

        assertEq(earnedAtFinish, amount);

        skip(30 days);

        assertEq(rwdController.earned(alice), earnedAtFinish);

        assertEq(rwdController.lastTimeRewardApplicable(), rwdController.periodFinish());
    }

    function test_rewards_claimCannotDoubleSpend() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        _fundRewards(duration * 1e18, duration);

        skip(duration);

        uint256 expected = duration * 1e18;

        assertEq(rwdController.earned(alice), expected);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expected);
        assertEq(rwdt.balanceOf(alice), expected);
        assertEq(rwdController.earned(alice), 0);
        assertEq(rwdController.accruedRewards(alice), 0);

        vm.prank(alice);
        uint256 secondClaim = rwdController.claimRewards(alice);

        assertEq(secondClaim, 0);
        assertEq(rwdt.balanceOf(alice), expected);
        assertEq(rwdController.earned(alice), 0);
    }

    function test_rewards_transferSettlesHistoricalRewards() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 20 days;
        _fundRewards(duration * 1e18, duration);

        skip(10 days);

        uint256 aliceBefore = rwdController.earned(alice);

        assertEq(aliceBefore, 10 days * 1e18);
        assertEq(rwdController.earned(bob), 0);

        vm.prank(alice);
        stkUSDC.transfer(bob, 400e6);

        assertEq(stkUSDC.balanceOf(alice), 600e6);
        assertEq(stkUSDC.balanceOf(bob), 400e6);

        // Alice retains the rewards accrued before transfer.
        assertEq(rwdController.accruedRewards(alice), aliceBefore);

        // Bob receives no historical rewards.
        assertEq(rwdController.earned(bob), 0);

        skip(10 days);

        uint256 aliceExpected = 16 days * 1e18;
        uint256 bobExpected = 4 days * 1e18;

        assertEq(rwdController.earned(alice), aliceExpected);
        assertEq(rwdController.earned(bob), bobExpected);

        vm.prank(alice);
        rwdController.claimRewards(alice);

        vm.prank(bob);
        rwdController.claimRewards(bob);

        assertEq(rwdt.balanceOf(alice), aliceExpected);
        assertEq(rwdt.balanceOf(bob), bobExpected);

        assertEq(rwdt.balanceOf(alice) + rwdt.balanceOf(bob), duration * 1e18);
    }

    function test_rewards_cooldownContinuesAccrual() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 30 days;
        _fundRewards(duration * 1e18, duration);

        vm.prank(alice);
        stkUSDC.cooldown();

        skip(10 days);

        assertEq(rwdController.earned(alice), 10 days * 1e18);
        assertEq(stkUSDC.maxRedeem(alice), 0);

        skip(10 days);

        // Cooldown completed; unstake window is now active.
        assertEq(stkUSDC.maxRedeem(alice), 1000e6);

        // Rewards continued throughout the cooldown.
        assertEq(rwdController.earned(alice), 20 days * 1e18);

        // Capital is still staked and remains slashable.
        assertEq(stkUSDC.balanceOf(alice), 1000e6);
        assertEq(stkUSDC.totalAssets(), 1000e6);
    }

    function test_rewards_withdrawPreservesAccrued() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 30 days;
        _fundRewards(duration * 1e18, duration);

        vm.prank(alice);
        stkUSDC.cooldown();

        skip(20 days);

        uint256 expected = 20 days * 1e18;

        assertEq(rwdController.earned(alice), expected);

        vm.prank(alice);
        stkUSDC.redeem(1000e6, alice, alice);

        assertEq(stkUSDC.balanceOf(alice), 0);
        assertEq(stkUSDC.totalSupply(), 0);

        // Burn hook saved historical rewards.
        assertEq(rwdController.accruedRewards(alice), expected);
        assertEq(rwdController.earned(alice), expected);

        skip(5 days);

        // No further rewards after complete withdrawal.
        assertEq(rwdController.earned(alice), expected);

        // Rewards are claimable even with zero stkUSDC balance.
        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expected);
        assertEq(rwdt.balanceOf(alice), expected);
        assertEq(rwdController.earned(alice), 0);
    }

    function test_rewards_cannotClaimOthersRewards() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        _fundRewards(duration * 1e18, duration);

        skip(duration);

        // Bob cannot withdraw Alice's entitlement.
        vm.prank(bob);
        assertEq(rwdController.claimRewards(bob), 0);

        assertEq(rwdt.balanceOf(bob), 0);
        assertEq(rwdController.earned(alice), duration * 1e18);
    }

    function test_rewards_claimRejectsZeroReceiver() public {
        vm.expectRevert(RewardsController.InvalidReceiver.selector);

        rwdController.claimRewards(address(0));
    }

    // ===================================
    // stake → earn → slash → earn → claim

    // Day 0:
    //     Alice stakes 1,000 stataUSDC
    //     Emission starts: 1 RWD/sec

    // Day 10:
    //     Alice earned 864,000 RWD
    //     StakeToken slashed by 400 stataUSDC

    //     Stake backing: 1,000 → 600
    //     Shares:        1,000 → 1,000

    // Day 20:
    //     Alice earned 1,728,000 RWD
    //     Her share value is lower, but rewards continue

    //     Alice claims all accrued rewards

    // ==================================
    // Before:
    //     assets      = 1,000 stataUSDC
    //     shares      = 1,000 stkUSDC
    //     rewardRate  = 1 RWD/sec

    // After:
    //     assets      =   600 stataUSDC
    //     shares      = 1,000 stkUSDC
    //     rewardRate  = 1 RWD/sec
    function test_rewards_slashPreservesAccruedAndFutureRewards() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 30 days;
        _fundRewards(duration * 1e18, duration);

        skip(10 days);

        uint256 earnedBefore = rwdController.earned(alice);
        uint256 sharesBefore = stkUSDC.balanceOf(alice);
        uint256 supplyBefore = stkUSDC.totalSupply();
        uint256 assetsBefore = stkUSDC.totalAssets();
        uint256 claimBefore = stkUSDC.previewRedeem(sharesBefore);

        assertEq(earnedBefore, 10 days * 1e18);

        // Simulate an authorized slash from UmbrellaCore.
        vm.prank(address(umbrella));
        stkUSDC.slash(400e6);

        // Capital is slashed, not staking shares.
        assertEq(stkUSDC.totalAssets(), assetsBefore - 400e6);
        assertEq(stkUSDC.totalSupply(), supplyBefore);
        assertEq(stkUSDC.balanceOf(alice), sharesBefore);

        // Staker bears the loss in share value.
        assertLt(stkUSDC.previewRedeem(sharesBefore), claimBefore);

        // Previously earned incentives remain intact.
        assertEq(rwdController.earned(alice), earnedBefore);

        skip(10 days);

        uint256 expected = 20 days * 1e18;

        // Future incentives continue despite the slash.
        assertEq(rwdController.earned(alice), expected);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expected);
        assertEq(rwdt.balanceOf(alice), expected);
        assertEq(rwdController.earned(alice), 0);
    }

    // Full E2E: bad debt coverage with active rewards

    // Dave stakes 1,000 stataUSDC
    //             │
    //             ▼
    // RewardsController distributes RWD
    //             │
    //             ▼
    // Alice borrows 1,000 USDC
    //             │
    //             ▼
    // WETH price crashes
    //             │
    //             ▼
    // Liquidation creates 600 USDC deficit
    //             │
    //             ▼
    // 10 days pass
    //             │
    //             ▼
    // Dave has accrued 864,000 RWD
    //             │
    //             ▼
    // UmbrellaCore.coverDeficit(500e6)
    //             │
    //             ├── StakeToken backing: 1,000 → 500
    //             ├── stkUSDC shares: unchanged
    //             ├── Pool deficit: 600 → 100
    //             └── Earned RWD: unchanged
    //             │
    //             ▼
    // 10 more days pass
    //             │
    //             ▼
    // Dave claims 1,728,000 RWD

    function _recognizeUsdcDeficit() internal {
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

        assertEq(pool.getReserveData(address(usdc)).state.deficit, 600e6);
    }

    function test_rewards_umbrellaCoverage_preservesRewardAccounting() public {
        // Initialize complete integration.
        _initializeStakeToken();
        _setDeficitBackstop();
        _initializeRewards();

        _stake(dave, 1000e6);

        uint256 duration = 30 days;
        uint256 rate = 1e18;

        _fundRewards(duration * rate, duration);

        // Borrow → liquidation → bad debt recognition.
        _recognizeUsdcDeficit();

        skip(10 days);

        uint256 earnedBefore = rwdController.earned(dave);
        uint256 sharesBefore = stkUSDC.balanceOf(dave);
        uint256 stakeAssetsBefore = stkUSDC.totalAssets();

        uint256 deficitBefore = pool.getReserveData(address(usdc)).state.deficit;

        uint256 cashBefore = pool.availableLiquidity(address(usdc));

        uint256 bobClaimsBefore = aUSDC.balanceOf(bob);

        assertEq(earnedBefore, 10 days * rate);

        // Execute real coverage through UmbrellaCore.
        uint256 slashAmount = 500e6;

        uint256 quotedCoverage = umbrella.previewCoverage(slashAmount);

        uint256 covered = umbrella.coverDeficit(slashAmount);

        assertEq(covered, quotedCoverage);
        assertEq(covered, 500e6);

        // Pool accounting.
        assertEq(pool.getReserveData(address(usdc)).state.deficit, deficitBefore - covered);

        assertEq(pool.availableLiquidity(address(usdc)), cashBefore);
        assertEq(aUSDC.balanceOf(bob), bobClaimsBefore);

        // Stake accounting.
        assertEq(stkUSDC.totalAssets(), stakeAssetsBefore - slashAmount);

        assertEq(stkUSDC.balanceOf(dave), sharesBefore);

        // Reward accounting is independent of slashing.
        assertEq(rwdController.earned(dave), earnedBefore);

        // No intermediate assets remain in UmbrellaCore.
        assertEq(aUSDC.scaledBalanceOf(address(umbrella)), 0);
        assertEq(stataUSDC.balanceOf(address(umbrella)), 0);

        skip(10 days);

        uint256 expectedRewards = 20 days * rate;

        assertEq(rwdController.earned(dave), expectedRewards);

        // Claim after the actual deficit coverage.
        vm.prank(dave);
        uint256 claimed = rwdController.claimRewards(dave);

        assertEq(claimed, expectedRewards);
        assertEq(rwdt.balanceOf(dave), expectedRewards);
        assertEq(rwdController.earned(dave), 0);
    }

    // ==============================
    // Funding vs accrued liabilities

    // RewardsController receives 1,000 RWD
    //                 │
    //                 ▼
    //             FUNDED BUDGET
    //                 │
    //         ┌───────┴────────┐
    //         ▼                ▼
    //     Already accrued    Future scheduled
    //     but not claimed    reward emission
    //         │                │
    //         ▼                ▼
    //     Claimable RWD     Not earned yet

    // ==============================
    // Day 0:
    //     Alice stakes 1,000 stkUSDC
    //     Schedule #1: 1 RWD/sec for 10 days

    // Day 10:
    //     Schedule #1 finished
    //     Alice earned 864,000 RWD
    //     Alice does NOT claim

    //     Schedule #2: 1 RWD/sec for 10 more days

    // Day 20:
    //     Alice earned 1,728,000 RWD total
    //     Alice claims successfully
    function test_rewards_sequentialSchedulesPreserveAccrued() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        uint256 rate = 1e18;
        uint256 budget = duration * rate;

        // Schedule #1.
        _fundRewards(budget, duration);

        skip(duration);

        uint256 earnedFirst = rwdController.earned(alice);
        assertEq(earnedFirst, budget);

        // Schedule #2 starts after the first has finished.
        _fundRewards(budget, duration);

        // Previous rewards must remain claimable.
        assertEq(rwdController.earned(alice), earnedFirst);

        skip(duration);

        assertEq(rwdController.earned(alice), budget * 2);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, budget * 2);
        assertEq(rwdt.balanceOf(alice), budget * 2);
        assertEq(rwdController.earned(alice), 0);
        assertEq(rwdt.balanceOf(address(rwdController)), 0);
    }

    function test_rewards_zeroSupplyDoesNotAllocatePast() public {
        _initializeRewards();

        uint256 duration = 20 days;
        uint256 rate = 1e18;
        uint256 budget = duration * rate;

        _fundRewards(budget, duration);

        // Nobody provides safety capital for 10 days.
        skip(10 days);

        assertEq(stkUSDC.totalSupply(), 0);
        assertEq(rwdController.rewardPerToken(), 0);

        // Alice is the first staker.
        _stake(alice, 1000e6);

        assertEq(rwdController.earned(alice), 0);

        skip(10 days);

        // Only the second half of the schedule belongs to Alice.
        assertEq(rwdController.earned(alice), 10 days * rate);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, budget / 2);

        // Undistributed funding remains in the controller.
        assertEq(rwdt.balanceOf(address(rwdController)), budget / 2);
    }

    function test_rewards_roundingRemainderIsNotClaimable() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 100;
        uint256 expectedEmission = duration * 1e18;
        uint256 remainder = 7;
        uint256 funding = expectedEmission + remainder;

        _fundRewards(funding, duration);

        assertEq(rwdController.rewardRate(), 1e18);

        skip(duration);

        assertEq(rwdController.earned(alice), expectedEmission);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expectedEmission);

        assertEq(rwdt.balanceOf(address(rwdController)), remainder);

        skip(10 days);

        // No additional rewards after periodFinish.
        assertEq(rwdController.earned(alice), 0);
    }

    function test_rewards_totalClaimsNeverExceedFunding() public {
        _initializeRewards();

        _stake(alice, 600e6);
        _stake(bob, 400e6);

        uint256 duration = 10 days;
        uint256 rate = 1e18;
        uint256 funding = duration * rate;

        _fundRewards(funding, duration);

        skip(duration);

        uint256 aliceEarned = rwdController.earned(alice);
        uint256 bobEarned = rwdController.earned(bob);

        assertEq(aliceEarned, funding * 60 / 100);
        assertEq(bobEarned, funding * 40 / 100);

        vm.prank(alice);
        uint256 aliceClaimed = rwdController.claimRewards(alice);

        vm.prank(bob);
        uint256 bobClaimed = rwdController.claimRewards(bob);

        uint256 totalClaimed = aliceClaimed + bobClaimed;

        assertLe(totalClaimed, funding);

        assertEq(rwdt.balanceOf(address(rwdController)), funding - totalClaimed);

        // Claims cannot be repeated.
        vm.prank(alice);
        assertEq(rwdController.claimRewards(alice), 0);

        vm.prank(bob);
        assertEq(rwdController.claimRewards(bob), 0);
    }

    //===============================================

    function test_fixedSchedule_fundsExactlyOnce() public {
        uint256 amount = 1000e18;
        uint256 duration = 10 days;

        rwdt.mint(admin, amount);

        vm.startPrank(admin);

        rwdt.approve(address(rwdController), amount);

        uint256 adminBefore = rwdt.balanceOf(admin);

        rwdController.notifyRewardAmount(amount, duration);

        vm.stopPrank();

        assertEq(rwdt.balanceOf(admin), adminBefore - amount);

        assertEq(rwdt.balanceOf(address(rwdController)), amount);

        assertEq(uint256(rwdController.emissionMode()), uint256(RewardsController.EmissionMode.FIXED));
    }

    // Dynamic Emission

    // RewardsController
    //     │
    //     ├── FIXED
    //     │     └── constant rewardRate
    //     │
    //     └── DYNAMIC
    //         └── EmissionCurve(
    //                 StakeToken.totalAssets(),
    //                 targetLiquidity,
    //                 maxRewardRate
    //             )
    //                     │
    //                     ▼
    //             Global reward index
    //                     │
    //                     ▼
    //             Individual reward accounting
    //                     │
    //                     ▼
    //                 Claims

    function _fundDynamicRewards(uint256 amount, uint256 duration, uint256 target) internal {
        rwdt.mint(admin, amount);

        vm.startPrank(admin);
        rwdt.approve(address(rwdController), amount);

        rwdController.notifyDynamicRewardAmount(amount, duration, target);

        vm.stopPrank();
    }

    function test_dynamicEmission_depositSettlesOldRate() public {
        _initializeRewards();

        _stake(alice, 500e6);

        uint256 duration = 30 days;
        uint256 maxRate = 10e18;

        _fundDynamicRewards(duration * maxRate, duration, 1000e6);

        assertEq(rwdController.currentEmissionRate(), 75e17); // 7.5 RWD/sec

        skip(10 days);

        _stake(bob, 500e6);

        assertEq(rwdController.earned(alice), 10 days * 75e17);

        assertEq(rwdController.earned(bob), 0);

        // Backing reaches target: maximum emission.
        assertEq(rwdController.currentEmissionRate(), maxRate);

        skip(1 days);

        // Alice owned all shares during first 10 days,
        // then half the shares during the next day.
        assertEq(rwdController.earned(alice), 10 days * 75e17 + 1 days * 5e18);

        assertEq(rwdController.earned(bob), 1 days * 5e18);
    }

    function test_dynamicEmission_withdrawSettlesOldRate() public {
        _initializeRewards();

        _stake(alice, 500e6);
        _stake(bob, 500e6);

        uint256 duration = 40 days;
        uint256 maxRate = 10e18;

        _fundDynamicRewards(duration * maxRate, duration, 1000e6);

        vm.prank(bob);
        stkUSDC.cooldown();

        skip(20 days);

        uint256 bobEarned = rwdController.earned(bob);

        assertEq(bobEarned, 20 days * 5e18);

        vm.prank(bob);
        stkUSDC.redeem(500e6, bob, bob);

        assertEq(stkUSDC.balanceOf(bob), 0);
        assertEq(stkUSDC.totalAssets(), 500e6);

        // Previous period was settled at 10 RWD/sec.
        assertEq(rwdController.earned(bob), bobEarned);

        // Future period uses 7.5 RWD/sec.
        assertEq(rwdController.currentEmissionRate(), 75e17);

        skip(1 days);

        assertEq(rwdController.earned(bob), bobEarned);

        assertEq(rwdController.earned(alice), 20 days * 5e18 + 1 days * 75e17);
    }

    function test_dynamicEmission_slashSettlesOldRate() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 30 days;
        uint256 maxRate = 10e18;

        _fundDynamicRewards(duration * maxRate, duration, 1000e6);

        skip(10 days);

        uint256 earnedBefore = rwdController.earned(alice);

        assertEq(earnedBefore, 10 days * maxRate);

        vm.prank(address(umbrella));
        stkUSDC.slash(400e6);

        assertEq(stkUSDC.totalAssets(), 600e6);
        assertEq(stkUSDC.balanceOf(alice), 1000e6);

        assertEq(rwdController.earned(alice), earnedBefore);

        // E(0.6T) = Emax * (1.2 - 0.36) = 0.84 Emax
        assertEq(rwdController.currentEmissionRate(), 84e17);

        skip(10 days);

        uint256 expected = 10 days * 10e18 + 10 days * 84e17;

        assertEq(rwdController.earned(alice), expected);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expected);
        assertEq(rwdt.balanceOf(alice), expected);
    }

    function test_rewards_switchingEmissionModesPreservesAccrued() public {
        _initializeRewards();
        _stake(alice, 500e6);

        uint256 duration = 10 days;

        // Schedule #1: FIXED at 10 RWD/sec.
        _fundRewards(duration * 10e18, duration);

        skip(duration);

        uint256 firstPeriod = duration * 10e18;

        assertEq(rwdController.earned(alice), firstPeriod);

        // Schedule #2: DYNAMIC, backing = 50% target.
        _fundDynamicRewards(duration * 10e18, duration, 1000e6);

        assertEq(uint256(rwdController.emissionMode()), uint256(RewardsController.EmissionMode.DYNAMIC));

        assertEq(rwdController.currentEmissionRate(), 75e17);

        skip(duration);

        uint256 secondPeriod = duration * 75e17;

        assertEq(rwdController.earned(alice), firstPeriod + secondPeriod);

        // Schedule #3: FIXED at 5 RWD/sec.
        _fundRewards(duration * 5e18, duration);

        assertEq(uint256(rwdController.emissionMode()), uint256(RewardsController.EmissionMode.FIXED));

        assertEq(rwdController.currentEmissionRate(), 5e18);

        skip(duration);

        uint256 expected = firstPeriod + secondPeriod + duration * 5e18;

        assertEq(rwdController.earned(alice), expected);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, expected);
        assertEq(rwdt.balanceOf(alice), expected);
        assertEq(rwdController.earned(alice), 0);

        // Unused funds.
        assertEq(rwdt.balanceOf(address(rwdController)), duration * (10e18 - 75e17));
    }

    function test_dynamicEmission_donationAndRescueDoNotChangeRate() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 30 days;
        uint256 maxRate = 10e18;
        uint256 target = 1000e6;
        uint256 donation = 200e6;

        _fundDynamicRewards(duration * maxRate, duration, target);

        uint256 aliceShares = stkUSDC.balanceOf(alice);
        uint256 accountedBefore = stkUSDC.totalAssets();
        uint256 claimBefore = stkUSDC.previewRedeem(aliceShares);

        assertEq(accountedBefore, 1000e6);
        assertEq(rwdController.currentEmissionRate(), maxRate);

        // Bob obtains stataUSDC without staking them.
        usdc.mint(bob, donation);

        vm.startPrank(bob);

        usdc.approve(address(stataUSDC), donation);
        stataUSDC.deposit(donation, bob);

        // Accidental direct transfer to StakeToken.
        stataUSDC.transfer(address(stkUSDC), donation);

        vm.stopPrank();

        // Actual token balance changed; accounted backing did not.
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), 1200e6);
        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), donation);

        // Donation must not alter the dynamic reward rate.
        assertEq(rwdController.currentEmissionRate(), maxRate);
        assertEq(stkUSDC.previewRedeem(aliceShares), claimBefore);

        skip(1 days);

        // Emission remains unchanged during the donation period.
        assertEq(rwdController.earned(alice), 1 days * maxRate);

        // Authorized rescue; tests StakeToken's access boundary.
        // vm.prank(address(configurator));
        // stkUSDC.rescueToken(address(stataUSDC), bob, donation);

        _initializeStakeToken();

        vm.prank(admin);
        configurator.setDeficitBackstop(address(umbrella));

        // Later, after donation:
        vm.prank(admin);
        configurator.rescueStakeToken(address(stkUSDC), address(stataUSDC), bob, donation);

        assertEq(stataUSDC.balanceOf(bob), donation);
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), accountedBefore);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        // User backing, shares and reward rate are unchanged.
        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stkUSDC.balanceOf(alice), aliceShares);
        assertEq(stkUSDC.previewRedeem(aliceShares), claimBefore);
        assertEq(rwdController.currentEmissionRate(), maxRate);

        skip(1 days);

        assertEq(rwdController.earned(alice), 2 days * maxRate);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, 2 days * maxRate);
        assertEq(rwdt.balanceOf(alice), claimed);
    }

    function test_recovery_cannotWithdrawReservedRewards() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        uint256 budget = duration * 1e18;

        _fundRewards(budget, duration);

        assertEq(rwdController.reservedRewards(), budget);
        assertEq(rwdController.maxRecoverableRewards(), 0);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(RewardsController.InsufficientRecoverableRewards.selector, 1e18, 0));

        rwdController.recoverUnreservedRewards(admin, 1e18);

        skip(duration);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, budget);
        assertEq(rwdController.reservedRewards(), 0);
    }

    function test_recovery_canWithdrawUnreservedRewards() public {
        _initializeRewards();
        _stake(alice, 1000e6);

        uint256 duration = 10 days;
        uint256 budget = duration * 1e18;
        uint256 extra = 200e18;

        _fundRewards(budget, duration);

        // An unrelated party accidentally sends RWD.
        rwdt.mint(bob, extra);

        vm.prank(bob);
        rwdt.transfer(address(rwdController), extra);

        assertEq(rwdController.maxRecoverableRewards(), extra);

        vm.prank(admin);
        rwdController.recoverUnreservedRewards(admin, extra);

        assertEq(rwdt.balanceOf(admin), extra);
        assertEq(rwdController.maxRecoverableRewards(), 0);

        // Scheduled rewards remain fully backed.
        skip(duration);

        vm.prank(alice);
        uint256 claimed = rwdController.claimRewards(alice);

        assertEq(claimed, budget);
        assertEq(rwdt.balanceOf(alice), budget);
    }

    // Admin
    // │
    // ▼
    // PoolConfigurator.onlyOwner
    // │
    // ▼
    // Pool.deficitBackstop()
    // │
    // ▼
    // UmbrellaCore.STAKE_TOKEN()
    // │
    // ▼
    // StakeToken.onlyConfigurator
    // │
    // ▼
    // StakeToken.maxRescue()
    // │
    // ▼
    // stataUSDC.transfer(bob)
    function test_rescue_governanceForwardingSucceeds() public {
        _initializeStakeToken();

        vm.prank(admin);
        configurator.setDeficitBackstop(address(umbrella));

        // Alice provides legitimate staking capital.
        _stake(alice, 1000e6);

        uint256 aliceShares = stkUSDC.balanceOf(alice);
        uint256 accountedBefore = stkUSDC.totalAssets();
        uint256 claimBefore = stkUSDC.previewRedeem(aliceShares);

        assertEq(accountedBefore, 1000e6);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        // Bob obtains 100 stataUSDC and accidentally
        // transfers them directly to StakeToken.
        uint256 donation = 100e6;

        usdc.mint(bob, donation);

        vm.startPrank(bob);
        usdc.approve(address(stataUSDC), donation);
        stataUSDC.deposit(donation, bob);
        stataUSDC.transfer(address(stkUSDC), donation);
        vm.stopPrank();

        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), 1100e6);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), donation);

        // Real governance call path:
        // admin -> configurator -> registered StakeToken.
        vm.prank(admin);
        configurator.rescueStakeToken(address(stkUSDC), address(stataUSDC), bob, donation);

        // Bob recovers the mistakenly transferred tokens.
        assertEq(stataUSDC.balanceOf(bob), donation);
        assertEq(stkUSDC.maxRescue(address(stataUSDC)), 0);

        // No impact on staking accounting.
        assertEq(stkUSDC.totalAssets(), accountedBefore);
        assertEq(stkUSDC.totalSupply(), aliceShares);
        assertEq(stkUSDC.balanceOf(alice), aliceShares);
        assertEq(stkUSDC.previewRedeem(aliceShares), claimBefore);

        // The contract still holds all accounted backing.
        assertEq(stataUSDC.balanceOf(address(stkUSDC)), accountedBefore);
    }

    function test_rescue_rejectsUnregisteredStakeToken() public {
        _initializeStakeToken();

        vm.prank(admin);
        configurator.setDeficitBackstop(address(umbrella));

        // Valid contract dependencies, but NOT registered.
        StakeToken unregistered = new StakeToken(stataUSDC, address(umbrella), 100e6, provider);

        assertEq(unregistered.UMBRELLA_CORE(), address(umbrella));

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(PoolConfigurator.InvalidStakeToken.selector, address(unregistered)));

        configurator.rescueStakeToken(address(unregistered), address(stataUSDC), bob, 100e6);
    }

    function test_rescue_forwardingRejectsUnauthorized() public {
        vm.prank(alice);
        vm.expectRevert();

        configurator.rescueStakeToken(address(stkUSDC), address(stataUSDC), alice, 100e6);
    }

    function test_rescue_revertsWithoutRegisteredBackstop() public {
        _initializeStakeToken();

        // Pool.deficitBackstop() is still address(0).

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(PoolConfigurator.InvalidUmbrellaCore.selector, address(0)));

        configurator.rescueStakeToken(address(stkUSDC), address(stataUSDC), bob, 100e6);
    }
}
