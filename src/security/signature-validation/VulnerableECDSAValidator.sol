// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

contract VulnerableECDSAValidator {
    function validate(address expectedSigner, bytes32 digest, uint8 v, bytes32 r, bytes32 s)
        external
        pure
        returns (bool)
    {
        return ecrecover(digest, v, r, s) == expectedSigner;
    }
}
