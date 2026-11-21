// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

interface IRewardsController {
    function STAKE_TOKEN() external view returns (address);

    function handleAction(address user, uint256 balanceBefore, uint256 totalSupplyBefore) external;

    function checkpointGlobal(uint256 assetsBefore, uint256 supplyBefore) external;
}
