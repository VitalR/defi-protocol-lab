// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract VulnerableVoucher {
    using ECDSA for bytes32;

    address public immutable signer;

    mapping(address => uint256) public credits;

    constructor(address signer_) {
        signer = signer_;
    }

    function claim(address recipient, uint256 amount, bytes calldata signature) external {
        bytes32 messageHash = keccak256(abi.encode(recipient, amount));

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        address recovered = ECDSA.recover(digest, signature);

        require(recovered == signer);

        credits[recipient] += amount;
    }
}
