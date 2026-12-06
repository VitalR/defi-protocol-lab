// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { ReserveLogic } from "src/lending/libraries/ReserveLogic.sol";

contract ReserveLogicHarness {
    using ReserveLogic for DataTypes.ReserveData;

    DataTypes.ReserveData internal _reserve;

    function setReserve(DataTypes.ReserveData calldata reserve) external {
        _reserve = reserve;
    }

    function getReserve() external view returns (DataTypes.ReserveData memory) {
        return _reserve;
    }

    function updateState() external {
        _reserve.updateState();
    }

    function updateInterestRates() external {
        _reserve.updateInterestRates();
    }

    function previewBorrowIndex(uint256 timestamp) external view returns (uint256) {
        return _reserve.previewBorrowIndex(timestamp);
    }

    function previewLiquidityIndex(uint256 timestamp) external view returns (uint256) {
        return _reserve.previewLiquidityIndex(timestamp);
    }

    function getNormalizedDebt() external view returns (uint256) {
        return _reserve.getNormalizedDebt();
    }

    function getNormalizedIncome() external view returns (uint256) {
        return _reserve.getNormalizedIncome();
    }

    function calculateUtilization(uint256 liquidity, uint256 debt) external pure returns (uint256) {
        return ReserveLogic.calculateUtilization(liquidity, debt);
    }

    function calculateBorrowRate(uint256 utilizationWad) external pure returns (uint256) {
        return ReserveLogic.calculateBorrowRate(utilizationWad);
    }

    function scaledDebtToActual(uint256 scaledDebt, uint256 index) external pure returns (uint256) {
        return ReserveLogic.scaledDebtToActual(scaledDebt, index);
    }
}
