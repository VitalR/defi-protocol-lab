// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract NonceProtectedVoucher {
    using ECDSA for bytes32;

    error AlreadyUsedDigest();
    error InvalidSignature();

    address public immutable signer;

    mapping(address => uint256) public nonces;

    mapping(bytes32 => bool) public usedDigests;

    mapping(address => uint256) public credits;

    constructor(address signer_) {
        signer = signer_;
    }

    function claimWithNonce(address recipient, uint256 amount, bytes calldata signature) external {
        uint256 nonce = nonces[recipient];

        bytes32 messageHash = keccak256(abi.encode(recipient, amount, nonce));

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        address recovered = ECDSA.recover(digest, signature);

        require(recovered == signer, InvalidSignature());

        // Consume authorization.
        nonces[recipient] = nonce + 1;

        credits[recipient] += amount;
    }

    function claimWithDigest(address recipient, uint256 amount, bytes calldata signature) external {
        bytes32 messageHash = keccak256(abi.encode(recipient, amount));

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        require(!usedDigests[digest], AlreadyUsedDigest());

        usedDigests[digest] = true;

        address recovered = ECDSA.recover(digest, signature);

        require(recovered == signer, InvalidSignature());

        credits[recipient] += amount;
    }
}
