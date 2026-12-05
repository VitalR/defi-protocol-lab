// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";

import { IPool } from "src/lending/interfaces/IPool.sol";
import { DecimalMath } from "src/common/math/DecimalMath.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";

/// @title ConfiguratorLogic
/// @notice Implements reserve provisioning for PoolConfigurator.
library ConfiguratorLogic {
    error InvalidUnderlying(address asset);
    error UnsupportedAssetDecimals(uint8 assetDecimals);

    /// @notice Deploys reserve tokens and registers them in the Pool.
    /// @param pool The Pool that owns the reserve.
    /// @param asset The underlying reserve asset.
    function executeInitReserve(IPool pool, address asset) internal {
        require(asset.code.length > 0, InvalidUnderlying(asset));

        uint8 assetDecimals = IERC20Metadata(asset).decimals();

        require(assetDecimals <= DecimalMath.WAD_DECIMALS, UnsupportedAssetDecimals(assetDecimals));

        string memory assetSymbol = IERC20Metadata(asset).symbol();

        ScaledSupplyToken supplyToken = new ScaledSupplyToken(
            address(pool),
            asset,
            string.concat("Indexed Supply ", assetSymbol),
            string.concat("a", assetSymbol),
            assetDecimals
        );

        ScaledDebtToken debtToken = new ScaledDebtToken(
            address(pool),
            asset,
            string.concat("Variable Debt ", assetSymbol),
            string.concat("vd", assetSymbol),
            assetDecimals
        );

        pool.initReserve(asset, address(supplyToken), address(debtToken));
    }
}
