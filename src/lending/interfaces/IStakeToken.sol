// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

interface IStakeToken {
    function initializeRewardsController(address controller) external;
}
