// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "@forge-std/Test.sol";

import { Identity } from "../../../src/rwa/identity/Identity.sol";
import { IClaimHolder } from "../../../src/rwa/interfaces/IClaimHolder.sol";
import { IClaimIssuer } from "../../../src/rwa/interfaces/IClaimIssuer.sol";
import { KeyPurposes } from "../../../src/rwa/libraries/KeyPurposes.sol";
import { ClaimTopics } from "../../../src/rwa/libraries/ClaimTopics.sol";
import { MockClaimIssuer } from "../mocks/MockClaimIssuer.sol";

contract IdentityClaimManagementTest is Test {
    Identity internal identity;

    MockClaimIssuer internal issuerA;
    MockClaimIssuer internal issuerB;

    address internal alice;
    address internal bob;
    address internal charlie;
    address internal unauthorized;

    uint256 internal constant KYC = ClaimTopics.KYC_VERIFIED;

    uint256 internal constant ACC = ClaimTopics.ACCREDITED_INVESTOR;

    uint256 internal constant SCHEME = 1;

    bytes internal constant SIGNATURE = hex"123456";
    bytes internal constant DATA = hex"abcdef";

    string internal constant URI = "ipfs://test-metadata";

    function setUp() public {
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        charlie = makeAddr("charlie");
        unauthorized = makeAddr("unauthorized");

        identity = new Identity(alice);

        issuerA = new MockClaimIssuer();
        issuerB = new MockClaimIssuer();

        vm.startPrank(alice);

        identity.addKey(identity.keyId(bob), KeyPurposes.CLAIM, KeyPurposes.ECDSA);

        identity.addKey(identity.keyId(charlie), KeyPurposes.ACTION, KeyPurposes.ECDSA);

        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                           INITIAL STATE
    //////////////////////////////////////////////////////////////*/

    function test_initial_state() public view {
        bytes32 claimId = identity.computeClaimId(address(issuerA), KYC);

        assertFalse(identity.containsClaim(claimId));
        assertEq(identity.getClaimIdsByTopic(KYC).length, 0);

        _assertEmptyClaim(claimId);
    }

    function test_compute_claim_id() public view {
        assertEq(identity.computeClaimId(address(issuerA), KYC), keccak256(abi.encode(address(issuerA), KYC)));
    }

    /*//////////////////////////////////////////////////////////////
                             ADD CLAIM
    //////////////////////////////////////////////////////////////*/

    function test_add_claim_by_management_key() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        _assertClaim(claimId, KYC, address(issuerA), SIGNATURE, DATA, URI);

        _assertTopicMembership(KYC, claimId, true);
    }

    function test_add_claim_by_claim_key() public {
        vm.prank(bob);

        bytes32 claimId = identity.addClaim(KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);

        assertTrue(identity.containsClaim(claimId));
    }

    function test_add_claim_calls_external_issuer() public {
        vm.expectCall(
            address(issuerA), abi.encodeCall(IClaimIssuer.isClaimValid, (address(identity), KYC, SIGNATURE, DATA))
        );

        _addClaim(address(issuerA), KYC);
    }

    function test_multiple_issuers_for_same_topic() public {
        bytes32 claimA = _addClaim(address(issuerA), KYC);
        bytes32 claimB = _addClaim(address(issuerB), KYC);

        assertNotEq(claimA, claimB);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 2);

        _assertTopicMembership(KYC, claimA, true);
        _assertTopicMembership(KYC, claimB, true);
    }

    function test_multiple_topics_for_same_issuer() public {
        bytes32 claimA = _addClaim(address(issuerA), KYC);
        bytes32 claimB = _addClaim(address(issuerA), ACC);

        assertNotEq(claimA, claimB);

        _assertTopicMembership(KYC, claimA, true);
        _assertTopicMembership(ACC, claimB, true);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 1);
        assertEq(identity.getClaimIdsByTopic(ACC).length, 1);
    }

    /*//////////////////////////////////////////////////////////////
                           CLAIM REPLACEMENT
    //////////////////////////////////////////////////////////////*/

    function test_update_claim_preserves_id_and_index() public {
        bytes32 originalId = _addClaim(address(issuerA), KYC);

        bytes memory newSignature = hex"112233";
        bytes memory newData = hex"445566";
        string memory newUri = "ipfs://updated-metadata";

        vm.prank(alice);

        bytes32 updatedId = identity.addClaim(KYC, SCHEME, address(issuerA), newSignature, newData, newUri);

        assertEq(updatedId, originalId);

        _assertClaim(updatedId, KYC, address(issuerA), newSignature, newData, newUri);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 1);
        _assertTopicMembership(KYC, updatedId, true);
    }

    function test_update_preserves_other_issuers() public {
        bytes32 claimA = _addClaim(address(issuerA), KYC);
        bytes32 claimB = _addClaim(address(issuerB), KYC);

        vm.prank(alice);

        identity.addClaim(KYC, SCHEME, address(issuerA), hex"aaaa", hex"bbbb", "updated");

        _assertTopicMembership(KYC, claimA, true);
        _assertTopicMembership(KYC, claimB, true);

        _assertClaim(claimB, KYC, address(issuerB), SIGNATURE, DATA, URI);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 2);
    }

    function test_revert_invalid_update_preserves_old_claim() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        issuerA.setMode(MockClaimIssuer.Mode.Invalid);

        vm.expectRevert(Identity.InvalidClaim.selector);
        vm.prank(alice);

        identity.addClaim(KYC, SCHEME, address(issuerA), hex"9999", hex"8888", "invalid-update");

        _assertClaim(claimId, KYC, address(issuerA), SIGNATURE, DATA, URI);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 1);
    }

    /*//////////////////////////////////////////////////////////////
                              REMOVAL
    //////////////////////////////////////////////////////////////*/

    function test_remove_claim_by_management_key() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        vm.prank(alice);
        assertTrue(identity.removeClaim(claimId));

        _assertEmptyClaim(claimId);

        assertFalse(identity.containsClaim(claimId));
        assertEq(identity.getClaimIdsByTopic(KYC).length, 0);
    }

    function test_remove_claim_by_claim_key() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        vm.prank(bob);
        assertTrue(identity.removeClaim(claimId));

        assertFalse(identity.containsClaim(claimId));
    }

    function test_remove_claim_preserves_other_claims() public {
        bytes32 claimA = _addClaim(address(issuerA), KYC);
        bytes32 claimB = _addClaim(address(issuerB), KYC);

        vm.prank(alice);
        identity.removeClaim(claimA);

        _assertTopicMembership(KYC, claimA, false);
        _assertTopicMembership(KYC, claimB, true);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 1);
        assertTrue(identity.containsClaim(claimB));
    }

    function test_removed_claim_can_be_added_again() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        vm.prank(alice);
        identity.removeClaim(claimId);

        bytes32 restoredId = _addClaim(address(issuerA), KYC);

        assertEq(restoredId, claimId);

        assertTrue(identity.containsClaim(restoredId));
        assertEq(identity.getClaimIdsByTopic(KYC).length, 1);
    }

    function test_revert_remove_unknown_claim() public {
        bytes32 claimId = identity.computeClaimId(address(issuerA), KYC);

        vm.expectRevert(abi.encodeWithSelector(Identity.ClaimNotFound.selector, claimId));

        vm.prank(alice);
        identity.removeClaim(claimId);
    }

    /*//////////////////////////////////////////////////////////////
                          INVALID CLAIM INPUTS
    //////////////////////////////////////////////////////////////*/

    function test_revert_zero_address_issuer() public {
        _expectInvalidIssuer(address(0));

        _addClaim(address(0), KYC);
    }

    function test_revert_eoa_issuer() public {
        _expectInvalidIssuer(unauthorized);

        _addClaim(unauthorized, KYC);
    }

    function test_revert_self_attestation() public {
        _expectInvalidIssuer(address(identity));

        _addClaim(address(identity), KYC);
    }

    function test_revert_unsupported_scheme() public {
        vm.expectRevert(abi.encodeWithSelector(Identity.UnsupportedClaimScheme.selector, uint256(2)));

        vm.prank(alice);

        identity.addClaim(KYC, 2, address(issuerA), SIGNATURE, DATA, URI);
    }

    /*//////////////////////////////////////////////////////////////
                           ISSUER VALIDATION
    //////////////////////////////////////////////////////////////*/

    function test_revert_invalid_claim() public {
        issuerA.setMode(MockClaimIssuer.Mode.Invalid);

        vm.expectRevert(Identity.InvalidClaim.selector);

        _addClaim(address(issuerA), KYC);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 0);

        bytes32 claimId = identity.computeClaimId(address(issuerA), KYC);

        assertFalse(identity.containsClaim(claimId));
    }

    function test_issuer_revert_does_not_mutate_storage() public {
        issuerA.setMode(MockClaimIssuer.Mode.Revert);

        vm.expectRevert(MockClaimIssuer.ValidationUnavailable.selector);

        _addClaim(address(issuerA), KYC);

        assertEq(identity.getClaimIdsByTopic(KYC).length, 0);

        bytes32 claimId = identity.computeClaimId(address(issuerA), KYC);

        assertFalse(identity.containsClaim(claimId));
    }

    function test_claim_remains_stored_after_invalidation() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        issuerA.setMode(MockClaimIssuer.Mode.Invalid);

        assertTrue(identity.containsClaim(claimId));

        assertFalse(issuerA.isClaimValid(address(identity), KYC, SIGNATURE, DATA));
    }

    function test_invalid_claim_can_still_be_removed() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        issuerA.setMode(MockClaimIssuer.Mode.Invalid);

        vm.prank(alice);
        assertTrue(identity.removeClaim(claimId));

        assertFalse(identity.containsClaim(claimId));
    }

    /*//////////////////////////////////////////////////////////////
                            ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_revert_unauthorized_add_claim() public {
        _expectUnauthorized(unauthorized);

        vm.prank(unauthorized);

        identity.addClaim(KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);
    }

    function test_revert_action_key_add_claim() public {
        _expectUnauthorized(charlie);

        vm.prank(charlie);

        identity.addClaim(KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);
    }

    function test_revert_unauthorized_remove_claim() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        _expectUnauthorized(unauthorized);

        vm.prank(unauthorized);
        identity.removeClaim(claimId);

        assertTrue(identity.containsClaim(claimId));
    }

    function test_revert_action_key_remove_claim() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        _expectUnauthorized(charlie);

        vm.prank(charlie);
        identity.removeClaim(claimId);

        assertTrue(identity.containsClaim(claimId));
    }

    function test_issuer_cannot_directly_remove_claim() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        _expectUnauthorized(address(issuerA));

        vm.prank(address(issuerA));
        identity.removeClaim(claimId);

        assertTrue(identity.containsClaim(claimId));
    }

    function test_removed_claim_key_loses_permissions() public {
        bytes32 bobKey = identity.keyId(bob);

        vm.prank(alice);
        identity.removeKey(bobKey, KeyPurposes.CLAIM);

        _expectUnauthorized(bob);

        vm.prank(bob);

        identity.addClaim(KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);
    }

    /*//////////////////////////////////////////////////////////////
                             KEY ROTATION
    //////////////////////////////////////////////////////////////*/

    function test_management_rotation_preserves_claims() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        bytes32 newManager = identity.keyId(bob);
        bytes32 oldManager = identity.keyId(alice);

        vm.prank(alice);

        identity.addKey(newManager, KeyPurposes.MANAGEMENT, KeyPurposes.ECDSA);

        vm.prank(bob);

        identity.removeKey(oldManager, KeyPurposes.MANAGEMENT);

        _assertClaim(claimId, KYC, address(issuerA), SIGNATURE, DATA, URI);

        assertTrue(identity.containsClaim(claimId));

        _expectUnauthorized(alice);

        vm.prank(alice);
        identity.removeClaim(claimId);

        vm.prank(bob);
        identity.removeClaim(claimId);

        assertFalse(identity.containsClaim(claimId));
    }

    /*//////////////////////////////////////////////////////////////
                              BOUNDARIES
    //////////////////////////////////////////////////////////////*/

    function test_zero_topic_supported() public {
        bytes32 claimId = _addClaim(address(issuerA), 0);

        assertTrue(identity.containsClaim(claimId));
        _assertTopicMembership(0, claimId, true);

        vm.prank(alice);
        identity.removeClaim(claimId);

        assertFalse(identity.containsClaim(claimId));
        assertEq(identity.getClaimIdsByTopic(0).length, 0);
    }

    function test_max_uint256_topic_supported() public {
        uint256 topic = type(uint256).max;

        bytes32 claimId = _addClaim(address(issuerA), topic);

        _assertTopicMembership(topic, claimId, true);

        vm.prank(alice);
        identity.removeClaim(claimId);

        _assertTopicMembership(topic, claimId, false);
    }

    /*//////////////////////////////////////////////////////////////
                                EVENTS
    //////////////////////////////////////////////////////////////*/

    function test_emit_claim_added() public {
        bytes32 claimId = identity.computeClaimId(address(issuerA), KYC);

        vm.expectEmit(true, true, true, true, address(identity));

        emit IClaimHolder.ClaimAdded(claimId, KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);

        _addClaim(address(issuerA), KYC);
    }

    function test_emit_claim_changed() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        vm.expectEmit(true, true, true, true, address(identity));

        emit IClaimHolder.ClaimChanged(claimId, KYC, SCHEME, address(issuerA), hex"aabb", hex"ccdd", "new-uri");

        vm.prank(alice);

        identity.addClaim(KYC, SCHEME, address(issuerA), hex"aabb", hex"ccdd", "new-uri");
    }

    function test_emit_claim_removed() public {
        bytes32 claimId = _addClaim(address(issuerA), KYC);

        vm.expectEmit(true, true, true, true, address(identity));

        emit IClaimHolder.ClaimRemoved(claimId, KYC, SCHEME, address(issuerA), SIGNATURE, DATA, URI);

        vm.prank(alice);
        identity.removeClaim(claimId);
    }

    /*//////////////////////////////////////////////////////////////
                                 FUZZ
    //////////////////////////////////////////////////////////////*/

    function testFuzz_claim_lifecycle(uint256 topic) public {
        bytes32 claimId = _addClaim(address(issuerA), topic);

        assertTrue(identity.containsClaim(claimId));

        _assertTopicMembership(topic, claimId, true);

        vm.prank(alice);
        identity.removeClaim(claimId);

        assertFalse(identity.containsClaim(claimId));

        _assertTopicMembership(topic, claimId, false);
        _assertEmptyClaim(claimId);
    }

    function testFuzz_update_preserves_claim_id(uint256 topic, bytes32 newData) public {
        bytes32 claimId = _addClaim(address(issuerA), topic);

        bytes memory encodedData = abi.encode(newData);

        vm.prank(alice);

        bytes32 updatedId = identity.addClaim(topic, SCHEME, address(issuerA), SIGNATURE, encodedData, URI);

        assertEq(updatedId, claimId);
        assertEq(identity.getClaimIdsByTopic(topic).length, 1);

        _assertClaim(updatedId, topic, address(issuerA), SIGNATURE, encodedData, URI);
    }

    /*//////////////////////////////////////////////////////////////
                               HELPERS
    //////////////////////////////////////////////////////////////*/

    function _addClaim(address issuer, uint256 topic) internal returns (bytes32) {
        vm.prank(alice);

        return identity.addClaim(topic, SCHEME, issuer, SIGNATURE, DATA, URI);
    }

    function _assertClaim(
        bytes32 claimId,
        uint256 expectedTopic,
        address expectedIssuer,
        bytes memory expectedSignature,
        bytes memory expectedData,
        string memory expectedUri
    ) internal view {
        (uint256 topic, uint256 scheme, address issuer, bytes memory signature, bytes memory data, string memory uri) =
            identity.getClaim(claimId);

        assertEq(topic, expectedTopic);
        assertEq(scheme, SCHEME);
        assertEq(issuer, expectedIssuer);
        assertEq(signature, expectedSignature);
        assertEq(data, expectedData);
        assertEq(uri, expectedUri);
    }

    function _assertEmptyClaim(bytes32 claimId) internal view {
        (uint256 topic, uint256 scheme, address issuer, bytes memory signature, bytes memory data, string memory uri) =
            identity.getClaim(claimId);

        assertEq(topic, 0);
        assertEq(scheme, 0);
        assertEq(issuer, address(0));
        assertEq(signature.length, 0);
        assertEq(data.length, 0);
        assertEq(bytes(uri).length, 0);
    }

    function _assertTopicMembership(uint256 topic, bytes32 claimId, bool expected) internal view {
        bytes32[] memory ids = identity.getClaimIdsByTopic(topic);

        uint256 matches;

        for (uint256 i; i < ids.length; ++i) {
            if (ids[i] == claimId) {
                ++matches;
            }
        }

        assertEq(matches, expected ? 1 : 0);
    }

    function _expectUnauthorized(address caller) internal {
        vm.expectRevert(abi.encodeWithSelector(Identity.UnauthorizedClaimKey.selector, caller));
    }

    function _expectInvalidIssuer(address issuer) internal {
        vm.expectRevert(abi.encodeWithSelector(Identity.InvalidClaimIssuer.selector, issuer));
    }
}
