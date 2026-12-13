// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import { ITrustedIssuersRegistry } from "../interfaces/ITrustedIssuersRegistry.sol";

/// @title TrustedIssuersRegistry
/// @notice Maintains trusted claim issuers and their authorized claim topics.
/// @dev Forward and reverse indexes must remain synchronized. Issuer and topic ordering is not guaranteed.
contract TrustedIssuersRegistry is ITrustedIssuersRegistry, Ownable2Step {
    using EnumerableSet for EnumerableSet.AddressSet;
    using EnumerableSet for EnumerableSet.UintSet;

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    error InvalidIssuer();
    error IssuerAlreadyExists(address issuer);
    error IssuerNotFound(address issuer);
    error EmptyClaimTopics();
    error ClaimTopicLimitReached();
    error TrustedIssuerLimitReached();
    error DuplicateClaimTopic(uint256 claimTopic);

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    uint256 public constant MAX_TRUSTED_ISSUERS = 50;
    uint256 public constant MAX_CLAIM_TOPICS = 15;

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    EnumerableSet.AddressSet private _trustedIssuers;

    mapping(address => EnumerableSet.UintSet) private _issuerTopics;

    mapping(uint256 => EnumerableSet.AddressSet) private _topicIssuers;

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address initialOwner) Ownable(initialOwner) { }

    /*//////////////////////////////////////////////////////////////
                            ADMIN FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc ITrustedIssuersRegistry
    function addTrustedIssuer(address trustedIssuer, uint256[] calldata claimTopics) external override onlyOwner {
        if (trustedIssuer == address(0)) {
            revert InvalidIssuer();
        }

        if (_trustedIssuers.contains(trustedIssuer)) {
            revert IssuerAlreadyExists(trustedIssuer);
        }

        if (_trustedIssuers.length() >= MAX_TRUSTED_ISSUERS) {
            revert TrustedIssuerLimitReached();
        }

        _validateClaimTopics(claimTopics);

        _trustedIssuers.add(trustedIssuer);

        _addIssuerTopics(trustedIssuer, claimTopics);

        emit TrustedIssuerAdded(trustedIssuer, claimTopics);
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function removeTrustedIssuer(address trustedIssuer) external override onlyOwner {
        _requireTrustedIssuer(trustedIssuer);

        _removeIssuerTopics(trustedIssuer);

        _trustedIssuers.remove(trustedIssuer);

        emit TrustedIssuerRemoved(trustedIssuer);
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function updateIssuerClaimTopics(address trustedIssuer, uint256[] calldata claimTopics)
        external
        override
        onlyOwner
    {
        _requireTrustedIssuer(trustedIssuer);

        _validateClaimTopics(claimTopics);

        _removeIssuerTopics(trustedIssuer);

        _addIssuerTopics(trustedIssuer, claimTopics);

        emit ClaimTopicsUpdated(trustedIssuer, claimTopics);
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc ITrustedIssuersRegistry
    function getTrustedIssuers() external view override returns (address[] memory) {
        return _trustedIssuers.values();
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function isTrustedIssuer(address issuer) external view override returns (bool) {
        return _trustedIssuers.contains(issuer);
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function getTrustedIssuerClaimTopics(address trustedIssuer) external view override returns (uint256[] memory) {
        _requireTrustedIssuer(trustedIssuer);

        return _issuerTopics[trustedIssuer].values();
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function getTrustedIssuersForClaimTopic(uint256 claimTopic) external view override returns (address[] memory) {
        return _topicIssuers[claimTopic].values();
    }

    /// @inheritdoc ITrustedIssuersRegistry
    function hasClaimTopic(address issuer, uint256 claimTopic) external view override returns (bool) {
        return _issuerTopics[issuer].contains(claimTopic);
    }

    /// @notice Returns the number of registered trusted issuers.
    function trustedIssuerCount() external view returns (uint256) {
        return _trustedIssuers.length();
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function _requireTrustedIssuer(address issuer) internal view {
        if (!_trustedIssuers.contains(issuer)) {
            revert IssuerNotFound(issuer);
        }
    }

    function _validateClaimTopics(uint256[] calldata claimTopics) internal pure {
        uint256 length = claimTopics.length;

        if (length == 0) {
            revert EmptyClaimTopics();
        }

        if (length > MAX_CLAIM_TOPICS) {
            revert ClaimTopicLimitReached();
        }
    }

    function _addIssuerTopics(address issuer, uint256[] calldata claimTopics) internal {
        EnumerableSet.UintSet storage topics = _issuerTopics[issuer];

        uint256 length = claimTopics.length;

        for (uint256 i; i < length; ++i) {
            uint256 topic = claimTopics[i];

            if (!topics.add(topic)) {
                revert DuplicateClaimTopic(topic);
            }

            _topicIssuers[topic].add(issuer);
        }
    }

    function _removeIssuerTopics(address issuer) internal {
        EnumerableSet.UintSet storage topics = _issuerTopics[issuer];

        while (topics.length() != 0) {
            uint256 topic = topics.at(topics.length() - 1);

            _topicIssuers[topic].remove(issuer);

            topics.remove(topic);
        }
    }
}
