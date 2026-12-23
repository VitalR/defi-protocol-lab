// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import { KeyManager } from "./KeyManager.sol";
import { KeyPurposes } from "../libraries/KeyPurposes.sol";
import { IClaimHolder } from "../interfaces/IClaimHolder.sol";
import { IClaimIssuer } from "../interfaces/IClaimIssuer.sol";

/// @title Identity
/// @notice On-chain identity supporting key and claim management.
/// @dev Educational ERC-734/735-inspired implementation.
///      Only external, contract-based claim issuers are supported.
contract Identity is KeyManager, IClaimHolder {
    using EnumerableSet for EnumerableSet.Bytes32Set;

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    error UnauthorizedClaimKey(address caller);
    error InvalidClaimIssuer(address issuer);
    error UnsupportedClaimScheme(uint256 scheme);
    error InvalidClaim();
    error ClaimNotFound(bytes32 claimId);

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    uint256 public constant ECDSA_SCHEME = 1;

    /*//////////////////////////////////////////////////////////////
                                 TYPES
    //////////////////////////////////////////////////////////////*/

    struct Claim {
        uint256 topic;
        uint256 scheme;
        address issuer;
        bytes signature;
        bytes data;
        string uri;
    }

    /*//////////////////////////////////////////////////////////////
                                STORAGE
    //////////////////////////////////////////////////////////////*/

    mapping(bytes32 => Claim) private _claims;

    mapping(uint256 => EnumerableSet.Bytes32Set) private _claimsByTopic;

    /*//////////////////////////////////////////////////////////////
                               MODIFIERS
    //////////////////////////////////////////////////////////////*/

    modifier onlyClaimKey() {
        if (!keyHasPurpose(keyId(msg.sender), KeyPurposes.CLAIM)) {
            revert UnauthorizedClaimKey(msg.sender);
        }

        _;
    }

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address initialManagementKey) KeyManager(initialManagementKey) { }

    /*//////////////////////////////////////////////////////////////
                            CLAIM MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IClaimHolder
    function addClaim(
        uint256 topic,
        uint256 scheme,
        address issuer,
        bytes memory signature,
        bytes memory data,
        string memory uri
    ) public override onlyClaimKey returns (bytes32 claimId) {
        if (issuer == address(this) || issuer.code.length == 0) {
            revert InvalidClaimIssuer(issuer);
        }

        if (scheme != ECDSA_SCHEME) {
            revert UnsupportedClaimScheme(scheme);
        }

        if (!IClaimIssuer(issuer).isClaimValid(address(this), topic, signature, data)) {
            revert InvalidClaim();
        }

        claimId = computeClaimId(issuer, topic);

        bool exists = _claims[claimId].issuer != address(0);

        _claims[claimId] =
            Claim({ topic: topic, scheme: scheme, issuer: issuer, signature: signature, data: data, uri: uri });

        if (!exists) {
            _claimsByTopic[topic].add(claimId);

            _emitClaimAdded(claimId);
        } else {
            _emitClaimChanged(claimId);
        }
    }

    /// @inheritdoc IClaimHolder
    function removeClaim(bytes32 claimId) external override onlyClaimKey returns (bool) {
        Claim storage claim = _claims[claimId];

        if (claim.issuer == address(0)) {
            revert ClaimNotFound(claimId);
        }

        _claimsByTopic[claim.topic].remove(claimId);

        emit ClaimRemoved(claimId, claim.topic, claim.scheme, claim.issuer, claim.signature, claim.data, claim.uri);

        delete _claims[claimId];

        return true;
    }

    /*//////////////////////////////////////////////////////////////
                             VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IClaimHolder
    function getClaim(bytes32 claimId)
        external
        view
        override
        returns (
            uint256 topic,
            uint256 scheme,
            address issuer,
            bytes memory signature,
            bytes memory data,
            string memory uri
        )
    {
        Claim storage claim = _claims[claimId];

        return (claim.topic, claim.scheme, claim.issuer, claim.signature, claim.data, claim.uri);
    }

    /// @inheritdoc IClaimHolder
    function getClaimIdsByTopic(uint256 topic) external view override returns (bytes32[] memory) {
        return _claimsByTopic[topic].values();
    }

    /// @notice Checks whether the specified claim is stored.
    function containsClaim(bytes32 claimId) external view returns (bool) {
        return _claims[claimId].issuer != address(0);
    }

    /// @notice Derives the deterministic storage identifier.
    function computeClaimId(address issuer, uint256 topic) public pure returns (bytes32) {
        return keccak256(abi.encode(issuer, topic));
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function _emitClaimAdded(bytes32 claimId) internal {
        Claim storage claim = _claims[claimId];

        emit ClaimAdded(claimId, claim.topic, claim.scheme, claim.issuer, claim.signature, claim.data, claim.uri);
    }

    function _emitClaimChanged(bytes32 claimId) internal {
        Claim storage claim = _claims[claimId];

        emit ClaimChanged(claimId, claim.topic, claim.scheme, claim.issuer, claim.signature, claim.data, claim.uri);
    }
}
