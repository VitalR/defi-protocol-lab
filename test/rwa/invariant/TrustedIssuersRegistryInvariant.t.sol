// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { StdInvariant } from "@forge-std/StdInvariant.sol";

import { TrustedIssuersRegistry } from "../../../src/rwa/identity/TrustedIssuersRegistry.sol";

contract TrustedIssuersRegistryHandler is Test {
    TrustedIssuersRegistry public immutable registry;

    uint256 public constant ISSUER_UNIVERSE = 8;
    uint256 public constant TOPIC_UNIVERSE = 5;

    mapping(address => bool) public ghostTrusted;

    mapping(address => mapping(uint256 => bool)) public ghostAuthorization;

    uint256 public callsAdd;
    uint256 public callsRemove;
    uint256 public callsUpdate;

    constructor(TrustedIssuersRegistry registry_) {
        registry = registry_;
    }

    /*//////////////////////////////////////////////////////////////
                            HANDLER ACTIONS
    //////////////////////////////////////////////////////////////*/

    function addIssuer(uint256 issuerSeed, uint256 topicMask) external {
        address issuer = issuerAt(issuerSeed % ISSUER_UNIVERSE);

        if (ghostTrusted[issuer]) return;

        uint256[] memory topics = _buildTopics(topicMask);

        registry.addTrustedIssuer(issuer, topics);

        ghostTrusted[issuer] = true;

        _replaceGhostTopics(issuer, topics);

        ++callsAdd;
    }

    function removeIssuer(uint256 issuerSeed) external {
        address issuer = issuerAt(issuerSeed % ISSUER_UNIVERSE);

        if (!ghostTrusted[issuer]) return;

        registry.removeTrustedIssuer(issuer);

        ghostTrusted[issuer] = false;

        for (uint256 i; i < TOPIC_UNIVERSE; ++i) {
            ghostAuthorization[issuer][i] = false;
        }

        ++callsRemove;
    }

    function updateIssuer(uint256 issuerSeed, uint256 topicMask) external {
        address issuer = issuerAt(issuerSeed % ISSUER_UNIVERSE);

        if (!ghostTrusted[issuer]) return;

        uint256[] memory topics = _buildTopics(topicMask);

        registry.updateIssuerClaimTopics(issuer, topics);

        _replaceGhostTopics(issuer, topics);

        ++callsUpdate;
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function issuerAt(uint256 index) public pure returns (address) {
        return address(uint160(0x1000 + index));
    }

    function _replaceGhostTopics(address issuer, uint256[] memory topics) internal {
        for (uint256 i; i < TOPIC_UNIVERSE; ++i) {
            ghostAuthorization[issuer][i] = false;
        }

        for (uint256 i; i < topics.length; ++i) {
            ghostAuthorization[issuer][topics[i]] = true;
        }
    }

    function _buildTopics(uint256 mask) internal pure returns (uint256[] memory topics) {
        mask = (mask % ((1 << TOPIC_UNIVERSE) - 1)) + 1;

        uint256 count;

        for (uint256 i; i < TOPIC_UNIVERSE; ++i) {
            if ((mask & (1 << i)) != 0) {
                ++count;
            }
        }

        topics = new uint256[](count);

        uint256 index;

        for (uint256 i; i < TOPIC_UNIVERSE; ++i) {
            if ((mask & (1 << i)) != 0) {
                topics[index++] = i;
            }
        }
    }
}

contract TrustedIssuersRegistryInvariantTest is StdInvariant, Test {
    TrustedIssuersRegistry internal registry;

    TrustedIssuersRegistryHandler internal handler;

    function setUp() public {
        registry = new TrustedIssuersRegistry(address(this));

        handler = new TrustedIssuersRegistryHandler(registry);

        registry.transferOwnership(address(handler));

        // The handler must accept ownership itself.
        vm.prank(address(handler));
        registry.acceptOwnership();

        bytes4[] memory selectors = new bytes4[](3);

        selectors[0] = TrustedIssuersRegistryHandler.addIssuer.selector;

        selectors[1] = TrustedIssuersRegistryHandler.removeIssuer.selector;

        selectors[2] = TrustedIssuersRegistryHandler.updateIssuer.selector;

        targetContract(address(handler));

        targetSelector(FuzzSelector({ addr: address(handler), selectors: selectors }));
    }

    function invariant_global_issuer_set_matches_ghost() public view {
        address[] memory issuers = registry.getTrustedIssuers();

        uint256 expectedCount;

        for (uint256 i; i < handler.ISSUER_UNIVERSE(); ++i) {
            address issuer = handler.issuerAt(i);

            bool expected = handler.ghostTrusted(issuer);

            assertEq(registry.isTrustedIssuer(issuer), expected);

            uint256 matches;

            for (uint256 j; j < issuers.length; ++j) {
                if (issuers[j] == issuer) {
                    ++matches;
                }
            }

            assertEq(matches, expected ? 1 : 0);

            if (expected) {
                ++expectedCount;
            }
        }

        assertEq(issuers.length, expectedCount);

        assertEq(registry.trustedIssuerCount(), expectedCount);

        assertLe(issuers.length, registry.MAX_TRUSTED_ISSUERS());
    }

    function invariant_forward_indexes_match_ghost() public view {
        for (uint256 i; i < handler.ISSUER_UNIVERSE(); ++i) {
            address issuer = handler.issuerAt(i);

            bool trusted = handler.ghostTrusted(issuer);

            uint256[] memory topics;

            if (trusted) {
                topics = registry.getTrustedIssuerClaimTopics(issuer);

                assertGt(topics.length, 0);

                assertLe(topics.length, registry.MAX_CLAIM_TOPICS());
            } else {
                topics = new uint256[](0);
            }

            uint256 expectedCount;

            for (uint256 t; t < handler.TOPIC_UNIVERSE(); ++t) {
                bool expected = handler.ghostAuthorization(issuer, t);

                assertEq(registry.hasClaimTopic(issuer, t), expected);

                uint256 matches;

                for (uint256 j; j < topics.length; ++j) {
                    if (topics[j] == t) {
                        ++matches;
                    }
                }

                assertEq(matches, expected ? 1 : 0);

                if (expected) {
                    ++expectedCount;
                    assertTrue(trusted);
                }
            }

            assertEq(topics.length, expectedCount);
        }
    }

    function invariant_reverse_indexes_match_ghost() public view {
        for (uint256 t; t < handler.TOPIC_UNIVERSE(); ++t) {
            address[] memory issuers = registry.getTrustedIssuersForClaimTopic(t);

            uint256 expectedCount;

            for (uint256 i; i < handler.ISSUER_UNIVERSE(); ++i) {
                address issuer = handler.issuerAt(i);

                bool expected = handler.ghostAuthorization(issuer, t);

                uint256 matches;

                for (uint256 j; j < issuers.length; ++j) {
                    if (issuers[j] == issuer) {
                        ++matches;
                    }
                }

                assertEq(matches, expected ? 1 : 0);

                if (expected) {
                    ++expectedCount;

                    assertTrue(registry.isTrustedIssuer(issuer));
                }
            }

            assertEq(issuers.length, expectedCount);
        }
    }
}
