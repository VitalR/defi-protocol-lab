// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import { IAgentRole } from "../interfaces/IAgentRole.sol";
import { IIdentityRegistryStorage } from "../interfaces/IIdentityRegistryStorage.sol";

/// @title IdentityRegistryStorage
/// @notice Shared storage for wallet-to-identity associations.
/// @dev Bound registries and authorized agents share a single authorization set.
contract IdentityRegistryStorage is IIdentityRegistryStorage, IAgentRole, Ownable2Step {
    using EnumerableSet for EnumerableSet.AddressSet;

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    error InvalidWallet();
    error InvalidIdentity();
    error InvalidRegistry();

    error IdentityAlreadyStored(address wallet);
    error IdentityNotFound(address wallet);

    error RegistryAlreadyBound(address registry);
    error RegistryNotBound(address registry);
    error RegistryLimitReached();

    error UnauthorizedAgent(address caller);

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    uint256 public constant MAX_BOUND_REGISTRIES = 300;

    /*//////////////////////////////////////////////////////////////
                                 TYPES
    //////////////////////////////////////////////////////////////*/

    struct IdentityRecord {
        address identity;
        uint16 country;
    }

    /*//////////////////////////////////////////////////////////////
                                STORAGE
    //////////////////////////////////////////////////////////////*/

    mapping(address => IdentityRecord) private _identities;

    EnumerableSet.AddressSet private _boundRegistries;

    /*//////////////////////////////////////////////////////////////
                               MODIFIERS
    //////////////////////////////////////////////////////////////*/

    modifier onlyAgent() {
        if (!_boundRegistries.contains(msg.sender)) {
            revert UnauthorizedAgent(msg.sender);
        }
        _;
    }

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address initialOwner) Ownable(initialOwner) { }

    /*//////////////////////////////////////////////////////////////
                         IDENTITY MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IIdentityRegistryStorage
    function addIdentityToStorage(address userAddress, address identity, uint16 country) external override onlyAgent {
        if (userAddress == address(0)) {
            revert InvalidWallet();
        }

        if (identity == address(0)) {
            revert InvalidIdentity();
        }

        if (_identities[userAddress].identity != address(0)) {
            revert IdentityAlreadyStored(userAddress);
        }

        _identities[userAddress] = IdentityRecord({ identity: identity, country: country });

        emit IdentityStored(userAddress, identity);
    }

    /// @inheritdoc IIdentityRegistryStorage
    function removeIdentityFromStorage(address userAddress) external override onlyAgent {
        IdentityRecord storage record = _requireIdentity(userAddress);

        address oldIdentity = record.identity;

        delete _identities[userAddress];

        emit IdentityUnstored(userAddress, oldIdentity);
    }

    /// @inheritdoc IIdentityRegistryStorage
    function modifyStoredIdentity(address userAddress, address identity) external override onlyAgent {
        if (identity == address(0)) {
            revert InvalidIdentity();
        }

        IdentityRecord storage record = _requireIdentity(userAddress);

        address oldIdentity = record.identity;

        record.identity = identity;

        emit IdentityModified(oldIdentity, identity);
    }

    /// @inheritdoc IIdentityRegistryStorage
    function modifyStoredInvestorCountry(address userAddress, uint16 country) external override onlyAgent {
        IdentityRecord storage record = _requireIdentity(userAddress);

        record.country = country;

        emit CountryModified(userAddress, country);
    }

    /*//////////////////////////////////////////////////////////////
                          REGISTRY MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IIdentityRegistryStorage
    function bindIdentityRegistry(address identityRegistry) external override onlyOwner {
        _bindRegistry(identityRegistry);
    }

    /// @inheritdoc IIdentityRegistryStorage
    function unbindIdentityRegistry(address identityRegistry) external override onlyOwner {
        _unbindRegistry(identityRegistry);
    }

    /// @inheritdoc IAgentRole
    function addAgent(address agent) external override onlyOwner {
        _bindRegistry(agent);
    }

    /// @inheritdoc IAgentRole
    function removeAgent(address agent) external override onlyOwner {
        _unbindRegistry(agent);
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IIdentityRegistryStorage
    function storedIdentity(address userAddress) external view override returns (address) {
        return _identities[userAddress].identity;
    }

    /// @inheritdoc IIdentityRegistryStorage
    function storedInvestorCountry(address userAddress) external view override returns (uint16) {
        return _identities[userAddress].country;
    }

    /// @inheritdoc IIdentityRegistryStorage
    function linkedIdentityRegistries() external view override returns (address[] memory) {
        return _boundRegistries.values();
    }

    /// @inheritdoc IAgentRole
    function isAgent(address agent) external view override returns (bool) {
        return _boundRegistries.contains(agent);
    }

    function contains(address wallet) external view returns (bool) {
        return _identities[wallet].identity != address(0);
    }

    function isRegistryBound(address registry) external view returns (bool) {
        return _boundRegistries.contains(registry);
    }

    function boundRegistryCount() external view returns (uint256) {
        return _boundRegistries.length();
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function _requireIdentity(address wallet) internal view returns (IdentityRecord storage record) {
        record = _identities[wallet];

        if (record.identity == address(0)) {
            revert IdentityNotFound(wallet);
        }
    }

    function _bindRegistry(address registry) internal {
        if (registry == address(0)) {
            revert InvalidRegistry();
        }

        if (_boundRegistries.contains(registry)) {
            revert RegistryAlreadyBound(registry);
        }

        if (_boundRegistries.length() >= MAX_BOUND_REGISTRIES) {
            revert RegistryLimitReached();
        }

        _boundRegistries.add(registry);

        emit AgentAdded(registry);
        emit IdentityRegistryBound(registry);
    }

    function _unbindRegistry(address registry) internal {
        if (!_boundRegistries.remove(registry)) {
            revert RegistryNotBound(registry);
        }

        emit AgentRemoved(registry);
        emit IdentityRegistryUnbound(registry);
    }
}
