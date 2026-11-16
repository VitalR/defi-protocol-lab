// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IPool } from "src/lending/interfaces/IPool.sol";
import { IPoolAddressProvider } from "src/lending/interfaces/IPoolAddressProvider.sol";

import { DecimalMath } from "src/common/math/DecimalMath.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
import { StakeToken } from "src/lending/safety/StakeToken.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";

contract UmbrellaCore is Ownable2Step, ReentrancyGuard {
    error ZeroAddress();
    error InvalidDependency();
    error StakeTokenAlreadyInitialized();
    error StakeTokenNotInitialized();
    error NoDeficit();
    error InvalidSlashAmount();
    error NoATokensReceived();
    error UnexpectedCoverage();
    error InvalidDeficitBackstop(address actual);
    error CoverageExceedsAvailableDeficit(uint256 expectedCoverage, uint256 deficit);
    error SlashExceedsCapacity(uint256 requested, uint256 maximum);

    event StakeTokenInitialized(address indexed stakeToken);
    event DeficitCovered(
        address indexed executor, uint256 stataSlashed, uint256 scaledATokensBurned, uint256 assetsCovered
    );

    IPoolAddressProvider public immutable ADDRESSES_PROVIDER;

    IERC20 public immutable UNDERLYING;
    ScaledSupplyToken public immutable A_TOKEN;
    StaticAToken public immutable STATIC_TOKEN;

    StakeToken public STAKE_TOKEN;

    constructor(address admin, IPoolAddressProvider provider, IERC20 underlying, StaticAToken staticToken)
        Ownable(admin)
    {
        if (
            admin == address(0) || address(provider) == address(0) || address(underlying) == address(0)
                || address(staticToken) == address(0)
        ) revert ZeroAddress();

        if (
            address(provider).code.length == 0 || address(underlying).code.length == 0
                || address(staticToken).code.length == 0
        ) revert InvalidDependency();

        address poolAddress = provider.getPool();

        if (poolAddress == address(0)) {
            revert InvalidDependency();
        }

        if (address(staticToken.POOL()) != poolAddress || staticToken.asset() != address(underlying)) {
            revert InvalidDependency();
        }

        ADDRESSES_PROVIDER = provider;
        UNDERLYING = underlying;
        STATIC_TOKEN = staticToken;
        A_TOKEN = staticToken.A_TOKEN();

        DataTypes.ReserveData memory reserve = IPool(poolAddress).getReserveData(address(underlying));

        if (!reserve.initialized || reserve.supplyToken != address(A_TOKEN)) {
            revert InvalidDependency();
        }
    }

    function initializeStakeToken(StakeToken stakeToken) external onlyOwner {
        if (address(STAKE_TOKEN) != address(0)) {
            revert StakeTokenAlreadyInitialized();
        }

        if (address(stakeToken).code.length == 0) {
            revert InvalidDependency();
        }

        if (stakeToken.asset() != address(STATIC_TOKEN) || stakeToken.UMBRELLA_CORE() != address(this)) {
            revert InvalidDependency();
        }

        STAKE_TOKEN = stakeToken;

        emit StakeTokenInitialized(address(stakeToken));
    }

    function coverDeficit(uint256 stataSharesToSlash) external nonReentrant returns (uint256 covered) {
        // 1. Require STAKE_TOKEN initialized.
        require(address(STAKE_TOKEN) != address(0), StakeTokenNotInitialized());

        // 2. Validate Pool.deficitBackstop == address(this).
        IPool pool = POOL();
        if (pool.deficitBackstop() != address(this)) revert InvalidDeficitBackstop(pool.deficitBackstop());

        // 3. Read reserve deficit and require > 0.
        DataTypes.ReserveData memory reserve = pool.getReserveData(address(UNDERLYING));
        require(reserve.state.deficit > 0, NoDeficit());

        // 4. Validate stataSharesToSlash > 0.
        require(stataSharesToSlash > 0, InvalidSlashAmount());

        // 5. Snapshot A_TOKEN.scaledBalanceOf(address(this)).
        uint256 scaledBefore = A_TOKEN.scaledBalanceOf(address(this));

        // 6. STAKE_TOKEN.slash(stataSharesToSlash).
        STAKE_TOKEN.slash(stataSharesToSlash);

        // 7. STATIC_TOKEN.redeemATokens(
        //        stataSharesToSlash,
        //        address(this),
        //        address(this)
        //    );
        uint256 aTokensReceived = STATIC_TOKEN.redeemATokens(stataSharesToSlash, address(this), address(this));

        require(aTokensReceived > 0, NoATokensReceived());

        // 8. Calculate newly received scaled aUSDC.
        uint256 scaledAfter = A_TOKEN.scaledBalanceOf(address(this));

        uint256 receivedScaled = scaledAfter - scaledBefore;

        // 9. POOL.coverDeficit(UNDERLYING, receivedScaled).
        covered = pool.coverDeficit(address(UNDERLYING), receivedScaled);

        // 10. Verify accounting and emit event.
        if (A_TOKEN.scaledBalanceOf(address(this)) != scaledBefore) {
            revert UnexpectedCoverage();
        }

        emit DeficitCovered(msg.sender, stataSharesToSlash, receivedScaled, covered);
    }

    /// @notice Returns the current deficit and staking slash capacity.
    /// @dev maxSlashableStata is denominated in stataUSDC shares.
    ///      It is NOT capped by the deficit's USDC-equivalent value.
    ///      Call previewCoverage() to validate a proposed slash amount.
    function getCoverageCapacity() external view returns (uint256 deficit, uint256 maxSlashableStata) {
        if (address(STAKE_TOKEN) == address(0)) {
            return (0, 0);
        }

        IPool pool = POOL();

        if (pool.deficitBackstop() != address(this)) {
            return (0, 0);
        }

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(UNDERLYING));

        deficit = reserve.state.deficit;

        if (deficit == 0) {
            return (0, 0);
        }

        maxSlashableStata = STAKE_TOKEN.maxSlashableAssets();
    }

    function previewCoverage(uint256 stataSharesToSlash) external view returns (uint256 expectedCovered) {
        if (address(STAKE_TOKEN) == address(0)) {
            revert StakeTokenNotInitialized();
        }

        if (stataSharesToSlash == 0) {
            revert InvalidSlashAmount();
        }

        IPool pool = POOL();

        address backstop = pool.deficitBackstop();

        if (backstop != address(this)) {
            revert InvalidDeficitBackstop(backstop);
        }

        uint256 deficit = pool.getReserveData(address(UNDERLYING)).state.deficit;

        if (deficit == 0) {
            revert NoDeficit();
        }

        uint256 maximum = STAKE_TOKEN.maxSlashableAssets();

        if (stataSharesToSlash > maximum) {
            revert SlashExceedsCapacity(stataSharesToSlash, maximum);
        }

        // stataUSDC shares -> nominal aUSDC.
        uint256 nominalATokens = STATIC_TOKEN.previewRedeem(stataSharesToSlash);

        if (nominalATokens == 0) {
            revert NoATokensReceived();
        }

        // Use current preview index, not stored liquidityIndex.
        uint256 index = pool.currentLiquidityIndex(address(UNDERLYING));

        // Reproduce ScaledSupplyToken.transfer() rounding.
        uint256 scaledToTransfer = Math.mulDiv(nominalATokens, DecimalMath.WAD, index, Math.Rounding.Ceil);

        // The wrapper must own enough scaled aUSDC.
        if (scaledToTransfer > A_TOKEN.scaledBalanceOf(address(STATIC_TOKEN))) {
            revert InvalidDependency();
        }

        uint256 scaledSupply = A_TOKEN.scaledTotalSupply();

        uint256 claimsBefore = Math.mulDiv(scaledSupply, index, DecimalMath.WAD, Math.Rounding.Floor);

        uint256 claimsAfter = Math.mulDiv(scaledSupply - scaledToTransfer, index, DecimalMath.WAD, Math.Rounding.Floor);

        expectedCovered = claimsBefore - claimsAfter;

        if (expectedCovered == 0) {
            revert NoATokensReceived();
        }

        if (expectedCovered > deficit) {
            revert CoverageExceedsAvailableDeficit(expectedCovered, deficit);
        }
    }

    function POOL() public view returns (IPool) {
        return IPool(ADDRESSES_PROVIDER.getPool());
    }
}
