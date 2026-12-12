// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

import { ClaimTopicsRegistry } from "../../../src/rwa/identity/ClaimTopicsRegistry.sol";
import { IClaimTopicsRegistry } from "../../../src/rwa/interfaces/IClaimTopicsRegistry.sol";
import { ClaimTopics } from "../../../src/rwa/libraries/ClaimTopics.sol";

contract ClaimTopicsRegistryTest is Test {
    ClaimTopicsRegistry internal registry;

    address internal owner;
    address internal alice;

    function setUp() public {
        owner = makeAddr("owner");
        alice = makeAddr("alice");

        registry = new ClaimTopicsRegistry(owner);
    }

    /*//////////////////////////////////////////////////////////////
                              DEPLOYMENT
    //////////////////////////////////////////////////////////////*/

    function test_initial_state() public view {
        assertEq(registry.owner(), owner);
        assertEq(registry.claimTopicCount(), 0);
        assertEq(registry.getClaimTopics().length, 0);
    }

    /*//////////////////////////////////////////////////////////////
                                ADDITION
    //////////////////////////////////////////////////////////////*/

    function test_add_claim_topic() public {
        vm.expectEmit(true, false, false, true, address(registry));

        emit IClaimTopicsRegistry.ClaimTopicAdded(ClaimTopics.KYC_VERIFIED);

        vm.prank(owner);
        registry.addClaimTopic(ClaimTopics.KYC_VERIFIED);

        assertTrue(registry.containsClaimTopic(ClaimTopics.KYC_VERIFIED));

        assertEq(registry.claimTopicCount(), 1);

        uint256[] memory topics = registry.getClaimTopics();

        assertEq(topics.length, 1);
        assertEq(topics[0], ClaimTopics.KYC_VERIFIED);
    }

    function test_revert_add_duplicate_topic() public {
        vm.startPrank(owner);

        registry.addClaimTopic(ClaimTopics.KYC_VERIFIED);

        vm.expectRevert(
            abi.encodeWithSelector(ClaimTopicsRegistry.ClaimTopicAlreadyExists.selector, ClaimTopics.KYC_VERIFIED)
        );

        registry.addClaimTopic(ClaimTopics.KYC_VERIFIED);

        vm.stopPrank();
    }

    function test_revert_add_topic_unauthorized() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));

        vm.prank(alice);
        registry.addClaimTopic(ClaimTopics.KYC_VERIFIED);
    }

    /*//////////////////////////////////////////////////////////////
                                REMOVAL
    //////////////////////////////////////////////////////////////*/

    function test_remove_middle_topic() public {
        vm.startPrank(owner);

        registry.addClaimTopic(1);
        registry.addClaimTopic(2);
        registry.addClaimTopic(3);

        registry.removeClaimTopic(2);

        vm.stopPrank();

        assertEq(registry.claimTopicCount(), 2);

        assertTrue(registry.containsClaimTopic(1));
        assertFalse(registry.containsClaimTopic(2));
        assertTrue(registry.containsClaimTopic(3));
    }

    function test_revert_remove_missing_topic() public {
        vm.expectRevert(
            abi.encodeWithSelector(ClaimTopicsRegistry.ClaimTopicNotFound.selector, ClaimTopics.KYC_VERIFIED)
        );

        vm.prank(owner);
        registry.removeClaimTopic(ClaimTopics.KYC_VERIFIED);
    }

    /*//////////////////////////////////////////////////////////////
                                 LIMITS
    //////////////////////////////////////////////////////////////*/

    function test_revert_exceed_max_claim_topics() public {
        uint256 maxTopics = registry.MAX_CLAIM_TOPICS();

        vm.startPrank(owner);

        for (uint256 i; i < maxTopics; ++i) {
            registry.addClaimTopic(i);
        }

        assertEq(registry.claimTopicCount(), maxTopics);

        vm.expectRevert(ClaimTopicsRegistry.ClaimTopicLimitReached.selector);

        registry.addClaimTopic(maxTopics);

        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                                  FUZZ
    //////////////////////////////////////////////////////////////*/

    function testFuzz_add_remove_claim_topic(uint256 topic) public {
        vm.startPrank(owner);

        registry.addClaimTopic(topic);

        assertTrue(registry.containsClaimTopic(topic));
        assertEq(registry.claimTopicCount(), 1);

        registry.removeClaimTopic(topic);

        assertFalse(registry.containsClaimTopic(topic));
        assertEq(registry.claimTopicCount(), 0);

        vm.stopPrank();
    }

    function testFuzz_remove_preserves_other_topics(uint256 topicA, uint256 topicB) public {
        vm.assume(topicA != topicB);

        vm.startPrank(owner);

        registry.addClaimTopic(topicA);
        registry.addClaimTopic(topicB);

        registry.removeClaimTopic(topicA);

        vm.stopPrank();

        assertFalse(registry.containsClaimTopic(topicA));
        assertTrue(registry.containsClaimTopic(topicB));
        assertEq(registry.claimTopicCount(), 1);

        uint256[] memory topics = registry.getClaimTopics();

        assertEq(topics.length, 1);
        assertEq(topics[0], topicB);
    }
}
