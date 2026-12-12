// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title IClaimTopicsRegistry
/// @notice Interface for managing mandatory investor claim topics.
interface IClaimTopicsRegistry {
    event ClaimTopicAdded(uint256 indexed claimTopic);
    event ClaimTopicRemoved(uint256 indexed claimTopic);

    /// @notice Adds a mandatory claim topic.
    /// @param claimTopic The topic identifier to add.
    function addClaimTopic(uint256 claimTopic) external;

    /// @notice Removes a mandatory claim topic.
    /// @param claimTopic The topic identifier to remove.
    function removeClaimTopic(uint256 claimTopic) external;

    /// @notice Returns all mandatory claim topics.
    /// @dev The ordering of topics is not guaranteed.
    function getClaimTopics() external view returns (uint256[] memory);
}
