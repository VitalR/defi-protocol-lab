// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Script, console2 } from "@forge-std/Script.sol";

import { Pool } from "src/lending/Pool.sol";
import { PoolAddressProvider } from "src/lending/PoolAddressProvider.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { AssetOracleRouter } from "src/lending/oracles/AssetOracleRouter.sol";
import { PushOracleAdapter } from "src/lending/oracles/adapters/PushOracleAdapter.sol";
import { IPriceOracle } from "src/lending/oracles/interfaces/IPriceOracle.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";

/// @notice Local Anvil-only deployment of a lending market with mocked assets and prices.
/// @dev The broadcaster also owns governance and receives treasury shares in this demo.
///      DO NOT use this configuration or mock tokens/oracles on a public network.
contract DeployLocalLending is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address admin = vm.addr(deployerKey);
        require(block.chainid == 31_337, "Local Anvil only");

        vm.startBroadcast(deployerKey);

        MockWETH weth = new MockWETH();
        MockUSDC usdc = new MockUSDC();

        MockAggregatorV3 wethFeed = new MockAggregatorV3(1, 8, "WETH/USD");
        MockAggregatorV3 usdcFeed = new MockAggregatorV3(1, 8, "USDC/USD");
        _setPrice(wethFeed, 2000e8);
        _setPrice(usdcFeed, 1e8);

        PushOracleAdapter wethAdapter =
            new PushOracleAdapter(address(wethFeed), bytes32("ETH"), bytes32("USD"), 1 hours);
        PushOracleAdapter usdcAdapter =
            new PushOracleAdapter(address(usdcFeed), bytes32("USDC"), bytes32("USD"), 1 hours);

        PoolAddressProvider provider = new PoolAddressProvider(admin);
        PoolConfigurator configurator = new PoolConfigurator(admin, address(provider));
        AssetOracleRouter router = new AssetOracleRouter(admin);
        Pool pool = new Pool(address(provider));

        provider.setPool(address(pool));
        provider.setPoolConfigurator(address(configurator));
        provider.setPriceOracle(address(router));
        provider.setTreasury(admin);

        configurator.initReserve(address(weth));
        configurator.configureReserve(address(weth), 0.75e18, 0.8e18, 1.05e18, false);
        configurator.initReserve(address(usdc));
        configurator.configureReserve(address(usdc), 0, 0, 0, true);

        router.setOracleConfig(address(weth), IPriceOracle(address(wethAdapter)), bytes32("ETH"), 18);
        router.setOracleConfig(address(usdc), IPriceOracle(address(usdcAdapter)), bytes32("USDC"), 6);

        vm.stopBroadcast();

        DataTypes.ReserveData memory wethReserve = pool.getReserveData(address(weth));
        DataTypes.ReserveData memory usdcReserve = pool.getReserveData(address(usdc));

        require(provider.getPool() == address(pool), "Pool registry mismatch");
        require(provider.getPoolConfigurator() == address(configurator), "Configurator registry mismatch");
        require(provider.getPriceOracle() == address(router), "Oracle registry mismatch");
        require(wethReserve.initialized && usdcReserve.initialized, "Reserves not initialized");

        console2.log("LOCAL LENDING MARKET");
        console2.log("Admin / Treasury:", admin);
        console2.log("Pool:", address(pool));
        console2.log("Provider:", address(provider));
        console2.log("Configurator:", address(configurator));
        console2.log("Oracle Router:", address(router));
        console2.log("WETH:", address(weth));
        console2.log("USDC:", address(usdc));
        console2.log("WETH Feed:", address(wethFeed));
        console2.log("USDC Feed:", address(usdcFeed));
        console2.log("aWETH:", wethReserve.supplyToken);
        console2.log("vdWETH:", wethReserve.debtToken);
        console2.log("aUSDC:", usdcReserve.supplyToken);
        console2.log("vdUSDC:", usdcReserve.debtToken);
    }

    function _setPrice(MockAggregatorV3 feed, int256 price) internal {
        feed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: price, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );
    }
}

// terminal_1:
// anvil --chain-id 31337

// terminal_2:
// export PRIVATE_KEY="<Anvil development private key>"
// export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

// forge script script/lending/DeployLocalLending.s.sol:DeployLocalLending \
//   --rpc-url http://127.0.0.1:8545 \
//   --broadcast \
//   -vvvv
