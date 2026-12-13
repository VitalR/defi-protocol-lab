// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "@forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

import { IdentityRegistryStorage } from "../../../src/rwa/identity/IdentityRegistryStorage.sol";
import { IIdentityRegistryStorage } from "../../../src/rwa/interfaces/IIdentityRegistryStorage.sol";
import { IAgentRole } from "../../../src/rwa/interfaces/IAgentRole.sol";

contract IdentityRegistryStorageTest is Test {
    IdentityRegistryStorage internal irs;

    address internal owner;
    address internal registryA;
    address internal registryB;
    address internal alice;
    address internal bob;
    address internal identityA;
    address internal identityB;
    address internal unauthorized;

    uint16 internal constant UA = 804;
    uint16 internal constant DE = 276;

    function setUp() public {
        owner = makeAddr("owner");
        registryA = makeAddr("registryA");
        registryB = makeAddr("registryB");

        alice = makeAddr("alice");
        bob = makeAddr("bob");

        identityA = makeAddr("identityA");
        identityB = makeAddr("identityB");

        unauthorized = makeAddr("unauthorized");

        irs = new IdentityRegistryStorage(owner);

        vm.prank(owner);
        irs.bindIdentityRegistry(registryA);
    }

    /*//////////////////////////////////////////////////////////////
                              DEPLOYMENT
    //////////////////////////////////////////////////////////////*/

    function test_initial_state() public view {
        assertEq(irs.owner(), owner);
        assertEq(irs.boundRegistryCount(), 1);
        assertTrue(irs.isAgent(registryA));
        assertTrue(irs.isRegistryBound(registryA));

        assertFalse(irs.contains(alice));
        assertEq(irs.storedIdentity(alice), address(0));
        assertEq(irs.storedInvestorCountry(alice), 0);
    }

    function test_revert_zero_initial_owner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));

        new IdentityRegistryStorage(address(0));
    }

    /*//////////////////////////////////////////////////////////////
                         IDENTITY REGISTRATION
    //////////////////////////////////////////////////////////////*/

    function test_add_identity() public {
        _registerAlice();

        assertTrue(irs.contains(alice));
        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedInvestorCountry(alice), UA);
    }

    function test_multiple_wallets_share_identity() public {
        vm.startPrank(registryA);

        irs.addIdentityToStorage(alice, identityA, UA);
        irs.addIdentityToStorage(bob, identityA, UA);

        vm.stopPrank();

        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedIdentity(bob), identityA);

        assertTrue(irs.contains(alice));
        assertTrue(irs.contains(bob));
    }

    function test_revert_add_zero_wallet() public {
        vm.expectRevert(IdentityRegistryStorage.InvalidWallet.selector);

        vm.prank(registryA);
        irs.addIdentityToStorage(address(0), identityA, UA);
    }

    function test_revert_add_zero_identity() public {
        vm.expectRevert(IdentityRegistryStorage.InvalidIdentity.selector);

        vm.prank(registryA);
        irs.addIdentityToStorage(alice, address(0), UA);
    }

    function test_revert_add_duplicate_wallet() public {
        _registerAlice();

        vm.expectRevert(abi.encodeWithSelector(IdentityRegistryStorage.IdentityAlreadyStored.selector, alice));

        vm.prank(registryA);
        irs.addIdentityToStorage(alice, identityB, DE);

        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedInvestorCountry(alice), UA);
    }

    /*//////////////////////////////////////////////////////////////
                            IDENTITY UPDATE
    //////////////////////////////////////////////////////////////*/

    function test_modify_identity_preserves_country() public {
        _registerAlice();

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, identityB);

        assertEq(irs.storedIdentity(alice), identityB);
        assertEq(irs.storedInvestorCountry(alice), UA);
    }

    function test_modify_country_preserves_identity() public {
        _registerAlice();

        vm.prank(registryA);
        irs.modifyStoredInvestorCountry(alice, DE);

        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedInvestorCountry(alice), DE);
    }

    function test_revert_modify_zero_identity() public {
        _registerAlice();

        vm.expectRevert(IdentityRegistryStorage.InvalidIdentity.selector);

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, address(0));

        assertEq(irs.storedIdentity(alice), identityA);
    }

    function test_revert_modify_missing_identity() public {
        _expectIdentityNotFound(alice);

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, identityB);
    }

    function test_revert_modify_missing_country() public {
        _expectIdentityNotFound(alice);

        vm.prank(registryA);
        irs.modifyStoredInvestorCountry(alice, DE);
    }

    /*//////////////////////////////////////////////////////////////
                            IDENTITY REMOVAL
    //////////////////////////////////////////////////////////////*/

    function test_remove_identity_clears_entire_record() public {
        _registerAlice();

        vm.prank(registryA);
        irs.removeIdentityFromStorage(alice);

        assertFalse(irs.contains(alice));
        assertEq(irs.storedIdentity(alice), address(0));
        assertEq(irs.storedInvestorCountry(alice), 0);
    }

    function test_revert_remove_missing_identity() public {
        _expectIdentityNotFound(alice);

        vm.prank(registryA);
        irs.removeIdentityFromStorage(alice);
    }

    function test_reregister_removed_wallet() public {
        _registerAlice();

        vm.startPrank(registryA);

        irs.removeIdentityFromStorage(alice);
        irs.addIdentityToStorage(alice, identityB, DE);

        vm.stopPrank();

        assertTrue(irs.contains(alice));
        assertEq(irs.storedIdentity(alice), identityB);
        assertEq(irs.storedInvestorCountry(alice), DE);
    }

    function test_remove_preserves_other_wallets() public {
        vm.startPrank(registryA);

        irs.addIdentityToStorage(alice, identityA, UA);
        irs.addIdentityToStorage(bob, identityA, UA);

        irs.removeIdentityFromStorage(alice);

        vm.stopPrank();

        assertFalse(irs.contains(alice));
        assertTrue(irs.contains(bob));
        assertEq(irs.storedIdentity(bob), identityA);
        assertEq(irs.storedInvestorCountry(bob), UA);
    }

    /*//////////////////////////////////////////////////////////////
                          REGISTRY MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    function test_bind_additional_registry() public {
        vm.prank(owner);
        irs.bindIdentityRegistry(registryB);

        assertTrue(irs.isAgent(registryB));
        assertTrue(irs.isRegistryBound(registryB));
        assertEq(irs.boundRegistryCount(), 2);

        address[] memory registries = irs.linkedIdentityRegistries();

        assertEq(registries.length, 2);

        assertTrue(
            (registries[0] == registryA && registries[1] == registryB)
                || (registries[0] == registryB && registries[1] == registryA)
        );
    }

    function test_unbind_registry() public {
        vm.prank(owner);
        irs.unbindIdentityRegistry(registryA);

        assertFalse(irs.isAgent(registryA));
        assertFalse(irs.isRegistryBound(registryA));
        assertEq(irs.boundRegistryCount(), 0);
        assertEq(irs.linkedIdentityRegistries().length, 0);
    }

    function test_rebind_registry() public {
        vm.startPrank(owner);

        irs.unbindIdentityRegistry(registryA);
        irs.bindIdentityRegistry(registryA);

        vm.stopPrank();

        assertTrue(irs.isAgent(registryA));
        assertEq(irs.boundRegistryCount(), 1);
    }

    function test_revert_bind_zero_registry() public {
        vm.expectRevert(IdentityRegistryStorage.InvalidRegistry.selector);

        vm.prank(owner);
        irs.bindIdentityRegistry(address(0));
    }

    function test_revert_bind_duplicate_registry() public {
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistryStorage.RegistryAlreadyBound.selector, registryA));

        vm.prank(owner);
        irs.bindIdentityRegistry(registryA);
    }

    function test_revert_unbind_unknown_registry() public {
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistryStorage.RegistryNotBound.selector, registryB));

        vm.prank(owner);
        irs.unbindIdentityRegistry(registryB);
    }

    function test_registry_limit_and_capacity_reuse() public {
        uint256 maxRegistries = irs.MAX_BOUND_REGISTRIES();

        vm.startPrank(owner);

        for (uint256 i = 1; i < maxRegistries; ++i) {
            irs.bindIdentityRegistry(address(uint160(0x1000 + i)));
        }

        assertEq(irs.boundRegistryCount(), maxRegistries);

        vm.expectRevert(IdentityRegistryStorage.RegistryLimitReached.selector);

        irs.bindIdentityRegistry(registryB);

        irs.unbindIdentityRegistry(registryA);
        irs.bindIdentityRegistry(registryB);

        vm.stopPrank();

        assertEq(irs.boundRegistryCount(), maxRegistries);
        assertFalse(irs.isAgent(registryA));
        assertTrue(irs.isAgent(registryB));
    }

    /*//////////////////////////////////////////////////////////////
                             AGENT INTERFACE
    //////////////////////////////////////////////////////////////*/

    function test_add_agent_also_binds_registry() public {
        vm.prank(owner);
        irs.addAgent(registryB);

        assertTrue(irs.isAgent(registryB));
        assertTrue(irs.isRegistryBound(registryB));
        assertEq(irs.boundRegistryCount(), 2);

        vm.prank(registryB);
        irs.addIdentityToStorage(alice, identityA, UA);

        assertTrue(irs.contains(alice));
    }

    function test_remove_agent_also_unbinds_registry() public {
        vm.prank(owner);
        irs.removeAgent(registryA);

        assertFalse(irs.isAgent(registryA));
        assertFalse(irs.isRegistryBound(registryA));
        assertEq(irs.boundRegistryCount(), 0);
    }

    function test_mixed_agent_and_binding_operations() public {
        vm.startPrank(owner);

        irs.addAgent(registryB);
        irs.unbindIdentityRegistry(registryB);

        assertFalse(irs.isAgent(registryB));

        irs.bindIdentityRegistry(registryB);
        irs.removeAgent(registryB);

        vm.stopPrank();

        assertFalse(irs.isRegistryBound(registryB));
        assertEq(irs.boundRegistryCount(), 1);
    }

    /*//////////////////////////////////////////////////////////////
                              SHARED STORAGE
    //////////////////////////////////////////////////////////////*/

    function test_multiple_registries_share_records() public {
        vm.prank(owner);
        irs.bindIdentityRegistry(registryB);

        _registerAlice();

        vm.startPrank(registryB);

        irs.modifyStoredIdentity(alice, identityB);
        irs.modifyStoredInvestorCountry(alice, DE);

        vm.stopPrank();

        assertEq(irs.storedIdentity(alice), identityB);
        assertEq(irs.storedInvestorCountry(alice), DE);

        vm.prank(registryA);
        irs.removeIdentityFromStorage(alice);

        assertFalse(irs.contains(alice));
    }

    function test_unbinding_preserves_existing_records() public {
        _registerAlice();

        vm.prank(owner);
        irs.unbindIdentityRegistry(registryA);

        assertTrue(irs.contains(alice));
        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedInvestorCountry(alice), UA);
    }

    function test_unbound_registry_loses_write_access() public {
        _registerAlice();

        vm.prank(owner);
        irs.unbindIdentityRegistry(registryA);

        _expectUnauthorizedAgent(registryA);

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, identityB);

        assertEq(irs.storedIdentity(alice), identityA);
    }

    function test_unbinding_one_registry_preserves_other() public {
        vm.startPrank(owner);

        irs.bindIdentityRegistry(registryB);
        irs.unbindIdentityRegistry(registryA);

        vm.stopPrank();

        assertFalse(irs.isAgent(registryA));
        assertTrue(irs.isAgent(registryB));
        assertEq(irs.boundRegistryCount(), 1);

        vm.prank(registryB);
        irs.addIdentityToStorage(alice, identityA, UA);

        assertTrue(irs.contains(alice));
    }

    /*//////////////////////////////////////////////////////////////
                             ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_revert_unauthorized_add_identity() public {
        _expectUnauthorizedAgent(unauthorized);

        vm.prank(unauthorized);
        irs.addIdentityToStorage(alice, identityA, UA);
    }

    function test_revert_unauthorized_remove_identity() public {
        _registerAlice();

        _expectUnauthorizedAgent(unauthorized);

        vm.prank(unauthorized);
        irs.removeIdentityFromStorage(alice);

        assertTrue(irs.contains(alice));
    }

    function test_revert_unauthorized_modify_identity() public {
        _registerAlice();

        _expectUnauthorizedAgent(unauthorized);

        vm.prank(unauthorized);
        irs.modifyStoredIdentity(alice, identityB);
    }

    function test_revert_unauthorized_modify_country() public {
        _registerAlice();

        _expectUnauthorizedAgent(unauthorized);

        vm.prank(unauthorized);
        irs.modifyStoredInvestorCountry(alice, DE);
    }

    function test_owner_is_not_automatically_agent() public {
        assertFalse(irs.isAgent(owner));

        _expectUnauthorizedAgent(owner);

        vm.prank(owner);
        irs.addIdentityToStorage(alice, identityA, UA);
    }

    function test_revert_unauthorized_bind_registry() public {
        _expectUnauthorizedOwner(unauthorized);

        vm.prank(unauthorized);
        irs.bindIdentityRegistry(registryB);
    }

    function test_revert_agent_cannot_bind_registry() public {
        _expectUnauthorizedOwner(registryA);

        vm.prank(registryA);
        irs.bindIdentityRegistry(registryB);
    }

    function test_revert_unauthorized_unbind_registry() public {
        _expectUnauthorizedOwner(unauthorized);

        vm.prank(unauthorized);
        irs.unbindIdentityRegistry(registryA);
    }

    function test_revert_unauthorized_add_agent() public {
        _expectUnauthorizedOwner(unauthorized);

        vm.prank(unauthorized);
        irs.addAgent(registryB);
    }

    function test_revert_unauthorized_remove_agent() public {
        _expectUnauthorizedOwner(unauthorized);

        vm.prank(unauthorized);
        irs.removeAgent(registryA);
    }

    /*//////////////////////////////////////////////////////////////
                               OWNERSHIP
    //////////////////////////////////////////////////////////////*/

    function test_two_step_ownership_transfer() public {
        vm.prank(owner);
        irs.transferOwnership(bob);

        assertEq(irs.owner(), owner);
        assertEq(irs.pendingOwner(), bob);

        _expectUnauthorizedOwner(bob);

        vm.prank(bob);
        irs.bindIdentityRegistry(registryB);

        vm.prank(bob);
        irs.acceptOwnership();

        assertEq(irs.owner(), bob);

        vm.prank(bob);
        irs.bindIdentityRegistry(registryB);

        _expectUnauthorizedOwner(owner);

        vm.prank(owner);
        irs.unbindIdentityRegistry(registryB);

        assertTrue(irs.isAgent(registryB));
    }

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    function test_emit_identity_stored() public {
        vm.expectEmit(true, true, false, true, address(irs));

        emit IIdentityRegistryStorage.IdentityStored(alice, identityA);

        _registerAlice();
    }

    function test_emit_identity_unstored() public {
        _registerAlice();

        vm.expectEmit(true, true, false, true, address(irs));

        emit IIdentityRegistryStorage.IdentityUnstored(alice, identityA);

        vm.prank(registryA);
        irs.removeIdentityFromStorage(alice);
    }

    function test_emit_identity_modified() public {
        _registerAlice();

        vm.expectEmit(true, true, false, true, address(irs));

        emit IIdentityRegistryStorage.IdentityModified(identityA, identityB);

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, identityB);
    }

    function test_emit_country_modified() public {
        _registerAlice();

        vm.expectEmit(true, true, false, true, address(irs));

        emit IIdentityRegistryStorage.CountryModified(alice, DE);

        vm.prank(registryA);
        irs.modifyStoredInvestorCountry(alice, DE);
    }

    function test_emit_registry_bound_and_agent_added() public {
        vm.expectEmit(true, false, false, true, address(irs));
        emit IAgentRole.AgentAdded(registryB);

        vm.expectEmit(true, false, false, true, address(irs));
        emit IIdentityRegistryStorage.IdentityRegistryBound(registryB);

        vm.prank(owner);
        irs.bindIdentityRegistry(registryB);
    }

    function test_emit_registry_unbound_and_agent_removed() public {
        vm.expectEmit(true, false, false, true, address(irs));
        emit IAgentRole.AgentRemoved(registryA);

        vm.expectEmit(true, false, false, true, address(irs));
        emit IIdentityRegistryStorage.IdentityRegistryUnbound(registryA);

        vm.prank(owner);
        irs.unbindIdentityRegistry(registryA);
    }

    /*//////////////////////////////////////////////////////////////
                                  FUZZ
    //////////////////////////////////////////////////////////////*/

    function testFuzz_identity_lifecycle(address wallet, address identity, uint16 country) public {
        vm.assume(wallet != address(0));
        vm.assume(identity != address(0));

        vm.startPrank(registryA);

        irs.addIdentityToStorage(wallet, identity, country);

        assertTrue(irs.contains(wallet));
        assertEq(irs.storedIdentity(wallet), identity);
        assertEq(irs.storedInvestorCountry(wallet), country);

        irs.removeIdentityFromStorage(wallet);

        vm.stopPrank();

        assertFalse(irs.contains(wallet));
        assertEq(irs.storedIdentity(wallet), address(0));
        assertEq(irs.storedInvestorCountry(wallet), 0);
    }

    function testFuzz_modify_country_preserves_identity(uint16 newCountry) public {
        _registerAlice();

        vm.prank(registryA);
        irs.modifyStoredInvestorCountry(alice, newCountry);

        assertEq(irs.storedIdentity(alice), identityA);
        assertEq(irs.storedInvestorCountry(alice), newCountry);
    }

    function testFuzz_modify_identity_preserves_country(address newIdentity) public {
        vm.assume(newIdentity != address(0));

        _registerAlice();

        vm.prank(registryA);
        irs.modifyStoredIdentity(alice, newIdentity);

        assertEq(irs.storedIdentity(alice), newIdentity);
        assertEq(irs.storedInvestorCountry(alice), UA);
    }

    function testFuzz_bind_unbind_consistency(address registry) public {
        vm.assume(registry != address(0));
        vm.assume(registry != registryA);

        vm.startPrank(owner);

        irs.bindIdentityRegistry(registry);

        assertTrue(irs.isAgent(registry));
        assertTrue(irs.isRegistryBound(registry));

        irs.removeAgent(registry);

        vm.stopPrank();

        assertFalse(irs.isAgent(registry));
        assertFalse(irs.isRegistryBound(registry));
        assertEq(irs.boundRegistryCount(), 1);
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _registerAlice() internal {
        vm.prank(registryA);
        irs.addIdentityToStorage(alice, identityA, UA);
    }

    function _expectIdentityNotFound(address wallet) internal {
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistryStorage.IdentityNotFound.selector, wallet));
    }

    function _expectUnauthorizedAgent(address caller) internal {
        vm.expectRevert(abi.encodeWithSelector(IdentityRegistryStorage.UnauthorizedAgent.selector, caller));
    }

    function _expectUnauthorizedOwner(address caller) internal {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
    }
}
