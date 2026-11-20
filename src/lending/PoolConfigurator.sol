// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { IPoolAddressProvider } from "src/lending/interfaces/IPoolAddressProvider.sol";
import { IPool } from "src/lending/interfaces/IPool.sol";
import { IStakeToken } from "src/lending/interfaces/IStakeToken.sol";

contract PoolConfigurator is Ownable2Step {
    error ZeroAddress();
    error PoolNotConfigured();
    error InvalidAddressProvider(address addressProvider);

    IPoolAddressProvider public immutable ADDRESSES_PROVIDER;

    constructor(address admin, address addressProvider) Ownable(admin) {
        require(addressProvider != address(0), ZeroAddress());
        require(addressProvider.code.length > 0, InvalidAddressProvider(addressProvider));

        ADDRESSES_PROVIDER = IPoolAddressProvider(addressProvider);
    }

    function initReserve(address asset) external onlyOwner {
        require(asset != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();

        require(pool != address(0), PoolNotConfigured());

        IPool(pool).initReserve(asset);
    }

    function configureReserve(
        address asset,
        uint256 ltvWad,
        uint256 liquidationThresholdWad,
        uint256 liquidationBonusWad,
        bool borrowingEnabled
    ) external onlyOwner {
        require(asset != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();

        require(pool != address(0), PoolNotConfigured());

        IPool(pool).configureReserve(asset, ltvWad, liquidationThresholdWad, liquidationBonusWad, borrowingEnabled);
    }

    function setReserveCaps(address asset, uint256 supplyCap, uint256 borrowCap) external onlyOwner {
        require(asset != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();

        require(pool != address(0), PoolNotConfigured());

        IPool(pool).setReserveCaps(asset, supplyCap, borrowCap);
    }

    function setReserveFreeze(address asset, bool frozen) external onlyOwner {
        require(asset != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();
        require(pool != address(0), PoolNotConfigured());

        IPool(pool).setReserveFreeze(asset, frozen);
    }

    function setReservePause(address asset, bool paused) external onlyOwner {
        require(asset != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();
        require(pool != address(0), PoolNotConfigured());

        IPool(pool).setReservePause(asset, paused);
    }

    function setDeficitBackstop(address backstop) external onlyOwner {
        require(backstop != address(0), ZeroAddress());

        address pool = ADDRESSES_PROVIDER.getPool();
        require(pool != address(0), PoolNotConfigured());

        IPool(pool).setDeficitBackstop(backstop);
    }

    function configureStakeRewards(address stakeToken, address controller) external onlyOwner {
        require(stakeToken != address(0) && controller != address(0), ZeroAddress());

        IStakeToken(stakeToken).initializeRewardsController(controller);
    }
}
