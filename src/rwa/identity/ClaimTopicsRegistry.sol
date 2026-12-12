// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import { IClaimTopicsRegistry } from "../interfaces/IClaimTopicsRegistry.sol";

/// @title ClaimTopicsRegistry
/// @notice Maintains the mandatory claim topics required for investor eligibility.
/// @dev Claim topics form an unordered set. Policy changes are restricted to the owner.
contract ClaimTopicsRegistry is IClaimTopicsRegistry, Ownable2Step {
    using EnumerableSet for EnumerableSet.UintSet;

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    error ClaimTopicAlreadyExists(uint256 claimTopic);
    error ClaimTopicNotFound(uint256 claimTopic);
    error ClaimTopicLimitReached();

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    uint256 public constant MAX_CLAIM_TOPICS = 15;

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    EnumerableSet.UintSet private _claimTopics;

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address initialOwner) Ownable(initialOwner) { }

    /*//////////////////////////////////////////////////////////////
                            ADMIN FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IClaimTopicsRegistry
    function addClaimTopic(uint256 claimTopic) external override onlyOwner {
        if (_claimTopics.contains(claimTopic)) {
            revert ClaimTopicAlreadyExists(claimTopic);
        }

        if (_claimTopics.length() >= MAX_CLAIM_TOPICS) {
            revert ClaimTopicLimitReached();
        }

        _claimTopics.add(claimTopic);

        emit ClaimTopicAdded(claimTopic);
    }

    /// @inheritdoc IClaimTopicsRegistry
    function removeClaimTopic(uint256 claimTopic) external override onlyOwner {
        if (!_claimTopics.remove(claimTopic)) {
            revert ClaimTopicNotFound(claimTopic);
        }

        emit ClaimTopicRemoved(claimTopic);
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IClaimTopicsRegistry
    function getClaimTopics() external view override returns (uint256[] memory) {
        return _claimTopics.values();
    }

    /// @notice Checks whether a claim topic is mandatory.
    function containsClaimTopic(uint256 claimTopic) external view returns (bool) {
        return _claimTopics.contains(claimTopic);
    }

    /// @notice Returns the number of mandatory claim topics.
    function claimTopicCount() external view returns (uint256) {
        return _claimTopics.length();
    }
}
