// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { IPoolAddressProvider } from "src/lending/interfaces/IPoolAddressProvider.sol";
import { IPool } from "src/lending/interfaces/IPool.sol";
import { IStakeToken } from "src/lending/interfaces/IStakeToken.sol";
import { UmbrellaCore } from "src/lending/safety/UmbrellaCore.sol";
import { ConfiguratorLogic } from "src/lending/libraries/ConfiguratorLogic.sol";

contract PoolConfigurator is Ownable2Step {
    error ZeroAddress();
    error PoolNotConfigured();
    error InvalidAddressProvider(address addressProvider);
    error InvalidStakeToken(address stakeToken);
    error InvalidUmbrellaCore(address umbrellaCore);

    event StakeTokensRescued(
        address indexed stakeToken, address indexed token, address indexed receiver, uint256 amount
    );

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

        ConfiguratorLogic.executeInitReserve(IPool(pool), asset);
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

    function rescueStakeToken(address stakeToken, address token, address receiver, uint256 amount) external onlyOwner {
        address pool = ADDRESSES_PROVIDER.getPool();

        if (pool == address(0)) {
            revert PoolNotConfigured();
        }

        // Trusted backstop registered in our Pool.
        address umbrella = IPool(pool).deficitBackstop();

        if (umbrella == address(0) || umbrella.code.length == 0) {
            revert InvalidUmbrellaCore(umbrella);
        }

        if (stakeToken == address(0) || stakeToken.code.length == 0) {
            revert InvalidStakeToken(stakeToken);
        }

        // UmbrellaCore registers exactly one StakeToken.
        // This is our source of truth.
        if (address(UmbrellaCore(umbrella).STAKE_TOKEN()) != stakeToken) {
            revert InvalidStakeToken(stakeToken);
        }

        // Validate reverse ownership and provider identity.
        if (
            IStakeToken(stakeToken).UMBRELLA_CORE() != umbrella
                || IStakeToken(stakeToken).ADDRESSES_PROVIDER() != address(ADDRESSES_PROVIDER)
        ) {
            revert InvalidStakeToken(stakeToken);
        }

        IStakeToken(stakeToken).rescueToken(token, receiver, amount);

        emit StakeTokensRescued(stakeToken, token, receiver, amount);
    }
}
