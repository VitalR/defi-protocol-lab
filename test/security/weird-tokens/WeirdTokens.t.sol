// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/interfaces/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { SafeTokenPayer } from "src/security/weird-tokens/SafeTokenPayer.sol";
import { UnsafeTokenPayer } from "src/security/weird-tokens/UnsafeTokenPayer.sol";
import { MockFalseReturnERC20 } from "src/security/weird-tokens/MockFalseReturnERC20.sol";
import { MockNoReturnERC20 } from "src/security/weird-tokens/MockNoReturnERC20.sol";
import { MockFeeOnTransferERC20 } from "src/security/weird-tokens/MockFeeOnTransferERC20.sol";
import { VulnerableTokenVault } from "src/security/weird-tokens/VulnerableTokenVault.sol";
import { SafeTokenVault } from "src/security/weird-tokens/SafeTokenVault.sol";
import { MockCallbackERC20, ERC20Reentrant } from "src/security/weird-tokens/MockCallbackERC20.sol";

// false-return token
//     ✅ unsafe integration continues

// SafeERC20 false handling
//     ✅ rejects false

// no-return token
//     ✅ SafeERC20 supports it

// fee-on-transfer
//     ✅ nominal accounting becomes underbacked

// balance-delta accounting
//     ✅ records actual received assets

// callback-capable token
//     ✅ demonstrates token transfer as external-control boundary

contract WeirdTokensTest is Test {
    using SafeERC20 for IERC20;

    UnsafeTokenPayer unsafeTokenPayer;
    MockFalseReturnERC20 mockFalseReturnERC20;
    MockNoReturnERC20 mockNoReturnERC20;

    address alice = address(0x1001);
    address bob = address(0x1002);
    address attacker = address(0x1003);
    address protocolTreasury = address(0x1004);

    function setUp() public {
        mockFalseReturnERC20 = new MockFalseReturnERC20();
        unsafeTokenPayer = new UnsafeTokenPayer(mockFalseReturnERC20);
    }

    function test_falseReturnIsIgnoredByUnsafeIntegration() public {
        mockFalseReturnERC20.mint(address(unsafeTokenPayer), 100 ether);

        assertEq(mockFalseReturnERC20.balanceOf(address(unsafeTokenPayer)), 100 ether);
        assertEq(mockFalseReturnERC20.balanceOf(alice), 0 ether);

        assertFalse(unsafeTokenPayer.paid(alice));

        vm.prank(alice);
        unsafeTokenPayer.pay(alice, 100 ether);

        assertTrue(unsafeTokenPayer.paid(alice));

        assertEq(mockFalseReturnERC20.balanceOf(alice), 100 ether);
        assertEq(mockFalseReturnERC20.balanceOf(address(unsafeTokenPayer)), 0 ether);
    }

    function test_safeERC20SupportsNoReturnToken() public {
        mockNoReturnERC20 = new MockNoReturnERC20();

        SafeTokenPayer safeTokenPayer = new SafeTokenPayer(mockNoReturnERC20);

        mockNoReturnERC20.mint(address(safeTokenPayer), 100 ether);

        assertEq(mockNoReturnERC20.balanceOf(address(safeTokenPayer)), 100 ether);

        assertEq(mockNoReturnERC20.balanceOf(alice), 0 ether);

        assertFalse(safeTokenPayer.paid(alice));

        vm.prank(alice);
        safeTokenPayer.pay(alice, 100 ether);

        assertTrue(safeTokenPayer.paid(alice));

        assertEq(mockNoReturnERC20.balanceOf(alice), 100 ether);

        assertEq(mockNoReturnERC20.balanceOf(address(safeTokenPayer)), 0 ether);
    }

    function test_safeERC20RejectsFalseReturn() public {
        SafeTokenPayer safeTokenPayer = new SafeTokenPayer(mockFalseReturnERC20);

        mockFalseReturnERC20.mint(address(safeTokenPayer), 100 ether);

        assertEq(mockFalseReturnERC20.balanceOf(address(safeTokenPayer)), 100 ether);

        assertEq(mockFalseReturnERC20.balanceOf(alice), 0 ether);

        assertFalse(safeTokenPayer.paid(alice));

        vm.prank(alice);
        vm.expectRevert(); //SafeERC20FailedOperation
        safeTokenPayer.pay(alice, 100 ether);

        assertFalse(safeTokenPayer.paid(alice));

        assertEq(mockFalseReturnERC20.balanceOf(alice), 0 ether);

        assertEq(mockFalseReturnERC20.balanceOf(address(safeTokenPayer)), 100 ether);
    }

    function test_feeOnTransferBreaksNominalAmountAccounting() public {
        MockFeeOnTransferERC20 mockFeeOnTransferERC20 = new MockFeeOnTransferERC20(attacker, 200);

        VulnerableTokenVault vulnerableTokenVault = new VulnerableTokenVault(mockFeeOnTransferERC20);

        mockFeeOnTransferERC20.mint(attacker, 100 ether);

        assertEq(mockFeeOnTransferERC20.balanceOf(attacker), 100 ether);

        assertEq(vulnerableTokenVault.balances(attacker), 0 ether);

        vm.startPrank(attacker);
        mockFeeOnTransferERC20.approve(address(vulnerableTokenVault), 100 ether);
        vulnerableTokenVault.deposit(100 ether);
        vm.stopPrank();

        assertEq(vulnerableTokenVault.balances(attacker), 100 ether);

        assertEq(mockFeeOnTransferERC20.balanceOf(address(vulnerableTokenVault)), 99_999_999_999_999_999_800);

        assertEq(mockFeeOnTransferERC20.balanceOf(address(mockFeeOnTransferERC20)), 200);
    }

    function test_balanceDeltaAccountsActualReceivedAmount() public {
        // fixed transfer fee = 200 wei
        MockFeeOnTransferERC20 mockFeeOnTransferERC20 = new MockFeeOnTransferERC20(attacker, 200);

        SafeTokenVault safeTokenVault = new SafeTokenVault(mockFeeOnTransferERC20);

        mockFeeOnTransferERC20.mint(attacker, 100 ether);

        assertEq(mockFeeOnTransferERC20.balanceOf(attacker), 100 ether);

        assertEq(safeTokenVault.balances(attacker), 0 ether);

        vm.startPrank(attacker);
        mockFeeOnTransferERC20.approve(address(safeTokenVault), 100 ether);
        safeTokenVault.deposit(100 ether);
        vm.stopPrank();

        assertEq(safeTokenVault.balances(attacker), 99_999_999_999_999_999_800);

        assertEq(mockFeeOnTransferERC20.balanceOf(address(safeTokenVault)), 99_999_999_999_999_999_800);

        assertEq(mockFeeOnTransferERC20.balanceOf(address(mockFeeOnTransferERC20)), 200);
    }

    
    function test_tokenTransferCanTriggerCallbackBeforeDepositFinishes() public {
        MockCallbackERC20 mockCallbackERC20 = new MockCallbackERC20();

        VulnerableTokenVault vulnerableTokenVault = new VulnerableTokenVault(mockCallbackERC20);

        uint256 amount = 100 ether;

        TokenCallbackObserver observer =
            new TokenCallbackObserver(IERC20(address(mockCallbackERC20)), address(vulnerableTokenVault), attacker);

        mockCallbackERC20.mint(attacker, amount);

        vm.startPrank(attacker);
        mockCallbackERC20.approve(address(vulnerableTokenVault), amount);
        vm.stopPrank();

        // Schedule only now, immediately before transferFrom.
        mockCallbackERC20.scheduleReenter(
            ERC20Reentrant.Type.After, address(observer), abi.encodeCall(TokenCallbackObserver.observe, ())
        );

        assertEq(mockCallbackERC20.balanceOf(attacker), amount);

        assertEq(vulnerableTokenVault.balances(attacker), 0);

        vm.startPrank(attacker);

        mockCallbackERC20.approve(address(vulnerableTokenVault), amount);

        vulnerableTokenVault.deposit(amount);

        vm.stopPrank();

        // VulnerableTokenVault::deposit(100)
        //     ↓
        // MockCallbackERC20::transferFrom(...)
        //     ↓
        // Transfer event
        //     ↓
        // TokenCallbackObserver::observe()
        //     ↓
        // token.balanceOf(vault) = 100
        // vault.balances(attacker) = 0
        //     ↓
        // transferFrom returns
        //     ↓
        // deposit continues
        //     ↓
        // balances[attacker] += 100

        // Callback ran AFTER token transfer...
        assertEq(observer.observedTokenBalance(), amount);

        // ...but BEFORE deposit() updated internal accounting.
        assertEq(observer.observedInternalBalance(), 0);

        // Once deposit() finishes, protocol accounting catches up.
        assertEq(vulnerableTokenVault.balances(attacker), amount);

        assertEq(mockCallbackERC20.balanceOf(address(vulnerableTokenVault)), amount);
    }
}

interface ITokenVault {
    function balances(address user) external view returns (uint256);
}

contract TokenCallbackObserver {
    IERC20 public immutable token;
    ITokenVault public immutable vault;
    address public immutable user;

    uint256 public observedTokenBalance;
    uint256 public observedInternalBalance;

    constructor(IERC20 token_, address vault_, address user_) {
        token = token_;
        vault = ITokenVault(vault_);
        user = user_;
    }

    function observe() external {
        observedTokenBalance = token.balanceOf(address(vault));

        observedInternalBalance = vault.balances(user);
    }
}
