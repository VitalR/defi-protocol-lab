// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title IClaimIssuer
/// @notice Minimal interface for external claim validation.
interface IClaimIssuer {
    /// @notice Checks whether an attestation is valid.
    /// @param identity The subject identity contract.
    /// @param topic The claim topic.
    /// @param signature The issuer's signature.
    /// @param data The signed claim data.
    function isClaimValid(address identity, uint256 topic, bytes calldata signature, bytes calldata data)
        external
        view
        returns (bool);
}
