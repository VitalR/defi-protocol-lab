// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import { IKeyManager } from "../interfaces/IKeyManager.sol";
import { KeyPurposes } from "../libraries/KeyPurposes.sol";

/// @title KeyManager
/// @notice Manages identity keys and their purposes.
/// @dev Management keys satisfy all supported purpose checks.
///      Explicit purpose enumeration remains independent from effective authorization.
abstract contract KeyManager is IKeyManager {
    using EnumerableSet for EnumerableSet.UintSet;
    using EnumerableSet for EnumerableSet.Bytes32Set;

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    error InvalidInitialManagementKey();
    error InvalidKey();
    error InvalidPurpose(uint256 purpose);
    error UnsupportedKeyType(uint256 keyType);
    error KeyTypeMismatch(bytes32 key);
    error KeyPurposeAlreadyExists(bytes32 key, uint256 purpose);
    error KeyPurposeNotFound(bytes32 key, uint256 purpose);
    error UnauthorizedManagementKey(address caller);
    error LastManagementKey();

    /*//////////////////////////////////////////////////////////////
                                 TYPES
    //////////////////////////////////////////////////////////////*/

    struct Key {
        uint256 keyType;
        EnumerableSet.UintSet purposes;
    }

    /*//////////////////////////////////////////////////////////////
                                STORAGE
    //////////////////////////////////////////////////////////////*/

    mapping(bytes32 => Key) private _keys;

    mapping(uint256 => EnumerableSet.Bytes32Set) private _keysByPurpose;

    /*//////////////////////////////////////////////////////////////
                               MODIFIERS
    //////////////////////////////////////////////////////////////*/

    modifier onlyManagementKey() {
        if (!keyHasPurpose(keyId(msg.sender), KeyPurposes.MANAGEMENT)) {
            revert UnauthorizedManagementKey(msg.sender);
        }

        _;
    }

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address initialManagementKey) {
        if (initialManagementKey == address(0)) {
            revert InvalidInitialManagementKey();
        }

        _addKey(keyId(initialManagementKey), KeyPurposes.MANAGEMENT, KeyPurposes.ECDSA);
    }

    /*//////////////////////////////////////////////////////////////
                            KEY MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IKeyManager
    function addKey(bytes32 key, uint256 purpose, uint256 keyType) external override onlyManagementKey returns (bool) {
        _addKey(key, purpose, keyType);

        return true;
    }

    /// @inheritdoc IKeyManager
    function removeKey(bytes32 key, uint256 purpose) external override onlyManagementKey returns (bool) {
        Key storage record = _keys[key];

        if (!record.purposes.contains(purpose)) {
            revert KeyPurposeNotFound(key, purpose);
        }

        if (purpose == KeyPurposes.MANAGEMENT && _keysByPurpose[purpose].length() == 1) {
            revert LastManagementKey();
        }

        uint256 keyType = record.keyType;

        record.purposes.remove(purpose);
        _keysByPurpose[purpose].remove(key);

        if (record.purposes.length() == 0) {
            record.keyType = 0;
        }

        emit KeyRemoved(key, purpose, keyType);

        return true;
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IKeyManager
    function getKey(bytes32 key)
        external
        view
        override
        returns (uint256[] memory purposes, uint256 keyType, bytes32 storedKey)
    {
        Key storage record = _keys[key];

        purposes = record.purposes.values();
        keyType = record.keyType;

        storedKey = purposes.length == 0 ? bytes32(0) : key;
    }

    /// @inheritdoc IKeyManager
    function getKeyPurposes(bytes32 key) external view override returns (uint256[] memory) {
        return _keys[key].purposes.values();
    }

    /// @inheritdoc IKeyManager
    function getKeysByPurpose(uint256 purpose) external view override returns (bytes32[] memory) {
        return _keysByPurpose[purpose].values();
    }

    /// @inheritdoc IKeyManager
    function keyHasPurpose(bytes32 key, uint256 purpose) public view override returns (bool) {
        if (!_isSupportedPurpose(purpose)) {
            return false;
        }

        EnumerableSet.UintSet storage purposes = _keys[key].purposes;

        return purposes.contains(KeyPurposes.MANAGEMENT) || purposes.contains(purpose);
    }

    /// @notice Derives an EVM address-based key identifier.
    function keyId(address account) public pure returns (bytes32) {
        return keccak256(abi.encode(account));
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function _addKey(bytes32 key, uint256 purpose, uint256 keyType) internal {
        if (key == bytes32(0)) {
            revert InvalidKey();
        }

        if (!_isSupportedPurpose(purpose)) {
            revert InvalidPurpose(purpose);
        }

        Key storage record = _keys[key];

        if (record.purposes.length() != 0 && record.keyType != keyType) {
            revert KeyTypeMismatch(key);
        }

        if (keyType != KeyPurposes.ECDSA) {
            revert UnsupportedKeyType(keyType);
        }

        if (!record.purposes.add(purpose)) {
            revert KeyPurposeAlreadyExists(key, purpose);
        }

        record.keyType = keyType;

        _keysByPurpose[purpose].add(key);

        emit KeyAdded(key, purpose, keyType);
    }

    function _isSupportedPurpose(uint256 purpose) internal pure returns (bool) {
        return purpose == KeyPurposes.MANAGEMENT || purpose == KeyPurposes.ACTION || purpose == KeyPurposes.CLAIM;
    }
}
