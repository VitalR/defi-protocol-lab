// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title KeyPurposes
/// @notice Key purposes and supported key types.
library KeyPurposes {
    uint256 internal constant MANAGEMENT = 1;
    uint256 internal constant ACTION = 2;
    uint256 internal constant CLAIM = 3;

    uint256 internal constant ECDSA = 1;
}
