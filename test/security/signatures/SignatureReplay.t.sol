// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import { VulnerableVoucher } from "src/security/signatures/VulnerableVoucher.sol";
import { NonceProtectedVoucher } from "src/security/signatures/NonceProtectedVoucher.sol";
import { SafeEIP712Voucher } from "src/security/signatures/SafeEIP712Voucher.sol";

// The complete mental model:

// WHAT?
//     ↓
// type hash / structured message

// WHO?
//     ↓
// signer + recipient/user

// HOW MUCH / WHAT PARAMETERS?
//     ↓
// signed fields

// WHICH INSTANCE?
//     ↓
// nonce / orderId / salt

// UNTIL WHEN?
//     ↓
// deadline

// WHICH APPLICATION?
//     ↓
// domain name/version

// WHICH CONTRACT?
//     ↓
// verifyingContract

// WHICH CHAIN?
//     ↓
// chainId

contract SignatureReplayTest is Test {
    VulnerableVoucher vulnerable;

    uint256 signerPk = 0xA11CE;
    address signer = vm.addr(signerPk);

    address attacker = address(0x1000);
    address alice = address(0x1001);
    address bob = address(0x1002);

    function setUp() public {
        vulnerable = new VulnerableVoucher(signer);
    }

    function _signClaim(address account, uint256 amount) internal returns (bytes memory) {
        bytes32 messageHash = keccak256(abi.encode(alice, amount));

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        return signature;
    }

    function test_signatureCanBeReplayedWithoutNonce() public {
        uint256 amount = 100 ether;

        bytes memory signature = _signClaim(alice, amount);

        vulnerable.claim(alice, amount, signature);

        assertEq(vulnerable.credits(alice), 100 ether);

        // Exactly the same signature.
        vulnerable.claim(alice, amount, signature);

        assertEq(vulnerable.credits(alice), 200 ether);
    }

    function _signClaimWithNonce(address account, uint256 amount, uint256 nonce) internal returns (bytes memory) {
        bytes32 messageHash = keccak256(abi.encode(alice, amount, nonce));

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(messageHash);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        return signature;
    }

    // nonce model
    // → sequence of authorizations

    function test_nonceBlocksSignatureReplay() public {
        NonceProtectedVoucher voucher = new NonceProtectedVoucher(signer);

        uint256 amount = 100 ether;
        uint256 nonce = 0;

        bytes memory signature = _signClaimWithNonce(alice, amount, nonce);

        voucher.claimWithNonce(alice, amount, signature);

        assertEq(voucher.credits(alice), 100 ether);

        vm.expectRevert(NonceProtectedVoucher.InvalidSignature.selector);

        voucher.claimWithNonce(alice, amount, signature);

        assertEq(voucher.credits(alice), 100 ether);

        // Nonce blocks replay:
        //
        // nonce initially = 0

        // first claim:
        // signature(nonce=0)
        //     ↓
        // success
        //     ↓
        // nonce = 1

        // second claim:
        // same signature(nonce=0)
        //     ↓
        // invalid signature / revert
    }

    // used digest/order id
    // → independent one-time authorizations

    function test_digestBlocksSignatureReplay() public {
        NonceProtectedVoucher voucher = new NonceProtectedVoucher(signer);

        uint256 amount = 100 ether;

        bytes memory signature = _signClaim(alice, amount);

        voucher.claimWithDigest(alice, amount, signature);

        assertEq(voucher.credits(alice), 100 ether);

        vm.expectRevert(NonceProtectedVoucher.AlreadyUsedDigest.selector);

        voucher.claimWithDigest(alice, amount, signature);

        assertEq(voucher.credits(alice), 100 ether);
    }

    function test_eip712SignatureWorksInIntendedContract() public {
        SafeEIP712Voucher voucherA = new SafeEIP712Voucher(signer);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 15 minutes;

        bytes32 digest = voucherA.hashClaim(alice, amount, 0, deadline);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        voucherA.claim(alice, amount, deadline, signature);

        assertEq(voucherA.nonces(alice), 1);

        assertEq(voucherA.credits(alice), 100 ether);
    }

    // Signature is contract-bound

    // domain A:
    // verifyingContract = voucherA
    // domain B:
    // verifyingContract = voucherB

    // domainSeparatorA
    // !=
    // domainSeparatorB
    function test_eip712SignatureFailsOnAnotherContract() public {
        SafeEIP712Voucher voucherA = new SafeEIP712Voucher(signer);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 15 minutes;

        bytes32 digest = voucherA.hashClaim(alice, amount, 0, deadline);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        voucherA.claim(alice, amount, deadline, signature);

        assertEq(voucherA.nonces(alice), 1);

        assertEq(voucherA.credits(alice), 100 ether);

        SafeEIP712Voucher voucherB = new SafeEIP712Voucher(signer);

        assertEq(voucherB.nonces(alice), 0);

        assertEq(voucherB.credits(alice), 0 ether);

        vm.expectRevert(SafeEIP712Voucher.InvalidSignature.selector);

        voucherB.claim(alice, amount, deadline, signature);

        assertEq(voucherB.nonces(alice), 0);

        assertEq(voucherB.credits(alice), 0 ether);
    }

    // nonce
    //     → how many times?

    // deadline
    //     → until when?
    function test_expiredSignatureIsRejected() public {
        SafeEIP712Voucher voucherA = new SafeEIP712Voucher(signer);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 15 minutes;

        bytes32 digest = voucherA.hashClaim(alice, amount, 0, deadline);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        vm.warp(deadline + 1 minutes);

        vm.expectRevert(SafeEIP712Voucher.SignatureExpired.selector);

        voucherA.claim(alice, amount, deadline, signature);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);
    }

    // Another replay dimension: action separation
    function test_differentActionTypeProducesDifferentDigest() public {
        SafeEIP712Voucher voucherA = new SafeEIP712Voucher(signer);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 15 minutes;

        bytes32 digestWithdraw = voucherA.hashWithdraw(alice, amount, 0, deadline);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digestWithdraw);

        bytes memory signatureWithdraw = abi.encodePacked(r, s, v);

        vm.expectRevert(SafeEIP712Voucher.InvalidSignature.selector);

        voucherA.claim(alice, amount, deadline, signatureWithdraw);

        assertEq(voucherA.nonces(alice), 0);

        assertEq(voucherA.credits(alice), 0 ether);

        bytes32 digestClaim = voucherA.hashClaim(alice, amount, 0, deadline);

        (v, r, s) = vm.sign(signerPk, digestClaim);

        bytes memory signatureClaim = abi.encodePacked(r, s, v);

        voucherA.claim(alice, amount, deadline, signatureClaim);

        assertEq(voucherA.nonces(alice), 1);

        assertEq(voucherA.credits(alice), 100 ether);

        digestWithdraw = voucherA.hashWithdraw(alice, amount, 1, deadline);

        (v, r, s) = vm.sign(signerPk, digestWithdraw);

        signatureWithdraw = abi.encodePacked(r, s, v);

        voucherA.withdraw(alice, amount, deadline, signatureWithdraw);

        assertEq(voucherA.nonces(alice), 2);

        assertEq(voucherA.credits(alice), 0 ether);
    }
}

