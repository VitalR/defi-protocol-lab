// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";

import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { ReserveLogic } from "src/lending/libraries/ReserveLogic.sol";
import { ReserveLogicHarness } from "test/helpers/ReserveLogicHarness.sol";

contract MockScaledTotalSupply {
    uint256 public scaledTotalSupply;

    function setScaledTotalSupply(uint256 value) external {
        scaledTotalSupply = value;
    }
}

contract ReserveLogicTest is Test {
    ReserveLogicHarness internal harness;

    MockScaledTotalSupply internal supplyToken;
    MockScaledTotalSupply internal debtToken;

    uint256 internal constant WAD = 1e18;
    uint256 internal constant YEAR = 365 days;
    uint256 internal constant START = 1_000_000;

    function setUp() public {
        vm.warp(START);

        harness = new ReserveLogicHarness();

        supplyToken = new MockScaledTotalSupply();
        debtToken = new MockScaledTotalSupply();

        supplyToken.setScaledTotalSupply(1000e6);
        debtToken.setScaledTotalSupply(800e6);

        DataTypes.ReserveData memory reserve;

        reserve.initialized = true;
        reserve.decimals = 6;

        reserve.supplyToken = address(supplyToken);
        reserve.debtToken = address(debtToken);

        reserve.state.borrowIndex = WAD;
        reserve.state.liquidityIndex = WAD;

        reserve.state.currentBorrowRate = 0.06e18;
        reserve.state.currentLiquidityRate = 0.0432e18;

        reserve.state.availableLiquidity = 200e6;
        reserve.state.reserveFactor = 0.1e18;
        reserve.state.lastUpdateTimestamp = START;

        harness.setReserve(reserve);
    }

    function test_previewIndexes_sameTimestamp() public view {
        assertEq(harness.previewBorrowIndex(START), WAD);
        assertEq(harness.previewLiquidityIndex(START), WAD);
    }

    function test_previewIndexes_afterOneYear() public view {
        assertEq(harness.previewBorrowIndex(START + YEAR), 1.06e18);

        assertEq(harness.previewLiquidityIndex(START + YEAR), 1.0432e18);
    }

    function test_previewBorrowIndex_revertsOnPastTimestamp() public {
        vm.expectRevert(abi.encodeWithSelector(ReserveLogic.InvalidTimestamp.selector, START - 1, START));

        harness.previewBorrowIndex(START - 1);
    }

    function test_previewLiquidityIndex_revertsOnPastTimestamp() public {
        vm.expectRevert(abi.encodeWithSelector(ReserveLogic.InvalidTimestamp.selector, START - 1, START));

        harness.previewLiquidityIndex(START - 1);
    }

    function test_normalizedIndexes_doNotMutateStorage() public {
        vm.warp(START + YEAR);

        assertEq(harness.getNormalizedDebt(), 1.06e18);
        assertEq(harness.getNormalizedIncome(), 1.0432e18);

        DataTypes.ReserveData memory reserve = harness.getReserve();

        assertEq(reserve.state.borrowIndex, WAD);
        assertEq(reserve.state.liquidityIndex, WAD);
        assertEq(reserve.state.lastUpdateTimestamp, START);
    }

    function test_updateState_settlesIndexesAndTreasury() public {
        vm.warp(START + YEAR);

        harness.updateState();

        DataTypes.ReserveData memory reserve = harness.getReserve();

        assertEq(reserve.state.borrowIndex, 1.06e18);
        assertEq(reserve.state.liquidityIndex, 1.0432e18);

        assertEq(reserve.state.lastUpdateTimestamp, START + YEAR);

        // Debt increased from 800 to 848 USDC.
        // Treasury receives 10% of accrued interest: 4.8 USDC.
        // Convert the resulting claim to scaled token units.
        uint256 expectedTreasuryScaled = uint256(4_800_000) * WAD / uint256(1.0432e18);

        assertEq(reserve.state.accruedToTreasuryScaled, expectedTreasuryScaled);

        // Accrual must not modify historical rates or cash.
        assertEq(reserve.state.currentBorrowRate, 0.06e18);
        assertEq(reserve.state.currentLiquidityRate, 0.0432e18);
        assertEq(reserve.state.availableLiquidity, 200e6);
    }

    function test_updateState_isIdempotentAtSameTimestamp() public {
        vm.warp(START + YEAR);

        harness.updateState();

        DataTypes.ReserveData memory beforeState = harness.getReserve();

        harness.updateState();

        DataTypes.ReserveData memory afterState = harness.getReserve();

        assertEq(keccak256(abi.encode(beforeState)), keccak256(abi.encode(afterState)));
    }

    function test_calculateUtilization_boundaries() public view {
        assertEq(harness.calculateUtilization(0, 0), 0);
        assertEq(harness.calculateUtilization(100e6, 0), 0);
        assertEq(harness.calculateUtilization(200e6, 800e6), 0.8e18);
        assertEq(harness.calculateUtilization(0, 100e6), WAD);
    }

    function test_calculateBorrowRate_kinkBoundaries() public view {
        assertEq(harness.calculateBorrowRate(0), 0.02e18);
        assertEq(harness.calculateBorrowRate(0.4e18), 0.04e18);
        assertEq(harness.calculateBorrowRate(0.8e18), 0.06e18);
        assertEq(harness.calculateBorrowRate(0.9e18), 0.435e18);
        assertEq(harness.calculateBorrowRate(WAD), 0.81e18);
    }

    function test_updateInterestRates_doesNotAccrueIndexes() public {
        // Simulate repayment of 400 USDC.
        debtToken.setScaledTotalSupply(400e6);

        DataTypes.ReserveData memory reserve = harness.getReserve();

        reserve.state.availableLiquidity = 600e6;

        harness.setReserve(reserve);

        harness.updateInterestRates();

        reserve = harness.getReserve();

        // Utilization = 40%.
        // Borrow rate = 4%.
        // Liquidity rate = 4% * 400 / 1000 * 90% = 1.44%.
        assertEq(reserve.state.currentBorrowRate, 0.04e18);
        assertEq(reserve.state.currentLiquidityRate, 0.0144e18);

        assertEq(reserve.state.borrowIndex, WAD);
        assertEq(reserve.state.liquidityIndex, WAD);
        assertEq(reserve.state.lastUpdateTimestamp, START);
        assertEq(reserve.state.accruedToTreasuryScaled, 0);
    }

    function testFuzz_calculateBorrowRate_isMonotonic(uint256 u1, uint256 u2) public {
        u1 = bound(u1, 0, WAD);
        u2 = bound(u2, u1, WAD);

        assertLe(harness.calculateBorrowRate(u1), harness.calculateBorrowRate(u2));
    }

    function testFuzz_previewIndexes_areMonotonic(uint256 elapsed1, uint256 elapsed2) public {
        elapsed1 = bound(elapsed1, 0, 10 * YEAR);
        elapsed2 = bound(elapsed2, elapsed1, 10 * YEAR);

        assertLe(harness.previewBorrowIndex(START + elapsed1), harness.previewBorrowIndex(START + elapsed2));

        assertLe(harness.previewLiquidityIndex(START + elapsed1), harness.previewLiquidityIndex(START + elapsed2));
    }

    function test_updateState_noTreasuryAccrualWhenDebtIsZero() public {
        debtToken.setScaledTotalSupply(0);

        DataTypes.ReserveData memory reserve = harness.getReserve();

        reserve.state.availableLiquidity = 1000e6;
        reserve.state.currentLiquidityRate = 0;
        reserve.state.currentBorrowRate = 0.02e18;

        harness.setReserve(reserve);

        vm.warp(START + YEAR);

        harness.updateState();

        reserve = harness.getReserve();

        assertEq(reserve.state.accruedToTreasuryScaled, 0);
        assertEq(reserve.state.borrowIndex, 1.02e18);
        assertEq(reserve.state.liquidityIndex, WAD);
        assertEq(reserve.state.availableLiquidity, 1000e6);
        assertEq(reserve.state.lastUpdateTimestamp, START + YEAR);
    }

    function test_updateState_noTreasuryAccrualWhenReserveFactorIsZero() public {
        DataTypes.ReserveData memory reserve = harness.getReserve();

        reserve.state.reserveFactor = 0;

        // All borrower interest is distributed to suppliers.
        // 6% * 800 / 1000 = 4.8%.
        reserve.state.currentLiquidityRate = 0.048e18;

        harness.setReserve(reserve);

        vm.warp(START + YEAR);

        harness.updateState();

        reserve = harness.getReserve();

        assertEq(reserve.state.accruedToTreasuryScaled, 0);
        assertEq(reserve.state.borrowIndex, 1.06e18);
        assertEq(reserve.state.liquidityIndex, 1.048e18);
        assertEq(reserve.state.lastUpdateTimestamp, START + YEAR);
    }

    function test_updateInterestRates_zeroEffectiveSupply() public {
        supplyToken.setScaledTotalSupply(0);
        debtToken.setScaledTotalSupply(0);

        DataTypes.ReserveData memory reserve = harness.getReserve();

        reserve.state.availableLiquidity = 0;
        reserve.state.accruedToTreasuryScaled = 0;

        harness.setReserve(reserve);

        harness.updateInterestRates();

        reserve = harness.getReserve();

        assertEq(reserve.state.currentBorrowRate, 0.02e18);
        assertEq(reserve.state.currentLiquidityRate, 0);
        assertEq(reserve.state.borrowIndex, WAD);
        assertEq(reserve.state.liquidityIndex, WAD);
    }

    function test_updateInterestRates_includesPendingTreasuryClaims() public {
        supplyToken.setScaledTotalSupply(800e6);

        DataTypes.ReserveData memory reserve = harness.getReserve();

        reserve.state.accruedToTreasuryScaled = 200e6;

        harness.setReserve(reserve);

        harness.updateInterestRates();

        reserve = harness.getReserve();

        // Outstanding debt = 800 USDC.
        // Utilization = 80%.
        // Borrow rate = 6%.
        //
        // Effective supply = 800 + 200 = 1000 USDC.
        // Liquidity rate = 6% * 800 / 1000 * 90% = 4.32%.

        assertEq(reserve.state.currentBorrowRate, 0.06e18);
        assertEq(reserve.state.currentLiquidityRate, 0.0432e18);

        assertEq(reserve.state.accruedToTreasuryScaled, 200e6);
        assertEq(supplyToken.scaledTotalSupply(), 800e6);
        assertEq(reserve.state.liquidityIndex, WAD);

        // Ignoring pending treasury claims would produce
        // an incorrectly inflated liquidity rate of 5.4%.
        assertLt(reserve.state.currentLiquidityRate, 0.054e18);
    }

    function test_scaledDebtToActual_roundsUp() public view {
        uint256 index = 1.5e18;

        assertEq(harness.scaledDebtToActual(0, index), 0);
        assertEq(harness.scaledDebtToActual(1, index), 2);
        assertEq(harness.scaledDebtToActual(2, index), 3);
        assertEq(harness.scaledDebtToActual(3, index), 5);
        assertEq(harness.scaledDebtToActual(4, index), 6);
    }

    function test_previewIndexes_preserveDirectionalRounding() public {
        DataTypes.ReserveData memory reserve = harness.getReserve();

        // Create a fractional result during the first mulDiv.
        reserve.state.borrowIndex = WAD + 1;
        reserve.state.liquidityIndex = WAD + 1;

        reserve.state.currentBorrowRate = 0.5e18;
        reserve.state.currentLiquidityRate = 0.5e18;

        harness.setReserve(reserve);

        uint256 borrowIndex = harness.previewBorrowIndex(START + YEAR);
        uint256 liquidityIndex = harness.previewLiquidityIndex(START + YEAR);

        assertEq(borrowIndex, 1_500_000_000_000_000_002);
        assertEq(liquidityIndex, 1_500_000_000_000_000_001);

        assertEq(borrowIndex - liquidityIndex, 1);
    }

    function test_updateState_accruesSequentialIntervals() public {
        // First half-year.
        vm.warp(START + YEAR / 2);

        harness.updateState();

        DataTypes.ReserveData memory reserve = harness.getReserve();

        assertEq(reserve.state.borrowIndex, 1.03e18);
        assertEq(reserve.state.liquidityIndex, 1.0216e18);
        assertEq(reserve.state.lastUpdateTimestamp, START + YEAR / 2);

        uint256 firstTreasuryAccrual = uint256(2_400_000) * WAD / uint256(1.0216e18);

        assertEq(reserve.state.accruedToTreasuryScaled, firstTreasuryAccrual);

        // Second half-year, starting from the updated indexes.
        vm.warp(START + YEAR);

        harness.updateState();

        reserve = harness.getReserve();

        assertEq(reserve.state.borrowIndex, 1.0609e18);
        assertEq(reserve.state.liquidityIndex, 1.04366656e18);
        assertEq(reserve.state.lastUpdateTimestamp, START + YEAR);

        // Debt after first interval: 824 USDC.
        // Debt after second interval: 848.72 USDC.
        //
        // Second interval interest: 24.72 USDC.
        // Treasury allocation: 2.472 USDC.
        uint256 secondTreasuryAccrual = uint256(2_472_000) * WAD / uint256(1.04366656e18);

        assertEq(reserve.state.accruedToTreasuryScaled, firstTreasuryAccrual + secondTreasuryAccrual);

        assertEq(reserve.state.availableLiquidity, 200e6);
        assertEq(reserve.state.currentBorrowRate, 0.06e18);
        assertEq(reserve.state.currentLiquidityRate, 0.0432e18);
    }
}
