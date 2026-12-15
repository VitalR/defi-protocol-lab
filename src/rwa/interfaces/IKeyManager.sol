// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title IKeyManager
/// @notice ERC-734-inspired key management interface.
/// @dev Generic execution and approval functions are intentionally excluded from this interface.
interface IKeyManager {
    event KeyAdded(bytes32 indexed key, uint256 indexed purpose, uint256 indexed keyType);

    event KeyRemoved(bytes32 indexed key, uint256 indexed purpose, uint256 indexed keyType);

    function addKey(bytes32 key, uint256 purpose, uint256 keyType) external returns (bool);

    function removeKey(bytes32 key, uint256 purpose) external returns (bool);

    function getKey(bytes32 key) external view returns (uint256[] memory purposes, uint256 keyType, bytes32 keyId);

    function getKeyPurposes(bytes32 key) external view returns (uint256[] memory);

    function getKeysByPurpose(uint256 purpose) external view returns (bytes32[] memory);

    function keyHasPurpose(bytes32 key, uint256 purpose) external view returns (bool);
}
