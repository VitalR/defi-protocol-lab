// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title ClaimTopics
/// @notice Defines claim topic identifiers used by the RWA protocol.
library ClaimTopics {
    uint256 internal constant KYC_VERIFIED = 1;
    uint256 internal constant ACCREDITED_INVESTOR = 2;
    uint256 internal constant AML_VERIFIED = 3;
}
