// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { VulnerableECDSAValidator } from "src/security/signature-validation/VulnerableECDSAValidator.sol";
import { UniversalSignatureValidator } from "src/security/signature-validation/UniversalSignatureValidator.sol";
import { VulnerablePermitVault } from "src/security/signature-validation/VulnerablePermitVault.sol";
import { SafePermitVault } from "src/security/signature-validation/SafePermitVault.sol";
import { MockERC1271Wallet } from "src/security/signature-validation/MockERC1271Wallet.sol";
import { MockPermitToken } from "src/security/signature-validation/MockPermitToken.sol";
import { MockDaiPermitToken } from "src/security/signature-validation/MockDaiPermitToken.sol";

contract SignatureValidationTest is Test {
    bytes32 constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 constant DAI_PERMIT_TYPEHASH =
        keccak256("Permit(address holder,address spender,uint256 nonce,uint256 expiry,bool allowed)");

    function setUp() public { }

    function _signPermit(
        MockPermitToken token,
        uint256 ownerPk,
        address owner,
        address spender,
        uint256 value,
        uint256 deadline
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(PERMIT_TYPEHASH, owner, spender, value, token.nonces(owner), deadline)
        );

        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));

        return vm.sign(ownerPk, digest);
    }

    function _signDaiPermit(
        bytes32 domainSeparator,
        uint256 holderPk,
        address holder,
        address spender,
        uint256 nonce,
        uint256 expiry,
        bool allowed
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(abi.encode(DAI_PERMIT_TYPEHASH, holder, spender, nonce, expiry, allowed));

        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));

        return vm.sign(holderPk, digest);
    }

    function test_rawEcrecoverCanAcceptInvalidZeroSigner() public {
        VulnerableECDSAValidator validator = new VulnerableECDSAValidator();

        bytes32 digest = keccak256("invalid");

        bool valid = validator.validate(address(0), digest, 0, bytes32(0), bytes32(0));

        assertTrue(valid);
    }

    function test_signatureCheckerSupportsEOA() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        UniversalSignatureValidator validator = new UniversalSignatureValidator();

        bytes32 digest = keccak256("authorization");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        bool valid = validator.validate(alice, digest, signature);

        assertTrue(valid);
    }

    function test_erc1271WalletValidatesOwnerSignature() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        MockERC1271Wallet wallet = new MockERC1271Wallet(alice);

        bytes32 digest = keccak256("authorization");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        bytes4 magicValue = wallet.isValidSignature(digest, signature);

        assertTrue(magicValue > bytes4(0));
    }

    function test_eoaOnlyValidatorCannotValidateERC1271Wallet() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        MockERC1271Wallet wallet = new MockERC1271Wallet(alice);

        VulnerableECDSAValidator validator = new VulnerableECDSAValidator();

        bytes32 digest = keccak256("authorization");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);

        // ECDSA recovery gives Alice,
        // NOT the wallet address.
        bool valid = validator.validate(address(wallet), digest, v, r, s);

        // Alice != ERC1271Wallet => false
        assertFalse(valid);
    }

    // validator.validate(wallet, digest, AliceSignature)
    //         ↓
    // SignatureChecker
    //         ↓
    // wallet has code
    //         ↓
    // wallet.isValidSignature(...)
    //         ↓
    // wallet recovers Alice
    //         ↓
    // Alice == wallet.owner()
    //         ↓
    // returns 0x1626ba7e
    //         ↓
    // SignatureChecker returns true
    function test_signatureCheckerSupportsERC1271Wallet() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        MockERC1271Wallet wallet = new MockERC1271Wallet(alice);

        UniversalSignatureValidator validator = new UniversalSignatureValidator();

        bytes32 digest = keccak256("authorization");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        bool valid = validator.validate(address(wallet), digest, signature);

        assertTrue(valid);
    }

    // That's an excellent ERC-1271 lesson. OZ explicitly notes that contract-signature validity may change over time.
    // before owner change → valid
    // after owner change  → invalid
    function test_erc1271ValidityCanChange() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        address bob = makeAddr("bob");

        MockERC1271Wallet wallet = new MockERC1271Wallet(alice);

        UniversalSignatureValidator validator = new UniversalSignatureValidator();

        bytes32 digest = keccak256("authorization");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);

        bytes memory signature = abi.encodePacked(r, s, v);

        assertTrue(validator.validate(address(wallet), digest, signature));

        vm.prank(alice);
        wallet.transferOwnership(bob);

        assertFalse(validator.validate(address(wallet), digest, signature));
    }

    // 1. Permit ≠ business intent
    //    It authorizes allowance only.

    // 2. Permit can be submitted by anyone.
    //    msg.sender isn't part of ERC-2612 authorization.

    // 3. Permit replay protection can create front-running griefing
    //    if your protocol requires permit() to succeed.

    // 4. Standard ERC-2612 should not be assumed to support
    //    smart-contract-wallet / ERC-1271 signers.
    function test_frontRunPermitBreaksNaiveDeposit() public {
        uint256 alicePk = 0xA11CE;

        address alice = vm.addr(alicePk);

        MockPermitToken token = new MockPermitToken();

        VulnerablePermitVault vault = new VulnerablePermitVault(address(token));

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 1 hours;

        token.mint(alice, amount);

        (uint8 v, bytes32 r, bytes32 s) = _signPermit(token, alicePk, alice, address(vault), amount, deadline);

        // Attacker front-runs ONLY the permit.
        token.permit(alice, address(vault), amount, deadline, v, r, s);

        assertEq(token.allowance(alice, address(vault)), amount);

        assertEq(token.nonces(alice), 1);

        // Alice's intended transaction now fails
        // because it insists permit must succeed again.
        vm.prank(alice);
        vm.expectRevert();

        vault.depositWithPermit(alice, amount, deadline, v, r, s);

        assertEq(token.balanceOf(alice), amount);

        assertEq(vault.balances(alice), 0);
    }

    function test_frontRunPermitDoesNotBreakSafeDeposit() public {
        uint256 alicePk = 0xA11CE;

        address alice = vm.addr(alicePk);

        MockPermitToken token = new MockPermitToken();

        SafePermitVault vault = new SafePermitVault(address(token));

        uint256 amount = 100 ether;

        uint256 deadline = block.timestamp + 1 hours;

        token.mint(alice, amount);

        (uint8 v, bytes32 r, bytes32 s) = _signPermit(token, alicePk, alice, address(vault), amount, deadline);

        // Front-run.
        token.permit(alice, address(vault), amount, deadline, v, r, s);

        assertEq(token.allowance(alice, address(vault)), amount);

        // Same permit will fail internally,
        // but SafePermitVault catches that.
        vm.prank(alice);
        vault.depositWithPermit(amount, deadline, v, r, s);

        assertEq(token.balanceOf(alice), 0);

        assertEq(token.balanceOf(address(vault)), amount);

        assertEq(vault.balances(alice), amount);
    }

    // IERC20Permit ABI != IDaiPermit ABI

    // allowed=true
    //     ↓
    // allowance == MAX

    // allowed=false
    //     ↓
    // allowance == 0
    function test_daiStylePermitSetsUnlimitedOrZeroAllowance() public {
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);

        MockDaiPermitToken token = new MockDaiPermitToken();

        address spender = address(0xBEEF);

        uint256 expiry = block.timestamp + 1 hours;

        // --- allowed = true -> MAX allowance ---

        uint256 nonce = token.nonces(alice);

        (uint8 v, bytes32 r, bytes32 s) =
            _signDaiPermit(token.DOMAIN_SEPARATOR(), alicePk, alice, spender, nonce, expiry, true);

        token.permit(alice, spender, nonce, expiry, true, v, r, s);

        assertEq(token.allowance(alice, spender), type(uint256).max);

        assertEq(token.nonces(alice), nonce + 1);

        // --- allowed = false -> allowance = 0 ---

        nonce = token.nonces(alice);

        (v, r, s) = _signDaiPermit(token.DOMAIN_SEPARATOR(), alicePk, alice, spender, nonce, expiry, false);

        token.permit(alice, spender, nonce, expiry, false, v, r, s);

        assertEq(token.allowance(alice, spender), 0);

        assertEq(token.nonces(alice), nonce + 1);
    }
}
