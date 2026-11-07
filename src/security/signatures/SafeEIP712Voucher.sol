// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { EIP712 } from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

// TYPEHASH
//     ↓
// What kind of action is this?

// nonce
//     ↓
// Which authorization instance is this?

// deadline
//     ↓
// Until when is it valid?

// verifyingContract
//     ↓
// Which contract may use it?

// chainId
//     ↓
// Which chain may use it?

// name/version
//     ↓
// Which application/protocol version?

contract SafeEIP712Voucher is EIP712 {
    using ECDSA for bytes32;

    error SignatureExpired();
    error InvalidSignature();
    error InsufficientCredits();

    address public immutable signer;

    mapping(address => uint256) public nonces;

    mapping(address => uint256) public credits;

    bytes32 public constant CLAIM_TYPEHASH =
        keccak256("Claim(address recipient,uint256 amount,uint256 nonce,uint256 deadline)");

    bytes32 public constant WITHDRAW_TYPEHASH =
        keccak256("Withdraw(address recipient,uint256 amount,uint256 nonce,uint256 deadline)");

    constructor(address signer_) EIP712("SecurityVoucher", "1") {
        signer = signer_;
    }

    function claim(address recipient, uint256 amount, uint256 deadline, bytes calldata signature) external {
        require(block.timestamp <= deadline, SignatureExpired());

        uint256 nonce = nonces[recipient];

        bytes32 structHash = keccak256(abi.encode(CLAIM_TYPEHASH, recipient, amount, nonce, deadline));

        bytes32 digest = _hashTypedDataV4(structHash);

        address recovered = ECDSA.recover(digest, signature);

        require(recovered == signer, InvalidSignature());

        nonces[recipient] = nonce + 1;

        credits[recipient] += amount;
    }

    function withdraw(address recipient, uint256 amount, uint256 deadline, bytes calldata signature) external {
        require(block.timestamp <= deadline, SignatureExpired());

        uint256 nonce = nonces[recipient];

        bytes32 structHash = keccak256(abi.encode(WITHDRAW_TYPEHASH, recipient, amount, nonce, deadline));

        bytes32 digest = _hashTypedDataV4(structHash);

        address recovered = ECDSA.recover(digest, signature);

        require(recovered == signer, InvalidSignature());

        nonces[recipient] = nonce + 1;

        require(amount <= credits[recipient], InsufficientCredits());

        credits[recipient] -= amount;
    }

    function hashClaim(address recipient, uint256 amount, uint256 nonce, uint256 deadline)
        external
        view
        returns (bytes32)
    {
        bytes32 structHash = keccak256(abi.encode(CLAIM_TYPEHASH, recipient, amount, nonce, deadline));

        return _hashTypedDataV4(structHash);
    }

    function hashWithdraw(address recipient, uint256 amount, uint256 nonce, uint256 deadline)
        external
        view
        returns (bytes32)
    {
        bytes32 structHash = keccak256(abi.encode(WITHDRAW_TYPEHASH, recipient, amount, nonce, deadline));

        return _hashTypedDataV4(structHash);
    }
}
