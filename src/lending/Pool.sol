// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20Metadata } from "@openzeppelin/contracts/interfaces/IERC20Metadata.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import { IPoolAddressProvider } from "src/lending/interfaces/IPoolAddressProvider.sol";
import { IIndexProvider } from "src/lending/interfaces/IIndexProvider.sol";
import { IAssetOracle } from "src/lending/interfaces/IAssetOracle.sol";
import { AccountDataLogic } from "src/lending/libraries/AccountDataLogic.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { LiquidationMath } from "src/lending/libraries/LiquidationMath.sol";
import { DecimalMath, Math } from "src/common/math/DecimalMath.sol";
import { TokenTransfer } from "src/common/token/TokenTransfer.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { PoolConfigurator } from "src/lending/PoolConfigurator.sol";
import { PoolStorage } from "src/lending/PoolStorage.sol";
import { ReserveLogic } from "src/lending/libraries/ReserveLogic.sol";

contract Pool is ReentrancyGuard, PoolStorage {
    using TokenTransfer for IERC20Metadata;
    using ReserveLogic for DataTypes.ReserveData;

    error ZeroAddress();
    error ZeroAmount();
    error InvalidAddressProvider(address addressProvider);
    error InvalidConfigurator(address configurator);
    error InvalidUnderlying(address asset);
    error OnlyConfigurator(address caller);
    error UnsupportedAsset(address asset);
    error UnsupportedAssetDecimals(uint8 assetDecimals);
    error ReserveAlreadyInitialized(address asset);
    error ReserveNotInitialized(address asset);
    error SupplyTooSmall(uint256 amount);
    error InvalidTimestamp(uint256 timestamp, uint256 lastUpdateTimestamp);
    error WithdrawExceedsSupply(uint256 requested, uint256 available);
    error InsufficientLiquidity(uint256 requested, uint256 available);
    error InvalidParams();
    error InsufficientCollateral(uint256 debtValueWad, uint256 liquidationCapacityWad);
    error CollateralNotEnabled(address asset);
    error NoSupplyPosition(address user, address asset);
    error PriceOracleNotConfigured();
    error BorrowingDisabled(address asset);
    error BorrowExceedsCapacity(uint256 debtValueWad, uint256 borrowCapacityWad);
    error OnlySupplyToken(address caller);
    error NoDebtPosition(address user, address asset);
    error RepayTooSmall(uint256 amount);
    error PositionNotLiquidatable(uint256 healthFactor);
    error TreasuryNotConfigured();
    error SupplyCapExceeded(address asset, uint256 cap, uint256 currentSupply, uint256 requested);
    error BorrowCapExceeded(address asset, uint256 cap, uint256 projectedDebt);
    error ReserveFrozen(address asset);
    error ReservePaused(address asset);
    error OnlyDeficitBackstop(address caller);
    error DeficitNotFound(address asset);
    error CoverageExceedsDeficit(uint256 requested, uint256 available);
    error CoverageTooSmall();
    error InvalidSupplyToken(address token);
    error InvalidDebtToken(address token);

    event ReserveInitialized(
        address indexed asset, address indexed supplyToken, address indexed debtToken, uint8 decimals
    );
    event ReserveConfigured(
        address indexed asset, uint256 ltvWad, uint256 liquidationThresholdWad, bool borrowingEnabled
    );
    event ReserveCapsUpdated(address indexed asset, uint256 supplyCap, uint256 borrowCap);
    event ReserveFreezeUpdated(address indexed asset, bool frozen);
    event ReservePauseUpdated(address indexed asset, bool paused);

    event Supplied(
        address indexed asset,
        address indexed caller,
        address indexed onBehalfOf,
        uint256 actualAmount,
        uint256 scaledAmount
    );
    event Withdrawn(
        address indexed asset, address indexed user, address indexed to, uint256 actualAmount, uint256 scaledAmount
    );
    event Borrowed(
        address indexed asset, address indexed caller, address indexed onBehalfOf, uint256 amount, uint256 scaledAmount
    );
    event Repaid(
        address indexed asset, address indexed payer, address indexed onBehalfOf, uint256 amount, uint256 scaledAmount
    );
    event LiquidationCall(
        address indexed collateralAsset,
        address indexed debtAsset,
        address indexed user,
        uint256 debtRepaid,
        uint256 collateralSeized,
        address liquidator,
        bool receiveSupplyToken
    );
    event MintedToTreasury(address indexed asset, address indexed treasury, uint256 actualAmount, uint256 scaledAmount);
    event UserCollateralUsageChanged(address indexed user, address indexed asset, bool enabled);
    event DeficitCreated(address indexed asset, address indexed user, uint256 amount);
    event DeficitCovered(address indexed asset, address indexed backstop, uint256 amount, uint256 scaledSharesBurned);
    event DeficitBackstopUpdated(address indexed previous, address indexed current);

    uint256 public constant BASE_RATE = ReserveLogic.BASE_RATE;
    uint256 public constant SLOPE1 = ReserveLogic.SLOPE1;
    uint256 public constant SLOPE2 = ReserveLogic.SLOPE2;
    uint256 public constant OPTIMAL_UTILIZATION = ReserveLogic.OPTIMAL_UTILIZATION;
    uint256 public constant DEFAULT_RESERVE_FACTOR = ReserveLogic.DEFAULT_RESERVE_FACTOR;
    uint256 public constant SECONDS_PER_YEAR = ReserveLogic.SECONDS_PER_YEAR;

    uint256 public constant DEFAULT_CLOSE_FACTOR_WAD = 0.5e18;
    uint256 public constant MAX_CLOSE_FACTOR_WAD = 1e18;
    uint256 public constant CLOSE_FACTOR_HF_THRESHOLD = 0.95e18;

    IPoolAddressProvider public immutable override ADDRESSES_PROVIDER;

    modifier onlyConfigurator() {
        require(msg.sender == ADDRESSES_PROVIDER.getPoolConfigurator(), OnlyConfigurator(msg.sender));
        _;
    }

    constructor(address addressProvider) {
        require(addressProvider != address(0), ZeroAddress());

        require(addressProvider.code.length > 0, InvalidAddressProvider(addressProvider));

        ADDRESSES_PROVIDER = IPoolAddressProvider(addressProvider);
    }

    function initReserve(address asset, address supplyToken, address debtToken) external onlyConfigurator {
        require(asset != address(0), ZeroAddress());
        require(asset.code.length > 0, InvalidUnderlying(asset));

        DataTypes.ReserveData storage reserve = _reserves[asset];

        require(!reserve.initialized, ReserveAlreadyInitialized(asset));

        uint8 assetDecimals = IERC20Metadata(asset).decimals();

        require(assetDecimals <= DecimalMath.WAD_DECIMALS, UnsupportedAssetDecimals(assetDecimals));

        require(supplyToken != address(0) && supplyToken.code.length > 0, InvalidSupplyToken(supplyToken));

        require(debtToken != address(0) && debtToken.code.length > 0, InvalidDebtToken(debtToken));

        require(
            ScaledSupplyToken(supplyToken).POOL() == address(this)
                && ScaledSupplyToken(supplyToken).UNDERLYING_ASSET() == asset
                && ScaledSupplyToken(supplyToken).decimals() == assetDecimals,
            InvalidSupplyToken(supplyToken)
        );

        require(
            ScaledDebtToken(debtToken).POOL() == address(this) && ScaledDebtToken(debtToken).UNDERLYING() == asset
                && ScaledDebtToken(debtToken).decimals() == assetDecimals,
            InvalidDebtToken(debtToken)
        );

        DataTypes.ReserveState storage state = reserve.state;

        state.borrowIndex = DecimalMath.WAD;
        state.liquidityIndex = DecimalMath.WAD;

        state.currentBorrowRate = BASE_RATE;
        state.currentLiquidityRate = 0;

        state.reserveFactor = DEFAULT_RESERVE_FACTOR;
        state.lastUpdateTimestamp = block.timestamp;

        reserve.supplyToken = supplyToken;
        reserve.debtToken = debtToken;
        reserve.decimals = assetDecimals;
        reserve.initialized = true;

        _reservesList.push(asset);

        emit ReserveInitialized(asset, supplyToken, debtToken, assetDecimals);
    }

    function configureReserve(
        address asset,
        uint256 ltvWad,
        uint256 liquidationThresholdWad,
        uint256 liquidationBonusWad,
        bool borrowingEnabled
    ) external onlyConfigurator {
        require(asset != address(0), ZeroAddress());

        require(asset.code.length > 0, InvalidUnderlying(asset));

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(ltvWad <= liquidationThresholdWad && liquidationThresholdWad <= DecimalMath.WAD, InvalidParams());
        if (liquidationThresholdWad > 0) require(liquidationBonusWad > DecimalMath.WAD, InvalidParams());
        require(
            Math.mulDiv(liquidationThresholdWad, liquidationBonusWad, DecimalMath.WAD, Math.Rounding.Ceil)
                <= DecimalMath.WAD,
            InvalidParams()
        );

        DataTypes.ReserveConfiguration storage config = reserve.configuration;

        config.ltvWad = ltvWad;
        config.liquidationThresholdWad = liquidationThresholdWad;
        config.liquidationBonusWad = liquidationBonusWad;
        config.borrowingEnabled = borrowingEnabled;

        emit ReserveConfigured(asset, config.ltvWad, config.liquidationThresholdWad, config.borrowingEnabled);
    }

    function setReserveCaps(address asset, uint256 supplyCap, uint256 borrowCap) external onlyConfigurator {
        require(asset != address(0), ZeroAddress());
        require(asset.code.length > 0, InvalidUnderlying(asset));

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);
        DataTypes.ReserveConfiguration storage config = reserve.configuration;

        config.supplyCap = supplyCap;
        config.borrowCap = borrowCap;

        emit ReserveCapsUpdated(asset, supplyCap, borrowCap);
    }

    function setReserveFreeze(address asset, bool frozen) external onlyConfigurator {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        reserve.configuration.frozen = frozen;

        emit ReserveFreezeUpdated(asset, frozen);
    }

    function setReservePause(address asset, bool paused) external onlyConfigurator {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        reserve.configuration.paused = paused;

        emit ReservePauseUpdated(asset, paused);
    }

    function setDeficitBackstop(address newBackstop) external onlyConfigurator {
        require(newBackstop != address(0), ZeroAddress());

        address previous = deficitBackstop;
        deficitBackstop = newBackstop;

        emit DeficitBackstopUpdated(previous, newBackstop);
    }

    function coverDeficit(address asset, uint256 scaledShares) external nonReentrant returns (uint256 covered) {
        require(msg.sender == deficitBackstop, OnlyDeficitBackstop(msg.sender));
        require(asset != address(0), ZeroAddress());
        require(scaledShares > 0, ZeroAmount());

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        // Coverage remains possible when reserve is paused.
        reserve.updateState();

        uint256 deficit = reserve.state.deficit;
        require(deficit > 0, DeficitNotFound(asset));

        ScaledSupplyToken supplyToken = ScaledSupplyToken(reserve.supplyToken);

        uint256 index = reserve.state.liquidityIndex;

        uint256 scaledSupplyBefore = supplyToken.scaledTotalSupply();

        uint256 claimsBefore = Math.mulDiv(scaledSupplyBefore, index, DecimalMath.WAD, Math.Rounding.Floor);

        // Burns only the caller's own scaled aUSDC.
        supplyToken.burnScaled(msg.sender, scaledShares);

        uint256 claimsAfter = Math.mulDiv(supplyToken.scaledTotalSupply(), index, DecimalMath.WAD, Math.Rounding.Floor);

        covered = claimsBefore - claimsAfter;

        require(covered > 0, CoverageTooSmall());

        require(covered <= deficit, CoverageExceedsDeficit(covered, deficit));

        reserve.state.deficit = deficit - covered;

        emit DeficitCovered(asset, msg.sender, covered, scaledShares);
    }

    function supply(address asset, uint256 amount, address onBehalfOf) external nonReentrant {
        require(asset != address(0) && onBehalfOf != address(0), ZeroAddress());
        require(amount > 0, ZeroAmount());

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(!reserve.configuration.paused, ReservePaused(asset));
        require(!reserve.configuration.frozen, ReserveFrozen(asset));

        reserve.updateState();

        uint256 supplyCap = reserve.configuration.supplyCap;

        if (supplyCap != 0) {
            uint256 effectiveScaledSupply =
                ScaledSupplyToken(reserve.supplyToken).scaledTotalSupply() + reserve.state.accruedToTreasuryScaled;

            uint256 currentSupply =
                Math.mulDiv(effectiveScaledSupply, reserve.state.liquidityIndex, DecimalMath.WAD, Math.Rounding.Ceil);

            require(
                currentSupply <= supplyCap && amount <= supplyCap - currentSupply,
                SupplyCapExceeded(asset, supplyCap, currentSupply, amount)
            );
        }

        uint256 scaledAmount = Math.mulDiv(amount, DecimalMath.WAD, reserve.state.liquidityIndex, Math.Rounding.Floor);

        require(scaledAmount > 0, SupplyTooSmall(amount));

        IERC20Metadata(asset).pullExactTo(msg.sender, address(reserve.supplyToken), amount);

        reserve.state.availableLiquidity += amount;

        ScaledSupplyToken(reserve.supplyToken).mintScaled(onBehalfOf, scaledAmount);

        reserve.updateInterestRates();

        emit Supplied(asset, msg.sender, onBehalfOf, amount, scaledAmount);
    }

    function withdraw(address asset, uint256 amount, address to) external nonReentrant returns (uint256 withdrawn) {
        require(asset != address(0) && to != address(0), ZeroAddress());
        require(amount > 0, ZeroAmount());

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(!reserve.configuration.paused, ReservePaused(asset));

        reserve.updateState();

        ScaledSupplyToken supplyToken = ScaledSupplyToken(reserve.supplyToken);

        bool wasUsingAsCollateral = _usingAsCollateral[msg.sender][asset];

        uint256 userScaledSupply = supplyToken.scaledBalanceOf(msg.sender);
        uint256 userSupply =
            Math.mulDiv(userScaledSupply, reserve.state.liquidityIndex, DecimalMath.WAD, Math.Rounding.Floor);

        withdrawn = amount == type(uint256).max ? userSupply : amount;

        require(withdrawn > 0, ZeroAmount());
        require(withdrawn <= userSupply, WithdrawExceedsSupply(withdrawn, userSupply));
        require(
            withdrawn <= reserve.state.availableLiquidity,
            InsufficientLiquidity(withdrawn, reserve.state.availableLiquidity)
        );

        uint256 scaledAmount = withdrawn == userSupply
            ? userScaledSupply
            : Math.mulDiv(withdrawn, DecimalMath.WAD, reserve.state.liquidityIndex, Math.Rounding.Ceil);

        if (scaledAmount == userScaledSupply) {
            _setUserUseReserveAsCollateral(msg.sender, asset, false);
        }

        reserve.state.availableLiquidity -= withdrawn;

        supplyToken.burnScaled(msg.sender, scaledAmount);

        // Evaluate the remaining position after burning supply shares.
        if (wasUsingAsCollateral) {
            _validateUserHealth(msg.sender);
        }

        supplyToken.transferUnderlyingTo(to, withdrawn);

        reserve.updateInterestRates();

        emit Withdrawn(asset, msg.sender, to, withdrawn, scaledAmount);
    }

    function borrow(address asset, uint256 amount, address onBehalfOf) external nonReentrant {
        require(asset != address(0) && onBehalfOf != address(0), ZeroAddress());
        require(amount > 0, ZeroAmount());

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(!reserve.configuration.paused, ReservePaused(asset));
        require(!reserve.configuration.frozen, ReserveFrozen(asset));

        require(reserve.configuration.borrowingEnabled, BorrowingDisabled(asset));

        reserve.updateState();

        ScaledSupplyToken supplyToken = ScaledSupplyToken(reserve.supplyToken);
        ScaledDebtToken debtToken = ScaledDebtToken(reserve.debtToken);

        require(
            amount <= reserve.state.availableLiquidity, InsufficientLiquidity(amount, reserve.state.availableLiquidity)
        );

        uint256 scaledAmount = Math.mulDiv(amount, DecimalMath.WAD, reserve.state.borrowIndex, Math.Rounding.Ceil);

        uint256 borrowCap = reserve.configuration.borrowCap;

        if (borrowCap != 0) {
            uint256 projectedDebt = Math.mulDiv(
                debtToken.scaledTotalSupply() + scaledAmount,
                reserve.state.borrowIndex,
                DecimalMath.WAD,
                Math.Rounding.Ceil
            );

            require(projectedDebt <= borrowCap, BorrowCapExceeded(asset, borrowCap, projectedDebt));
        }

        reserve.state.availableLiquidity -= amount;

        debtToken.mintBorrow(msg.sender, onBehalfOf, amount, scaledAmount);

        DataTypes.AccountData memory data = getUserAccountData(onBehalfOf);

        require(
            data.debtValueWad <= data.borrowCapacityWad,
            BorrowExceedsCapacity(data.debtValueWad, data.borrowCapacityWad)
        );

        supplyToken.transferUnderlyingTo(msg.sender, amount);

        reserve.updateInterestRates();

        emit Borrowed(asset, msg.sender, onBehalfOf, amount, scaledAmount);
    }

    function repay(address asset, uint256 amount, address onBehalfOf) external nonReentrant returns (uint256 repaid) {
        require(asset != address(0) && onBehalfOf != address(0), ZeroAddress());
        require(amount > 0, ZeroAmount());

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(!reserve.configuration.paused, ReservePaused(asset));

        reserve.updateState();

        ScaledDebtToken debtToken = ScaledDebtToken(reserve.debtToken);

        uint256 userScaledDebt = debtToken.scaledBalanceOf(onBehalfOf);
        require(userScaledDebt > 0, NoDebtPosition(onBehalfOf, asset));

        uint256 userDebt = debtToken.balanceOf(onBehalfOf);

        repaid = Math.min(amount, userDebt);

        uint256 scaledAmount = repaid == userDebt
            ? userScaledDebt
            : Math.mulDiv(repaid, DecimalMath.WAD, reserve.state.borrowIndex, Math.Rounding.Floor);

        require(scaledAmount > 0, RepayTooSmall(repaid));

        IERC20Metadata(asset).pullExactTo(msg.sender, address(reserve.supplyToken), repaid);

        reserve.state.availableLiquidity += repaid;

        debtToken.burnScaled(onBehalfOf, scaledAmount);

        reserve.updateInterestRates();

        emit Repaid(asset, msg.sender, onBehalfOf, repaid, scaledAmount);
    }

    function finalizeTransfer(address asset, address from, address to) external nonReentrant {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(msg.sender == reserve.supplyToken, OnlySupplyToken(msg.sender));

        require(!reserve.configuration.paused, ReservePaused(asset));

        require(from != address(0) && to != address(0), ZeroAddress());

        if (from == to) return;

        bool wasUsingAsCollateral = _usingAsCollateral[from][asset];

        if (!wasUsingAsCollateral) return;

        ScaledSupplyToken supplyToken = ScaledSupplyToken(reserve.supplyToken);

        if (supplyToken.scaledBalanceOf(from) == 0) {
            _setUserUseReserveAsCollateral(from, asset, false);
        }

        _validateUserHealth(from);
    }

    function liquidationCall(
        address collateralAsset,
        address debtAsset,
        address user,
        uint256 debtToCover,
        bool receiveSupplyToken
    ) external nonReentrant returns (uint256 debtRepaid, uint256 collateralSeized) {
        require(collateralAsset != address(0) && debtAsset != address(0) && user != address(0), ZeroAddress());
        require(debtToCover > 0, ZeroAmount());

        DataTypes.ReserveData storage collateralReserve = _getInitializedReserve(collateralAsset);

        DataTypes.ReserveData storage debtReserve = _getInitializedReserve(debtAsset);

        require(!collateralReserve.configuration.paused, ReservePaused(collateralAsset));

        require(!debtReserve.configuration.paused, ReservePaused(debtAsset));

        debtReserve.updateState();

        if (collateralAsset != debtAsset) {
            collateralReserve.updateState();
        }

        DataTypes.LiquidationLocalVars memory vars;

        vars.userScaledDebt = ScaledDebtToken(debtReserve.debtToken).scaledBalanceOf(user);

        require(vars.userScaledDebt > 0, NoDebtPosition(user, debtAsset));

        vars.userDebt = ScaledDebtToken(debtReserve.debtToken).balanceOf(user);

        require(
            _usingAsCollateral[user][collateralAsset] && collateralReserve.configuration.liquidationThresholdWad > 0,
            CollateralNotEnabled(collateralAsset)
        );

        vars.userScaledCollateral = ScaledSupplyToken(collateralReserve.supplyToken).scaledBalanceOf(user);

        require(vars.userScaledCollateral > 0, NoSupplyPosition(user, collateralAsset));

        vars.healthFactorWad = getUserAccountData(user).healthFactorWad;

        require(vars.healthFactorWad < DecimalMath.WAD, PositionNotLiquidatable(vars.healthFactorWad));

        vars.closeFactorWad =
            vars.healthFactorWad > CLOSE_FACTOR_HF_THRESHOLD ? DEFAULT_CLOSE_FACTOR_WAD : MAX_CLOSE_FACTOR_WAD;

        vars.debtBudget = Math.min(
            debtToCover, Math.mulDiv(vars.userDebt, vars.closeFactorWad, DecimalMath.WAD, Math.Rounding.Floor)
        );

        vars.userCollateral = ScaledSupplyToken(collateralReserve.supplyToken).balanceOf(user);

        (debtRepaid, collateralSeized) =
            _calculateLiquidationAmounts(collateralAsset, debtAsset, vars.debtBudget, vars.userCollateral);

        vars.scaledDebtAmount = debtRepaid == vars.userDebt
            ? vars.userScaledDebt
            : Math.mulDiv(debtRepaid, DecimalMath.WAD, debtReserve.state.borrowIndex, Math.Rounding.Floor);

        require(vars.scaledDebtAmount > 0, RepayTooSmall(debtRepaid));

        vars.scaledCollateralAmount = collateralSeized == vars.userCollateral
            ? vars.userScaledCollateral
            : Math.mulDiv(collateralSeized, DecimalMath.WAD, collateralReserve.state.liquidityIndex, Math.Rounding.Ceil);

        IERC20Metadata(debtAsset).pullExactTo(msg.sender, debtReserve.supplyToken, debtRepaid);

        debtReserve.state.availableLiquidity += debtRepaid;

        ScaledDebtToken(debtReserve.debtToken).burnScaled(user, vars.scaledDebtAmount);

        if (receiveSupplyToken) {
            ScaledSupplyToken(collateralReserve.supplyToken)
                .transferOnLiquidation(user, msg.sender, vars.scaledCollateralAmount);
        } else {
            require(
                collateralSeized <= collateralReserve.state.availableLiquidity,
                InsufficientLiquidity(collateralSeized, collateralReserve.state.availableLiquidity)
            );

            collateralReserve.state.availableLiquidity -= collateralSeized;

            ScaledSupplyToken(collateralReserve.supplyToken).burnScaled(user, vars.scaledCollateralAmount);

            ScaledSupplyToken(collateralReserve.supplyToken).transferUnderlyingTo(msg.sender, collateralSeized);
        }

        if (ScaledSupplyToken(collateralReserve.supplyToken).scaledBalanceOf(user) == 0) {
            _setUserUseReserveAsCollateral(user, collateralAsset, false);
        }

        // Recognize residual debt only if no collateral remains.
        _recognizeBadDebtIfNoCollateral(user);

        debtReserve.updateInterestRates();

        if (collateralAsset != debtAsset) {
            collateralReserve.updateInterestRates();
        }

        emit LiquidationCall(
            collateralAsset, debtAsset, user, debtRepaid, collateralSeized, msg.sender, receiveSupplyToken
        );
    }

    function mintToTreasury(address[] calldata assets) external nonReentrant {
        address treasury = ADDRESSES_PROVIDER.getTreasury();
        require(treasury != address(0), TreasuryNotConfigured());

        for (uint256 i; i < assets.length; ++i) {
            address asset = assets[i];

            DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

            require(!reserve.configuration.paused, ReservePaused(asset));

            reserve.updateState();

            uint256 scaledAmount = reserve.state.accruedToTreasuryScaled;

            if (scaledAmount != 0) {
                uint256 actualAmount =
                    Math.mulDiv(scaledAmount, reserve.state.liquidityIndex, DecimalMath.WAD, Math.Rounding.Floor);

                reserve.state.accruedToTreasuryScaled = 0;

                ScaledSupplyToken(reserve.supplyToken).mintScaled(treasury, scaledAmount);

                emit MintedToTreasury(asset, treasury, actualAmount, scaledAmount);
            }

            reserve.updateInterestRates();
        }
    }

    function setUserUseReserveAsCollateral(address asset, bool enabled) external nonReentrant {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        require(!reserve.configuration.paused, ReservePaused(asset));

        bool wasEnabled = _usingAsCollateral[msg.sender][asset];

        _setUserUseReserveAsCollateral(msg.sender, asset, enabled);

        if (wasEnabled && !enabled) _validateUserHealth(msg.sender);
    }

    function _setUserUseReserveAsCollateral(address user, address asset, bool enabled) internal {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        if (_usingAsCollateral[user][asset] == enabled) return;

        if (enabled) {
            require(reserve.configuration.liquidationThresholdWad > 0, CollateralNotEnabled(asset));

            require(ScaledSupplyToken(reserve.supplyToken).balanceOf(user) > 0, NoSupplyPosition(user, asset));
        }

        _usingAsCollateral[user][asset] = enabled;

        emit UserCollateralUsageChanged(user, asset, enabled);
    }

    function isUsingAsCollateral(address user, address asset) external view returns (bool) {
        return _usingAsCollateral[user][asset];
    }

    function getUserAccountData(address user) public view returns (DataTypes.AccountData memory) {
        address oracle = ADDRESSES_PROVIDER.getPriceOracle();
        require(oracle != address(0), PriceOracleNotConfigured());

        return AccountDataLogic.calculateUserAccountData(
            _reserves, _reservesList, _usingAsCollateral, user, IAssetOracle(oracle)
        );
    }

    function getReserveData(address asset) external view returns (DataTypes.ReserveData memory) {
        return _getInitializedReserve(asset);
    }

    function getReservesList() external view returns (address[] memory) {
        return _reservesList;
    }

    function currentBorrowIndex(address asset) external view returns (uint256) {
        return _getInitializedReserve(asset).getNormalizedDebt();
    }

    function currentLiquidityIndex(address asset) external view returns (uint256) {
        return _getInitializedReserve(asset).getNormalizedIncome();
    }

    function availableLiquidity(address asset) public view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return reserve.state.availableLiquidity;
    }

    function totalScaledSupply(address asset) public view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return ScaledSupplyToken(reserve.supplyToken).scaledTotalSupply();
    }

    function totalScaledDebt(address asset) public view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return ScaledDebtToken(reserve.debtToken).scaledTotalSupply();
    }

    function totalSupply(address asset) public view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return Math.mulDiv(
            ScaledSupplyToken(reserve.supplyToken).scaledTotalSupply(),
            reserve.getNormalizedIncome(),
            DecimalMath.WAD,
            Math.Rounding.Floor
        );
    }

    function totalDebt(address asset) public view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return reserve.totalDebtAtIndex(reserve.getNormalizedDebt());
    }

    function utilization(address asset) public view returns (uint256) {
        uint256 debt = totalDebt(asset);

        return ReserveLogic.calculateUtilization(availableLiquidity(asset), debt);
    }

    function borrowRate(address asset) public view returns (uint256) {
        return ReserveLogic.calculateBorrowRate(utilization(asset));
    }

    function liquidityRate(address asset) public view returns (uint256) {
        uint256 borrowRateWad = borrowRate(asset);

        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        return reserve.calculateLiquidityRate(borrowRateWad);
    }

    function unaccountedCash(address asset) external view returns (uint256) {
        DataTypes.ReserveData storage reserve = _getInitializedReserve(asset);

        uint256 cash = IERC20Metadata(asset).balanceOf(address(reserve.supplyToken));

        return cash > availableLiquidity(asset) ? cash - availableLiquidity(asset) : 0;
    }

    function _recognizeBadDebtIfNoCollateral(address user) internal {
        if (_hasAnySupply(user)) return;

        for (uint256 i; i < _reservesList.length; ++i) {
            address asset = _reservesList[i];
            DataTypes.ReserveData storage reserve = _reserves[asset];

            ScaledDebtToken debtToken = ScaledDebtToken(reserve.debtToken);
            uint256 scaledDebt = debtToken.scaledBalanceOf(user);

            if (scaledDebt == 0) continue;

            reserve.updateState();

            uint256 index = reserve.state.borrowIndex;

            uint256 debtBefore = reserve.totalDebtAtIndex(index);

            debtToken.burnScaled(user, scaledDebt);

            uint256 debtAfter = reserve.totalDebtAtIndex(index);

            uint256 recognized = debtBefore - debtAfter;

            reserve.state.deficit += recognized;

            reserve.updateInterestRates();

            emit DeficitCreated(asset, user, recognized);
        }
    }

    function _getInitializedReserve(address asset) internal view returns (DataTypes.ReserveData storage reserve) {
        reserve = _reserves[asset];

        require(reserve.initialized, UnsupportedAsset(asset));
    }

    function _currentBorrowIndex(address asset) internal view returns (uint256) {
        return _getInitializedReserve(asset).getNormalizedDebt();
    }

    function _currentLiquidityIndex(address asset) internal view returns (uint256) {
        return _getInitializedReserve(asset).getNormalizedIncome();
    }

    function _hasAnySupply(address user) internal view returns (bool) {
        for (uint256 i; i < _reservesList.length; ++i) {
            DataTypes.ReserveData storage reserve = _reserves[_reservesList[i]];

            if (ScaledSupplyToken(reserve.supplyToken).scaledBalanceOf(user) != 0) {
                return true;
            }
        }

        return false;
    }

    function _hasDebt(address user) internal view returns (bool) {
        for (uint256 i; i < _reservesList.length; ++i) {
            DataTypes.ReserveData storage reserve = _reserves[_reservesList[i]];

            if (ScaledDebtToken(reserve.debtToken).scaledBalanceOf(user) > 0) {
                return true;
            }
        }

        return false;
    }

    function _validateUserHealth(address user) internal view {
        // No debt means no collateral requirement and no price dependency.
        if (!_hasDebt(user)) return;

        DataTypes.AccountData memory data = getUserAccountData(user);

        require(
            data.debtValueWad <= data.liquidationCapacityWad,
            InsufficientCollateral(data.debtValueWad, data.liquidationCapacityWad)
        );
    }

    function _calculateLiquidationAmounts(
        address collateralAsset,
        address debtAsset,
        uint256 debtBudget,
        uint256 userCollateral
    ) internal view returns (uint256 debtRepaid, uint256 collateralSeized) {
        IAssetOracle oracle = IAssetOracle(ADDRESSES_PROVIDER.getPriceOracle());

        LiquidationMath.QuoteParams memory params;

        params.debtBudget = debtBudget;
        params.collateralBalance = userCollateral;

        (params.debtPriceWad,) = oracle.getAssetPrice(debtAsset);
        (params.collateralPriceWad,) = oracle.getAssetPrice(collateralAsset);

        params.liquidationBonusWad = _reserves[collateralAsset].configuration.liquidationBonusWad;

        params.debtDecimals = _reserves[debtAsset].decimals;
        params.collateralDecimals = _reserves[collateralAsset].decimals;

        return LiquidationMath.calculateAmounts(params);
    }
}
