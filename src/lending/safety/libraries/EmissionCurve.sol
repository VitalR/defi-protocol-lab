// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

library EmissionCurve {
    uint256 internal constant WAD = 1e18;

    error InvalidTargetLiquidity();

    /// @notice Calculates aggregate rewards emitted per second.
    /// @param totalAssets Current StakeToken backing, in stataUSDC units.
    /// @param targetLiquidity Target backing, in stataUSDC units.
    /// @param maxEmissionPerSecond Maximum RWD base units per second.
    /// @return emission RWD base units per second.
    function getEmissionRate(uint256 totalAssets, uint256 targetLiquidity, uint256 maxEmissionPerSecond)
        internal
        pure
        returns (uint256 emission)
    {
        if (targetLiquidity == 0) {
            revert InvalidTargetLiquidity();
        }

        // Segment 1: quadratic increase, [0, 100%].
        if (totalAssets <= targetLiquidity) {
            uint256 ratio = Math.mulDiv(totalAssets, WAD, targetLiquidity);

            // f(x) = 2x - x^2, x in [0, 1].
            uint256 factor = Math.mulDiv(ratio, 2 * WAD - ratio, WAD);

            return Math.mulDiv(maxEmissionPerSecond, factor, WAD);
        }

        // Segment 3: flat at 80% beyond 120% target.
        if (totalAssets >= targetLiquidity + targetLiquidity / 5) {
            return Math.mulDiv(maxEmissionPerSecond, 80, 100);
        }

        // Segment 2: linear decrease from 100% to 80%.
        uint256 decrease = Math.mulDiv(maxEmissionPerSecond, totalAssets - targetLiquidity, targetLiquidity);

        return maxEmissionPerSecond - decrease;
    }
}
