// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title ITrustedIssuersRegistry
/// @notice Manages trusted claim issuers and their
///         authorized claim topics.
interface ITrustedIssuersRegistry {
    event TrustedIssuerAdded(address indexed trustedIssuer, uint256[] claimTopics);

    event TrustedIssuerRemoved(address indexed trustedIssuer);

    event ClaimTopicsUpdated(address indexed trustedIssuer, uint256[] claimTopics);

    function addTrustedIssuer(address trustedIssuer, uint256[] calldata claimTopics) external;

    function removeTrustedIssuer(address trustedIssuer) external;

    function updateIssuerClaimTopics(address trustedIssuer, uint256[] calldata claimTopics) external;

    function getTrustedIssuers() external view returns (address[] memory);

    function isTrustedIssuer(address issuer) external view returns (bool);

    function getTrustedIssuerClaimTopics(address trustedIssuer) external view returns (uint256[] memory);

    function getTrustedIssuersForClaimTopic(uint256 claimTopic) external view returns (address[] memory);

    function hasClaimTopic(address issuer, uint256 claimTopic) external view returns (bool);
}
