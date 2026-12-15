// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "@forge-std/Test.sol";

import { Identity } from "../../../src/rwa/identity/Identity.sol";
import { KeyManager } from "../../../src/rwa/identity/KeyManager.sol";
import { IKeyManager } from "../../../src/rwa/interfaces/IKeyManager.sol";
import { KeyPurposes } from "../../../src/rwa/libraries/KeyPurposes.sol";

contract IdentityKeyManagementTest is Test {
    Identity internal identity;

    address internal alice;
    address internal bob;
    address internal charlie;

    bytes32 internal aliceKey;
    bytes32 internal bobKey;
    bytes32 internal charlieKey;

    uint256 internal constant MANAGEMENT = KeyPurposes.MANAGEMENT;

    uint256 internal constant ACTION = KeyPurposes.ACTION;

    uint256 internal constant CLAIM = KeyPurposes.CLAIM;

    uint256 internal constant ECDSA = KeyPurposes.ECDSA;

    function setUp() public {
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        charlie = makeAddr("charlie");

        identity = new Identity(alice);

        aliceKey = identity.keyId(alice);
        bobKey = identity.keyId(bob);
        charlieKey = identity.keyId(charlie);
    }

    /*//////////////////////////////////////////////////////////////
                              DEPLOYMENT
    //////////////////////////////////////////////////////////////*/

    function test_initial_management_key() public view {
        (uint256[] memory purposes, uint256 keyType, bytes32 storedKey) = identity.getKey(aliceKey);

        assertEq(purposes.length, 1);
        assertEq(purposes[0], MANAGEMENT);
        assertEq(keyType, ECDSA);
        assertEq(storedKey, aliceKey);

        assertTrue(identity.keyHasPurpose(aliceKey, MANAGEMENT));

        bytes32[] memory keys = identity.getKeysByPurpose(MANAGEMENT);

        assertEq(keys.length, 1);
        assertEq(keys[0], aliceKey);
    }

    function test_revert_zero_initial_management_key() public {
        vm.expectRevert(KeyManager.InvalidInitialManagementKey.selector);

        new Identity(address(0));
    }

    function test_deployment_emits_management_key_added() public {
        vm.expectEmit(true, true, true, true);

        emit IKeyManager.KeyAdded(aliceKey, MANAGEMENT, ECDSA);

        new Identity(alice);
    }

    /*//////////////////////////////////////////////////////////////
                             KEY IDENTIFIERS
    //////////////////////////////////////////////////////////////*/

    function test_key_id_uses_abi_encode() public view {
        assertEq(identity.keyId(alice), keccak256(abi.encode(alice)));
    }

    function testFuzz_key_id_matches_address_hash(address account) public view {
        assertEq(identity.keyId(account), keccak256(abi.encode(account)));
    }

    /*//////////////////////////////////////////////////////////////
                              ADD KEY
    //////////////////////////////////////////////////////////////*/

    function test_add_action_key() public {
        _add(bobKey, ACTION);

        _assertExplicitPurpose(bobKey, ACTION, true);

        assertTrue(identity.keyHasPurpose(bobKey, ACTION));
        assertFalse(identity.keyHasPurpose(bobKey, MANAGEMENT));
        assertFalse(identity.keyHasPurpose(bobKey, CLAIM));
    }

    function test_add_claim_key() public {
        _add(bobKey, CLAIM);

        _assertExplicitPurpose(bobKey, CLAIM, true);

        assertTrue(identity.keyHasPurpose(bobKey, CLAIM));
        assertFalse(identity.keyHasPurpose(bobKey, ACTION));
        assertFalse(identity.keyHasPurpose(bobKey, MANAGEMENT));
    }

    function test_add_management_key() public {
        _add(bobKey, MANAGEMENT);

        _assertExplicitPurpose(bobKey, MANAGEMENT, true);

        assertEq(identity.getKeysByPurpose(MANAGEMENT).length, 2);
    }

    function test_key_supports_multiple_purposes() public {
        _add(bobKey, ACTION);
        _add(bobKey, CLAIM);

        uint256[] memory purposes = identity.getKeyPurposes(bobKey);

        assertEq(purposes.length, 2);

        _assertExplicitPurpose(bobKey, ACTION, true);
        _assertExplicitPurpose(bobKey, CLAIM, true);
        _assertExplicitPurpose(bobKey, MANAGEMENT, false);
    }

    function test_multiple_keys_share_purpose() public {
        _add(bobKey, CLAIM);
        _add(charlieKey, CLAIM);

        assertEq(identity.getKeysByPurpose(CLAIM).length, 2);

        _assertExplicitPurpose(bobKey, CLAIM, true);
        _assertExplicitPurpose(charlieKey, CLAIM, true);
    }

    function test_emit_key_added() public {
        vm.expectEmit(true, true, true, true, address(identity));

        emit IKeyManager.KeyAdded(bobKey, ACTION, ECDSA);

        _add(bobKey, ACTION);
    }

    /*//////////////////////////////////////////////////////////////
                          ADD KEY NEGATIVE PATHS
    //////////////////////////////////////////////////////////////*/

    function test_revert_add_zero_key() public {
        vm.expectRevert(KeyManager.InvalidKey.selector);

        vm.prank(alice);
        identity.addKey(bytes32(0), ACTION, ECDSA);
    }

    function test_revert_add_invalid_purpose() public {
        vm.expectRevert(abi.encodeWithSelector(KeyManager.InvalidPurpose.selector, uint256(0)));

        vm.prank(alice);
        identity.addKey(bobKey, 0, ECDSA);
    }

    function test_revert_unsupported_key_type() public {
        vm.expectRevert(abi.encodeWithSelector(KeyManager.UnsupportedKeyType.selector, uint256(2)));

        vm.prank(alice);
        identity.addKey(bobKey, ACTION, 2);
    }

    function test_revert_key_type_mismatch() public {
        _add(bobKey, ACTION);

        vm.expectRevert(abi.encodeWithSelector(KeyManager.KeyTypeMismatch.selector, bobKey));

        vm.prank(alice);
        identity.addKey(bobKey, CLAIM, 2);

        _assertExplicitPurpose(bobKey, ACTION, true);
        _assertExplicitPurpose(bobKey, CLAIM, false);
    }

    function test_revert_duplicate_purpose() public {
        _add(bobKey, CLAIM);

        vm.expectRevert(abi.encodeWithSelector(KeyManager.KeyPurposeAlreadyExists.selector, bobKey, CLAIM));

        vm.prank(alice);
        identity.addKey(bobKey, CLAIM, ECDSA);

        assertEq(identity.getKeyPurposes(bobKey).length, 1);
    }

    /*//////////////////////////////////////////////////////////////
                            REMOVE KEY
    //////////////////////////////////////////////////////////////*/

    function test_remove_key_purpose() public {
        _add(bobKey, ACTION);
        _add(bobKey, CLAIM);

        _remove(bobKey, ACTION);

        _assertExplicitPurpose(bobKey, ACTION, false);
        _assertExplicitPurpose(bobKey, CLAIM, true);

        assertTrue(identity.keyHasPurpose(bobKey, CLAIM));
        assertFalse(identity.keyHasPurpose(bobKey, ACTION));
    }

    function test_remove_final_purpose_clears_metadata() public {
        _add(bobKey, ACTION);

        _remove(bobKey, ACTION);

        (uint256[] memory purposes, uint256 keyType, bytes32 storedKey) = identity.getKey(bobKey);

        assertEq(purposes.length, 0);
        assertEq(keyType, 0);
        assertEq(storedKey, bytes32(0));

        _assertExplicitPurpose(bobKey, ACTION, false);
    }

    function test_removed_key_can_be_added_again() public {
        _add(bobKey, ACTION);
        _remove(bobKey, ACTION);

        _add(bobKey, CLAIM);

        _assertExplicitPurpose(bobKey, CLAIM, true);
        _assertExplicitPurpose(bobKey, ACTION, false);

        assertEq(identity.getKeyPurposes(bobKey).length, 1);
    }

    function test_removal_preserves_other_keys() public {
        _add(bobKey, CLAIM);
        _add(charlieKey, CLAIM);

        _remove(bobKey, CLAIM);

        _assertExplicitPurpose(bobKey, CLAIM, false);
        _assertExplicitPurpose(charlieKey, CLAIM, true);

        assertEq(identity.getKeysByPurpose(CLAIM).length, 1);
    }

    function test_emit_key_removed() public {
        _add(bobKey, ACTION);

        vm.expectEmit(true, true, true, true, address(identity));

        emit IKeyManager.KeyRemoved(bobKey, ACTION, ECDSA);

        _remove(bobKey, ACTION);
    }

    /*//////////////////////////////////////////////////////////////
                         REMOVE KEY NEGATIVE PATHS
    //////////////////////////////////////////////////////////////*/

    function test_revert_remove_unknown_key() public {
        vm.expectRevert(abi.encodeWithSelector(KeyManager.KeyPurposeNotFound.selector, bobKey, ACTION));

        vm.prank(alice);
        identity.removeKey(bobKey, ACTION);
    }

    function test_revert_remove_unassigned_purpose() public {
        _add(bobKey, ACTION);

        vm.expectRevert(abi.encodeWithSelector(KeyManager.KeyPurposeNotFound.selector, bobKey, CLAIM));

        vm.prank(alice);
        identity.removeKey(bobKey, CLAIM);
    }

    function test_revert_remove_last_management_key() public {
        vm.expectRevert(KeyManager.LastManagementKey.selector);

        vm.prank(alice);
        identity.removeKey(aliceKey, MANAGEMENT);

        assertTrue(identity.keyHasPurpose(aliceKey, MANAGEMENT));
    }

    /*//////////////////////////////////////////////////////////////
                       AUTHORIZATION HIERARCHY
    //////////////////////////////////////////////////////////////*/

    function test_management_key_inherits_supported_purposes() public view {
        assertTrue(identity.keyHasPurpose(aliceKey, MANAGEMENT));

        assertTrue(identity.keyHasPurpose(aliceKey, ACTION));

        assertTrue(identity.keyHasPurpose(aliceKey, CLAIM));
    }

    function test_inherited_purposes_are_not_enumerated() public view {
        _assertExplicitPurpose(aliceKey, MANAGEMENT, true);
        _assertExplicitPurpose(aliceKey, ACTION, false);
        _assertExplicitPurpose(aliceKey, CLAIM, false);

        assertEq(identity.getKeysByPurpose(ACTION).length, 0);

        assertEq(identity.getKeysByPurpose(CLAIM).length, 0);
    }

    function test_invalid_purpose_returns_false() public view {
        assertFalse(identity.keyHasPurpose(aliceKey, 0));
        assertFalse(identity.keyHasPurpose(aliceKey, 4));

        assertFalse(identity.keyHasPurpose(aliceKey, type(uint256).max));
    }

    function test_unknown_key_has_no_permissions() public view {
        assertFalse(identity.keyHasPurpose(bobKey, MANAGEMENT));
        assertFalse(identity.keyHasPurpose(bobKey, ACTION));
        assertFalse(identity.keyHasPurpose(bobKey, CLAIM));
    }

    function test_removing_management_preserves_explicit_action() public {
        _add(bobKey, MANAGEMENT);
        _add(bobKey, ACTION);

        _remove(bobKey, MANAGEMENT);

        assertFalse(identity.keyHasPurpose(bobKey, MANAGEMENT));

        assertTrue(identity.keyHasPurpose(bobKey, ACTION));

        assertFalse(identity.keyHasPurpose(bobKey, CLAIM));
    }

    /*//////////////////////////////////////////////////////////////
                             ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_revert_unauthorized_add_key() public {
        _expectUnauthorized(bob);

        vm.prank(bob);
        identity.addKey(bobKey, MANAGEMENT, ECDSA);
    }

    function test_revert_unauthorized_remove_key() public {
        _expectUnauthorized(bob);

        vm.prank(bob);
        identity.removeKey(aliceKey, MANAGEMENT);
    }

    function test_action_key_cannot_manage_keys() public {
        _add(bobKey, ACTION);

        _expectUnauthorized(bob);

        vm.prank(bob);
        identity.addKey(charlieKey, MANAGEMENT, ECDSA);
    }

    function test_claim_key_cannot_manage_keys() public {
        _add(bobKey, CLAIM);

        _expectUnauthorized(bob);

        vm.prank(bob);
        identity.addKey(bobKey, MANAGEMENT, ECDSA);
    }

    function test_claim_key_cannot_remove_management_key() public {
        _add(bobKey, CLAIM);

        _expectUnauthorized(bob);

        vm.prank(bob);
        identity.removeKey(aliceKey, MANAGEMENT);
    }

    function test_multiple_management_keys_can_manage_identity() public {
        _add(bobKey, MANAGEMENT);

        vm.prank(bob);
        identity.addKey(charlieKey, CLAIM, ECDSA);

        assertTrue(identity.keyHasPurpose(charlieKey, CLAIM));
    }

    /*//////////////////////////////////////////////////////////////
                              KEY ROTATION
    //////////////////////////////////////////////////////////////*/

    function test_management_key_rotation() public {
        _add(bobKey, MANAGEMENT);

        vm.prank(bob);
        assertTrue(identity.removeKey(aliceKey, MANAGEMENT));

        assertFalse(identity.keyHasPurpose(aliceKey, MANAGEMENT));

        assertTrue(identity.keyHasPurpose(bobKey, MANAGEMENT));

        assertEq(identity.getKeysByPurpose(MANAGEMENT).length, 1);

        _expectUnauthorized(alice);

        vm.prank(alice);
        identity.addKey(charlieKey, CLAIM, ECDSA);

        vm.prank(bob);
        identity.addKey(charlieKey, CLAIM, ECDSA);

        assertTrue(identity.keyHasPurpose(charlieKey, CLAIM));
    }

    /*//////////////////////////////////////////////////////////////
                                 GETTERS
    //////////////////////////////////////////////////////////////*/

    function test_get_unknown_key() public view {
        (uint256[] memory purposes, uint256 keyType, bytes32 storedKey) = identity.getKey(bobKey);

        assertEq(purposes.length, 0);
        assertEq(keyType, 0);
        assertEq(storedKey, bytes32(0));

        assertEq(identity.getKeyPurposes(bobKey).length, 0);
    }

    function test_get_keys_for_unknown_purpose() public view {
        assertEq(identity.getKeysByPurpose(100).length, 0);
    }

    /*//////////////////////////////////////////////////////////////
                                  FUZZ
    //////////////////////////////////////////////////////////////*/

    function testFuzz_key_lifecycle(bytes32 key, uint256 purpose) public {
        vm.assume(key != bytes32(0));
        vm.assume(key != aliceKey);

        purpose = bound(purpose, MANAGEMENT, CLAIM);

        _add(key, purpose);

        _assertExplicitPurpose(key, purpose, true);

        assertTrue(identity.keyHasPurpose(key, purpose));

        _remove(key, purpose);

        _assertExplicitPurpose(key, purpose, false);

        assertFalse(identity.keyHasPurpose(key, purpose));
    }

    function testFuzz_multiple_key_purposes(bytes32 key) public {
        vm.assume(key != bytes32(0));
        vm.assume(key != aliceKey);

        _add(key, MANAGEMENT);
        _add(key, ACTION);
        _add(key, CLAIM);

        assertEq(identity.getKeyPurposes(key).length, 3);

        _remove(key, MANAGEMENT);

        assertFalse(identity.keyHasPurpose(key, MANAGEMENT));
        assertTrue(identity.keyHasPurpose(key, ACTION));
        assertTrue(identity.keyHasPurpose(key, CLAIM));

        _remove(key, ACTION);
        _remove(key, CLAIM);

        assertEq(identity.getKeyPurposes(key).length, 0);
    }

    function testFuzz_unsupported_purpose(uint256 purpose) public {
        vm.assume(purpose == 0 || purpose > CLAIM);

        vm.expectRevert(abi.encodeWithSelector(KeyManager.InvalidPurpose.selector, purpose));

        vm.prank(alice);
        identity.addKey(bobKey, purpose, ECDSA);
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _add(bytes32 key, uint256 purpose) internal {
        vm.prank(alice);

        assertTrue(identity.addKey(key, purpose, ECDSA));
    }

    function _remove(bytes32 key, uint256 purpose) internal {
        vm.prank(alice);

        assertTrue(identity.removeKey(key, purpose));
    }

    function _expectUnauthorized(address caller) internal {
        vm.expectRevert(abi.encodeWithSelector(KeyManager.UnauthorizedManagementKey.selector, caller));
    }

    function _assertExplicitPurpose(bytes32 key, uint256 purpose, bool expected) internal view {
        uint256[] memory purposes = identity.getKeyPurposes(key);

        uint256 forwardMatches;

        for (uint256 i; i < purposes.length; ++i) {
            if (purposes[i] == purpose) {
                ++forwardMatches;
            }
        }

        assertEq(forwardMatches, expected ? 1 : 0, "Forward index mismatch");

        bytes32[] memory keys = identity.getKeysByPurpose(purpose);

        uint256 reverseMatches;

        for (uint256 i; i < keys.length; ++i) {
            if (keys[i] == key) {
                ++reverseMatches;
            }
        }

        assertEq(reverseMatches, expected ? 1 : 0, "Reverse index mismatch");
    }
}
