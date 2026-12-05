// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IPool } from "src/lending/interfaces/IPool.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";

/// @title PoolStorage
/// @notice Defines the persistent storage layout of the lending Pool.
/// @dev Inherited by Pool. Not deployed as a separate storage contract.
abstract contract PoolStorage is IPool {
    address public deficitBackstop;

    mapping(address asset => DataTypes.ReserveData reserve) internal _reserves;

    address[] internal _reservesList;

    mapping(address user => mapping(address asset => bool enabled)) internal _usingAsCollateral;
}
