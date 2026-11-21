// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";

import { EmissionCurve } from "src/lending/safety/libraries/EmissionCurve.sol";

contract EmissionCurveTest is Test {
    uint256 constant TARGET = 1000e6;
    uint256 constant MAX_RATE = 100e18;

    function _rate(uint256 assets) internal pure returns (uint256) {
        return EmissionCurve.getEmissionRate(assets, TARGET, MAX_RATE);
    }

    function test_emissionCurve_keyPoints() public pure {
        assertEq(_rate(0), 0);
        assertEq(_rate(250e6), 4375e16); // 43.75%
        assertEq(_rate(500e6), 75e18);
        assertEq(_rate(1000e6), 100e18);
        assertEq(_rate(1100e6), 90e18);
        assertEq(_rate(1200e6), 80e18);
        assertEq(_rate(1500e6), 80e18);
    }

    function test_emissionCurve_neverExceedsMaximum(uint256 assets) public pure {
        assets = bound(assets, 0, 10_000e6);

        assertLe(_rate(assets), MAX_RATE);
    }

    function test_emissionCurve_increasesBelowTarget(uint256 a, uint256 b) public pure {
        a = bound(a, 0, TARGET);
        b = bound(b, a, TARGET);

        assertLe(_rate(a), _rate(b));
    }

    function test_emissionCurve_decreasesAboveTarget(uint256 a, uint256 b) public pure {
        a = bound(a, TARGET, 2 * TARGET);
        b = bound(b, a, 2 * TARGET);

        assertGe(_rate(a), _rate(b));
    }

    function getEmissionRateExternal(uint256 assets, uint256 target, uint256 maxRate) external pure returns (uint256) {
        return EmissionCurve.getEmissionRate(assets, target, maxRate);
    }

    function test_emissionCurve_revertsZeroTarget() public {
        vm.expectRevert(EmissionCurve.InvalidTargetLiquidity.selector);

        this.getEmissionRateExternal(100e6, 0, MAX_RATE);
    }
}
