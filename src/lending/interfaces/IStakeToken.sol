// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

interface IStakeToken {
    function initializeRewardsController(address controller) external;

    function rescueToken(address token, address receiver, uint256 amount) external;

    function UMBRELLA_CORE() external view returns (address);

    function ADDRESSES_PROVIDER() external view returns (address);
}
