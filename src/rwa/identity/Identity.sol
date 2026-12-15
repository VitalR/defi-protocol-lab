// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { KeyManager } from "./KeyManager.sol";

/// @title Identity
/// @notice On-chain identity with configurable key purposes.
/// @dev Claim management will be introduced in M2.4b.
contract Identity is KeyManager {
    constructor(address initialManagementKey) KeyManager(initialManagementKey) { }
}
