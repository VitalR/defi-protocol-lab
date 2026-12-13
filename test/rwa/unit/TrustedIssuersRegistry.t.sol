// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "@forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

import { ITrustedIssuersRegistry } from "../../../src/rwa/interfaces/ITrustedIssuersRegistry.sol";
import { TrustedIssuersRegistry } from "../../../src/rwa/identity/TrustedIssuersRegistry.sol";
import { ClaimTopics } from "../../../src/rwa/libraries/ClaimTopics.sol";

contract TrustedIssuersRegistryTest is Test {
    TrustedIssuersRegistry internal registry;

    address internal owner;
    address internal providerA;
    address internal providerB;
    address internal alice;

    uint256 internal constant KYC = ClaimTopics.KYC_VERIFIED;
    uint256 internal constant ACC = ClaimTopics.ACCREDITED_INVESTOR;
    uint256 internal constant AML = ClaimTopics.AML_VERIFIED;

    function setUp() public {
        owner = makeAddr("owner");
        providerA = makeAddr("providerA");
        providerB = makeAddr("providerB");
        alice = makeAddr("alice");

        registry = new TrustedIssuersRegistry(owner);
    }

    /*//////////////////////////////////////////////////////////////
                            DEPLOYMENT
    //////////////////////////////////////////////////////////////*/

    function test_initial_state() public view {
        assertEq(registry.owner(), owner);
        assertEq(registry.trustedIssuerCount(), 0);
        assertEq(registry.getTrustedIssuers().length, 0);
        assertEq(registry.getTrustedIssuersForClaimTopic(KYC).length, 0);

        assertFalse(registry.isTrustedIssuer(providerA));
        assertFalse(registry.hasClaimTopic(providerA, KYC));
    }

    function test_revert_zero_initial_owner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));

        new TrustedIssuersRegistry(address(0));
    }

    function test_get_trusted_issuers() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC));
        registry.addTrustedIssuer(providerB, _topics(AML));

        vm.stopPrank();

        address[] memory issuers = registry.getTrustedIssuers();

        assertEq(issuers.length, 2);

        assertTrue(
            (issuers[0] == providerA && issuers[1] == providerB) || (issuers[0] == providerB && issuers[1] == providerA)
        );
    }

    function test_revert_get_unknown_issuer_claim_topics() public {
        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.IssuerNotFound.selector, providerA));

        registry.getTrustedIssuerClaimTopics(providerA);
    }

    /*//////////////////////////////////////////////////////////////
                                ADDITION
    //////////////////////////////////////////////////////////////*/

    function test_add_trusted_issuer() public {
        vm.prank(owner);
        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        assertTrue(registry.isTrustedIssuer(providerA));
        assertEq(registry.trustedIssuerCount(), 1);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, true);
        _assertRelationship(providerA, ACC, false);
    }

    function test_multiple_issuers_share_topic() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        registry.addTrustedIssuer(providerB, _topics(KYC));

        vm.stopPrank();

        assertEq(registry.getTrustedIssuersForClaimTopic(KYC).length, 2);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerB, KYC, true);
    }

    function test_revert_add_zero_address_issuer() public {
        vm.expectRevert(TrustedIssuersRegistry.InvalidIssuer.selector);

        vm.prank(owner);
        registry.addTrustedIssuer(address(0), _topics(KYC));
    }

    function test_revert_add_duplicate_issuer() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.IssuerAlreadyExists.selector, providerA));

        registry.addTrustedIssuer(providerA, _topics(AML));

        vm.stopPrank();

        assertEq(registry.trustedIssuerCount(), 1);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, false);
    }

    function test_revert_add_issuer_with_empty_topics() public {
        uint256[] memory topics = new uint256[](0);

        vm.expectRevert(TrustedIssuersRegistry.EmptyClaimTopics.selector);

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, topics);

        assertFalse(registry.isTrustedIssuer(providerA));
    }

    function test_revert_add_issuer_with_duplicate_topics() public {
        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.DuplicateClaimTopic.selector, KYC));

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, _topics(KYC, KYC));

        assertFalse(registry.isTrustedIssuer(providerA));
        assertEq(registry.trustedIssuerCount(), 0);
        assertEq(registry.getTrustedIssuers().length, 0);

        _assertRelationship(providerA, KYC, false);
    }

    /*//////////////////////////////////////////////////////////////
                                REMOVAL
    //////////////////////////////////////////////////////////////*/

    function test_remove_issuer_preserves_other_issuers() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        registry.addTrustedIssuer(providerB, _topics(KYC));

        registry.removeTrustedIssuer(providerA);

        vm.stopPrank();

        assertFalse(registry.isTrustedIssuer(providerA));
        assertTrue(registry.isTrustedIssuer(providerB));

        assertEq(registry.trustedIssuerCount(), 1);

        _assertRelationship(providerA, KYC, false);
        _assertRelationship(providerA, AML, false);
        _assertRelationship(providerB, KYC, true);
    }

    function test_removed_issuer_can_be_added_again() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        registry.removeTrustedIssuer(providerA);

        registry.addTrustedIssuer(providerA, _topics(ACC));

        vm.stopPrank();

        assertTrue(registry.isTrustedIssuer(providerA));

        _assertRelationship(providerA, KYC, false);
        _assertRelationship(providerA, AML, false);
        _assertRelationship(providerA, ACC, true);
    }

    function test_revert_remove_unknown_issuer() public {
        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.IssuerNotFound.selector, providerA));

        vm.prank(owner);
        registry.removeTrustedIssuer(providerA);
    }

    /*//////////////////////////////////////////////////////////////
                                 UPDATE
    //////////////////////////////////////////////////////////////*/

    function test_update_issuer_claim_topics() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        registry.updateIssuerClaimTopics(providerA, _topics(KYC, ACC));

        vm.stopPrank();

        assertTrue(registry.isTrustedIssuer(providerA));
        assertEq(registry.trustedIssuerCount(), 1);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, ACC, true);
        _assertRelationship(providerA, AML, false);
    }

    function test_revert_duplicate_topics_preserves_state() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.DuplicateClaimTopic.selector, ACC));

        registry.updateIssuerClaimTopics(providerA, _topics(ACC, ACC));

        vm.stopPrank();

        assertTrue(registry.isTrustedIssuer(providerA));
        assertEq(registry.trustedIssuerCount(), 1);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, true);
        _assertRelationship(providerA, ACC, false);
    }

    function test_revert_update_unknown_issuer() public {
        vm.expectRevert(abi.encodeWithSelector(TrustedIssuersRegistry.IssuerNotFound.selector, providerA));

        vm.prank(owner);
        registry.updateIssuerClaimTopics(providerA, _topics(KYC));
    }

    function test_revert_update_with_empty_topics() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));

        uint256[] memory topics = new uint256[](0);

        vm.expectRevert(TrustedIssuersRegistry.EmptyClaimTopics.selector);

        registry.updateIssuerClaimTopics(providerA, topics);

        vm.stopPrank();

        assertTrue(registry.isTrustedIssuer(providerA));

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, true);
    }

    function test_revert_update_exceeds_max_topics() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        uint256 length = registry.MAX_CLAIM_TOPICS() + 1;

        uint256[] memory topics = new uint256[](length);

        for (uint256 i; i < length; ++i) {
            topics[i] = i;
        }

        vm.expectRevert(TrustedIssuersRegistry.ClaimTopicLimitReached.selector);

        registry.updateIssuerClaimTopics(providerA, topics);

        vm.stopPrank();

        assertEq(registry.getTrustedIssuerClaimTopics(providerA).length, 1);

        _assertRelationship(providerA, KYC, true);
    }

    function test_update_with_identical_topics() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC, AML));
        registry.addTrustedIssuer(providerB, _topics(KYC));

        registry.updateIssuerClaimTopics(providerA, _topics(KYC, AML));

        vm.stopPrank();

        assertEq(registry.trustedIssuerCount(), 2);

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, true);
        _assertRelationship(providerB, KYC, true);

        assertEq(registry.getTrustedIssuersForClaimTopic(KYC).length, 2);
    }

    /*//////////////////////////////////////////////////////////////
                             ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_revert_add_issuer_unauthorized() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));

        vm.prank(alice);
        registry.addTrustedIssuer(providerA, _topics(KYC));
    }

    function test_revert_remove_issuer_unauthorized() public {
        vm.prank(owner);
        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));

        vm.prank(alice);
        registry.removeTrustedIssuer(providerA);

        _assertRelationship(providerA, KYC, true);
    }

    function test_revert_update_issuer_unauthorized() public {
        vm.prank(owner);
        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));

        vm.prank(alice);
        registry.updateIssuerClaimTopics(providerA, _topics(AML));

        _assertRelationship(providerA, KYC, true);
        _assertRelationship(providerA, AML, false);
    }

    function test_two_step_ownership_transfer() public {
        vm.prank(owner);
        registry.transferOwnership(alice);

        assertEq(registry.owner(), owner);
        assertEq(registry.pendingOwner(), alice);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));

        vm.prank(alice);
        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.prank(alice);
        registry.acceptOwnership();

        assertEq(registry.owner(), alice);
        assertEq(registry.pendingOwner(), address(0));

        vm.prank(alice);
        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));

        vm.prank(owner);
        registry.removeTrustedIssuer(providerA);

        _assertRelationship(providerA, KYC, true);
    }

    /*//////////////////////////////////////////////////////////////
                            BOUNDARY
    //////////////////////////////////////////////////////////////*/

    function test_max_trusted_issuers_and_capacity_reuse() public {
        uint256 maxIssuers = registry.MAX_TRUSTED_ISSUERS();

        vm.startPrank(owner);

        for (uint256 i; i < maxIssuers; ++i) {
            address issuer = address(uint160(0x1000 + i));

            registry.addTrustedIssuer(issuer, _topics(KYC));
        }

        assertEq(registry.trustedIssuerCount(), maxIssuers);

        assertEq(registry.getTrustedIssuersForClaimTopic(KYC).length, maxIssuers);

        vm.expectRevert(TrustedIssuersRegistry.TrustedIssuerLimitReached.selector);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        // Removing an issuer must free capacity.
        address removedIssuer = address(uint160(0x1000));

        registry.removeTrustedIssuer(removedIssuer);

        assertEq(registry.trustedIssuerCount(), maxIssuers - 1);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.stopPrank();

        assertEq(registry.trustedIssuerCount(), maxIssuers);

        assertFalse(registry.isTrustedIssuer(removedIssuer));
        assertTrue(registry.isTrustedIssuer(providerA));

        _assertRelationship(removedIssuer, KYC, false);
        _assertRelationship(providerA, KYC, true);
    }

    function test_max_claim_topics() public {
        uint256 maxTopics = registry.MAX_CLAIM_TOPICS();

        uint256[] memory topics = new uint256[](maxTopics);

        for (uint256 i; i < maxTopics; ++i) {
            topics[i] = i;
        }

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, topics);

        assertEq(registry.getTrustedIssuerClaimTopics(providerA).length, maxTopics);

        for (uint256 i; i < maxTopics; ++i) {
            _assertRelationship(providerA, i, true);
        }
    }

    function test_revert_exceed_max_claim_topics() public {
        uint256 length = registry.MAX_CLAIM_TOPICS() + 1;

        uint256[] memory topics = new uint256[](length);

        for (uint256 i; i < length; ++i) {
            topics[i] = i;
        }

        vm.expectRevert(TrustedIssuersRegistry.ClaimTopicLimitReached.selector);

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, topics);

        assertFalse(registry.isTrustedIssuer(providerA));
        assertEq(registry.trustedIssuerCount(), 0);
    }

    function test_zero_and_max_uint256_topics() public {
        uint256 maxTopic = type(uint256).max;

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, _topics(0, maxTopic));

        _assertRelationship(providerA, 0, true);
        _assertRelationship(providerA, maxTopic, true);
    }

    /*//////////////////////////////////////////////////////////////
                                EVENTS
    //////////////////////////////////////////////////////////////*/

    function test_emit_trusted_issuer_added() public {
        uint256[] memory topics = _topics(KYC, AML);

        vm.expectEmit(true, false, false, true, address(registry));

        emit ITrustedIssuersRegistry.TrustedIssuerAdded(providerA, topics);

        vm.prank(owner);
        registry.addTrustedIssuer(providerA, topics);
    }

    function test_emit_trusted_issuer_removed() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        vm.expectEmit(true, false, false, true, address(registry));

        emit ITrustedIssuersRegistry.TrustedIssuerRemoved(providerA);

        registry.removeTrustedIssuer(providerA);

        vm.stopPrank();
    }

    function test_emit_claim_topics_updated() public {
        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(KYC));

        uint256[] memory newTopics = _topics(KYC, ACC);

        vm.expectEmit(true, false, false, true, address(registry));

        emit ITrustedIssuersRegistry.ClaimTopicsUpdated(providerA, newTopics);

        registry.updateIssuerClaimTopics(providerA, newTopics);

        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                                  FUZZ
    //////////////////////////////////////////////////////////////*/

    function testFuzz_update_preserves_bidirectional_indexes(uint256 oldTopic, uint256 newTopic) public {
        vm.assume(oldTopic != newTopic);

        vm.startPrank(owner);

        registry.addTrustedIssuer(providerA, _topics(oldTopic));

        registry.addTrustedIssuer(providerB, _topics(oldTopic));

        registry.updateIssuerClaimTopics(providerA, _topics(newTopic));

        vm.stopPrank();

        _assertRelationship(providerA, oldTopic, false);
        _assertRelationship(providerA, newTopic, true);

        _assertRelationship(providerB, oldTopic, true);
        _assertRelationship(providerB, newTopic, false);
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _topics(uint256 topic) internal pure returns (uint256[] memory result) {
        result = new uint256[](1);
        result[0] = topic;
    }

    function _topics(uint256 topicA, uint256 topicB) internal pure returns (uint256[] memory result) {
        result = new uint256[](2);
        result[0] = topicA;
        result[1] = topicB;
    }

    function _assertRelationship(address issuer, uint256 topic, bool expected) internal view {
        assertEq(registry.hasClaimTopic(issuer, topic), expected, "Forward membership mismatch");

        if (registry.isTrustedIssuer(issuer)) {
            uint256[] memory topics = registry.getTrustedIssuerClaimTopics(issuer);

            uint256 topicMatches;

            for (uint256 i; i < topics.length; ++i) {
                if (topics[i] == topic) {
                    ++topicMatches;
                }
            }

            assertEq(topicMatches, expected ? 1 : 0, "Forward enumeration mismatch");
        }

        address[] memory issuers = registry.getTrustedIssuersForClaimTopic(topic);

        uint256 issuerMatches;

        for (uint256 i; i < issuers.length; ++i) {
            if (issuers[i] == issuer) {
                ++issuerMatches;
            }
        }

        assertEq(issuerMatches, expected ? 1 : 0, "Reverse enumeration mismatch");
    }
}
