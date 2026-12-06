// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { DecimalMath, Math } from "src/common/math/DecimalMath.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";

/// @title ReserveLogic
/// @notice Implements reserve index accrual, treasury accounting and interest rate calculations.
/// @dev Operates on the caller's reserve storage. Does not perform reserve registration or user-level validation.
library ReserveLogic {
    error InvalidTimestamp(uint256 timestamp, uint256 lastUpdateTimestamp);

    uint256 internal constant BASE_RATE = 0.02e18; // 2%
    uint256 internal constant SLOPE1 = 0.04e18; // 4%;  slope1 - pre-kink slope
    uint256 internal constant SLOPE2 = 0.75e18; // 75%; slope2 - post-kink slope
    uint256 internal constant OPTIMAL_UTILIZATION = 0.8e18; // 80%
    uint256 internal constant DEFAULT_RESERVE_FACTOR = 0.1e18; // 10%
    uint256 internal constant SECONDS_PER_YEAR = 365 days;

    // =============================================================
    //                          INDEX PREVIEWS
    // =============================================================

    /// @notice Calculates the borrow index at a given timestamp.
    function previewBorrowIndex(DataTypes.ReserveData storage reserve, uint256 timestamp)
        internal
        view
        returns (uint256)
    {
        DataTypes.ReserveState storage state = reserve.state;

        require(timestamp >= state.lastUpdateTimestamp, InvalidTimestamp(timestamp, state.lastUpdateTimestamp));

        uint256 elapsed = timestamp - state.lastUpdateTimestamp;

        if (elapsed == 0) return state.borrowIndex;

        uint256 growth = Math.mulDiv(state.borrowIndex, state.currentBorrowRate, DecimalMath.WAD, Math.Rounding.Ceil);

        growth = Math.mulDiv(growth, elapsed, SECONDS_PER_YEAR, Math.Rounding.Ceil);

        return state.borrowIndex + growth;
    }

    /// @notice Calculates the liquidity index at a given timestamp.
    function previewLiquidityIndex(DataTypes.ReserveData storage reserve, uint256 timestamp)
        internal
        view
        returns (uint256)
    {
        DataTypes.ReserveState storage state = reserve.state;

        require(timestamp >= state.lastUpdateTimestamp, InvalidTimestamp(timestamp, state.lastUpdateTimestamp));

        uint256 elapsed = timestamp - state.lastUpdateTimestamp;

        if (elapsed == 0) return state.liquidityIndex;

        uint256 growth =
            Math.mulDiv(state.liquidityIndex, state.currentLiquidityRate, DecimalMath.WAD, Math.Rounding.Floor);

        growth = Math.mulDiv(growth, elapsed, SECONDS_PER_YEAR, Math.Rounding.Floor);

        return state.liquidityIndex + growth;
    }

    /// @notice Returns the borrow index accrued to the current time.
    function getNormalizedDebt(DataTypes.ReserveData storage reserve) internal view returns (uint256) {
        return previewBorrowIndex(reserve, block.timestamp);
    }

    /// @notice Returns the liquidity index accrued to the current time.
    function getNormalizedIncome(DataTypes.ReserveData storage reserve) internal view returns (uint256) {
        return previewLiquidityIndex(reserve, block.timestamp);
    }

    // =============================================================
    //                         STATE ACCRUAL
    // =============================================================

    /// @notice Settles reserve interest using previously stored rates.
    /// @dev Must execute before financial mutations affecting the reserve.
    function updateState(DataTypes.ReserveData storage reserve) internal {
        DataTypes.ReserveState storage state = reserve.state;

        if (block.timestamp == state.lastUpdateTimestamp) return;

        uint256 newBorrowIndex = previewBorrowIndex(reserve, block.timestamp);

        uint256 newLiquidityIndex = previewLiquidityIndex(reserve, block.timestamp);

        uint256 scaledDebt = ScaledDebtToken(reserve.debtToken).scaledTotalSupply();

        uint256 debtBefore = scaledDebtToActual(scaledDebt, state.borrowIndex);

        uint256 debtAfter = scaledDebtToActual(scaledDebt, newBorrowIndex);

        uint256 treasuryAccrual =
            Math.mulDiv(debtAfter - debtBefore, state.reserveFactor, DecimalMath.WAD, Math.Rounding.Floor);

        state.accruedToTreasuryScaled += Math.mulDiv(
            treasuryAccrual, DecimalMath.WAD, newLiquidityIndex, Math.Rounding.Floor
        );

        state.borrowIndex = newBorrowIndex;
        state.liquidityIndex = newLiquidityIndex;
        state.lastUpdateTimestamp = block.timestamp;
    }

    // =============================================================
    //                       INTEREST RATES
    // =============================================================

    /// @notice Recalculates rates for the next accrual interval.
    /// @dev Assumes historical state has been settled and the current
    /// financial mutation has already been applied.
    function updateInterestRates(DataTypes.ReserveData storage reserve) internal {
        DataTypes.ReserveState storage state = reserve.state;

        uint256 debt = totalDebtAtIndex(reserve, state.borrowIndex);

        uint256 utilizationWad = calculateUtilization(state.availableLiquidity, debt);

        uint256 newBorrowRate = calculateBorrowRate(utilizationWad);

        uint256 newLiquidityRate = calculateLiquidityRate(reserve, newBorrowRate);

        state.currentBorrowRate = newBorrowRate;
        state.currentLiquidityRate = newLiquidityRate;
    }

    /// @notice Calculates reserve utilization in WAD precision.
    function calculateUtilization(uint256 liquidity, uint256 debt) internal pure returns (uint256) {
        uint256 totalLiquidity = liquidity + debt;

        if (totalLiquidity == 0) return 0;

        return DecimalMath.ratioWad(debt, totalLiquidity, Math.Rounding.Trunc);
    }

    /// @notice Calculates the variable borrow rate using a kink model.
    function calculateBorrowRate(uint256 utilizationWad) internal pure returns (uint256) {
        if (utilizationWad <= OPTIMAL_UTILIZATION) {
            uint256 slopeContribution = Math.mulDiv(SLOPE1, utilizationWad, OPTIMAL_UTILIZATION, Math.Rounding.Trunc);

            return BASE_RATE + slopeContribution;
        }

        uint256 excessUtilizationWad = DecimalMath.ratioWad(
            utilizationWad - OPTIMAL_UTILIZATION, DecimalMath.WAD - OPTIMAL_UTILIZATION, Math.Rounding.Trunc
        );

        uint256 postKinkContribution = Math.mulDiv(SLOPE2, excessUtilizationWad, DecimalMath.WAD, Math.Rounding.Trunc);

        return BASE_RATE + SLOPE1 + postKinkContribution;
    }

    /// @notice Calculates the supplier distribution rate.
    /// @dev Includes accrued but unminted treasury claims in the
    /// effective supply denominator.
    function calculateLiquidityRate(DataTypes.ReserveData storage reserve, uint256 borrowRateWad)
        internal
        view
        returns (uint256)
    {
        uint256 scaledSupply = effectiveScaledSupply(reserve);

        uint256 index = getNormalizedIncome(reserve);

        // Round the denominator up to avoid overstating the
        // distribution rate.
        uint256 effectiveSupply = Math.mulDiv(scaledSupply, index, DecimalMath.WAD, Math.Rounding.Ceil);

        if (effectiveSupply == 0) return 0;

        uint256 debt = totalDebtAtIndex(reserve, getNormalizedDebt(reserve));

        uint256 grossSupplyRate = Math.mulDiv(borrowRateWad, debt, effectiveSupply, Math.Rounding.Floor);

        return Math.mulDiv(
            grossSupplyRate, DecimalMath.WAD - reserve.state.reserveFactor, DecimalMath.WAD, Math.Rounding.Floor
        );
    }

    // =============================================================
    //                       ACCOUNTING HELPERS
    // =============================================================

    /// @notice Converts scaled debt to underlying token units.
    function scaledDebtToActual(uint256 scaledDebt, uint256 index) internal pure returns (uint256) {
        return Math.mulDiv(scaledDebt, index, DecimalMath.WAD, Math.Rounding.Ceil);
    }

    /// @notice Calculates aggregate reserve debt at a given index.
    function totalDebtAtIndex(DataTypes.ReserveData storage reserve, uint256 index) internal view returns (uint256) {
        return scaledDebtToActual(ScaledDebtToken(reserve.debtToken).scaledTotalSupply(), index);
    }

    /// @notice Returns issued and accrued scaled supplier claims.
    function effectiveScaledSupply(DataTypes.ReserveData storage reserve) internal view returns (uint256) {
        return ScaledSupplyToken(reserve.supplyToken).scaledTotalSupply() + reserve.state.accruedToTreasuryScaled;
    }
}
