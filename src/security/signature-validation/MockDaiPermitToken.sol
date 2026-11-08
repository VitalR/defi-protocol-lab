// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { EIP712 } from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import { IDaiPermit } from "src/security/signature-validation/IDaiPermit.sol";

contract MockDaiPermitToken is IDaiPermit, ERC20, EIP712 {
    bytes32 public constant PERMIT_TYPEHASH =
        keccak256("Permit(address holder,address spender,uint256 nonce,uint256 expiry,bool allowed)");

    mapping(address => uint256) public override nonces;

    constructor() ERC20("MockDaiPermitToken", "MockDai") EIP712("MockDaiPermitToken", "1") { }

    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function permit(
        address holder,
        address spender,
        uint256 nonce,
        uint256 expiry,
        bool allowed,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        require(holder != address(0), "Dai/invalid-address-0");

        require(expiry == 0 || block.timestamp <= expiry, "Dai/permit-expired");

        require(nonce == nonces[holder], "Dai/invalid-nonce");

        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, holder, spender, nonce, expiry, allowed));

        bytes32 digest = _hashTypedDataV4(structHash);

        address recovered = ECDSA.recover(digest, v, r, s);

        require(recovered == holder, "Dai/invalid-permit");

        nonces[holder] = nonce + 1;

        uint256 allowanceAmount = allowed ? type(uint256).max : 0;

        _approve(holder, spender, allowanceAmount);
    }
}
