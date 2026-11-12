// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC20, IERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC4626, SafeERC20 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IPool } from "src/lending/interfaces/IPool.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { TokenTransfer } from "src/common/token/TokenTransfer.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";

contract StaticAToken is ERC4626, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error ZeroAmount();
    error InvalidAToken(address aToken);
    error InvalidPool(address pool);

    event RedeemATokens(
        address indexed sender, address indexed receiver, address indexed owner, uint256 assets, uint256 shares
    );

    IERC20 public immutable UNDERLYING;
    IPool public immutable POOL;
    ScaledSupplyToken public immutable A_TOKEN;

    constructor(IERC20 underlying, IPool pool, ScaledSupplyToken aToken)
        ERC20("Static USDC", "stataUSDC")
        ERC4626(underlying)
    {
        require(
            address(underlying) != address(0) && address(pool) != address(0) && address(aToken) != address(0),
            ZeroAddress()
        );

        require(address(pool).code.length > 0, InvalidPool(address(pool)));

        DataTypes.ReserveData memory reserve = pool.getReserveData(address(underlying));

        require(
            reserve.supplyToken == address(aToken) && aToken.POOL() == address(pool)
                && aToken.UNDERLYING_ASSET() == address(underlying),
            InvalidAToken(address(aToken))
        );

        UNDERLYING = underlying;
        POOL = pool;
        A_TOKEN = aToken;

        // Allow Pool to pull USDC from this wrapper.
        underlying.forceApprove(address(pool), type(uint256).max);
    }

    // User USDC
    //     ↓
    // StaticAToken receives USDC
    //     ↓
    // Pool.supply(USDC, assets, StaticAToken)
    //     ↓
    // aUSDC minted to StaticAToken
    //     ↓
    // StaticAToken mints stataUSDC to receiver
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override nonReentrant {
        // 1. Receive USDC from caller.
        IERC20(asset()).safeTransferFrom(caller, address(this), assets);

        // 2. Supply USDC into the lending Pool.
        POOL.supply(asset(), assets, address(this));

        // 3. Mint static shares.
        _mint(receiver, shares);

        emit Deposit(caller, receiver, assets, shares);
    }

    // User burns stataUSDC
    //     ↓
    // StaticAToken calls Pool.withdraw()
    //     ↓
    // Pool burns StaticAToken's aUSDC shares
    //     ↓
    // USDC transferred to StaticAToken
    //     ↓
    // StaticAToken transfers USDC to receiver
    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
        nonReentrant
    {
        // Respect delegated withdrawal authorization.
        if (caller != owner) {
            _spendAllowance(owner, caller, shares);
        }

        _burn(owner, shares);

        // Pool.withdraw executes on behalf of StaticAToken.
        POOL.withdraw(asset(), assets, address(this));

        IERC20(asset()).safeTransfer(receiver, assets);

        emit Withdraw(caller, receiver, owner, assets, shares);
    }

    function redeemATokens(uint256 shares, address receiver, address owner)
        external
        nonReentrant
        returns (uint256 aTokenAssets)
    {
        require(shares > 0, ZeroAmount());
        require(receiver != address(0) && owner != address(0), ZeroAddress());

        if (msg.sender != owner) {
            _spendAllowance(owner, msg.sender, shares);
        }

        // Nominal aUSDC amount corresponding to static shares.
        aTokenAssets = previewRedeem(shares);
        require(aTokenAssets > 0, ZeroAmount());

        _burn(owner, shares);

        // Transfer aUSDC, not USDC.
        IERC20(address(A_TOKEN)).safeTransfer(receiver, aTokenAssets);

        emit RedeemATokens(msg.sender, receiver, owner, aTokenAssets, shares);
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        DataTypes.ReserveData memory reserve = POOL.getReserveData(asset());

        if (reserve.configuration.paused) return 0;

        uint256 ownerShares = balanceOf(owner);
        uint256 cash = POOL.availableLiquidity(asset());

        return Math.min(ownerShares, convertToShares(cash));
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        DataTypes.ReserveData memory reserve = POOL.getReserveData(asset());

        if (reserve.configuration.paused) return 0;

        return Math.min(convertToAssets(balanceOf(owner)), POOL.availableLiquidity(asset()));
    }

    function asset() public view override returns (address) {
        return address(UNDERLYING);
    }

    function totalAssets() public view override returns (uint256) {
        return A_TOKEN.balanceOf(address(this));
    }
}
