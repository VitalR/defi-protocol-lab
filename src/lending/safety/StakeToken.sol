// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC20, IERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC4626 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { StaticAToken } from "src/lending/safety/StaticAToken.sol";
import { TokenTransfer } from "src/common/token/TokenTransfer.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";

contract StakeToken is ERC4626, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error ZeroStake();
    error CooldownNotActive();
    error InsufficientCooldownShares();
    error OnlyUmbrellaCore();
    error SlashExceedsLimit(uint256 requested, uint256 maximum);

    event CooldownActivated(address indexed user, uint256 shares, uint40 end);
    event Slashed(uint256 assets, uint256 remainingAssets);

    address public immutable UMBRELLA_CORE;

    uint256 public immutable MIN_ASSETS_REMAINING;

    uint256 private _accountedAssets;

    uint40 public constant COOLDOWN_SECONDS = 20 days;
    uint40 public constant UNSTAKE_WINDOW = 2 days;

    struct Cooldown {
        uint256 shares;
        uint40 end;
    }

    mapping(address => Cooldown) private _cooldowns;

    modifier onlyUmbrellaCore() {
        if (msg.sender != UMBRELLA_CORE) {
            revert OnlyUmbrellaCore();
        }
        _;
    }

    constructor(IERC20 underlying, address umbrella, uint256 minAssets)
        ERC20("Stake USDC", "stkUSDC")
        ERC4626(underlying)
    {
        require(address(underlying) != address(0) && address(umbrella) != address(0), ZeroAddress());

        UMBRELLA_CORE = umbrella;
        MIN_ASSETS_REMAINING = minAssets; // 100e6; could be zero.
    }

    function slash(uint256 assets) external nonReentrant onlyUmbrellaCore returns (uint256) {
        uint256 maximum = maxSlashableAssets();

        if (assets == 0 || assets > maximum) {
            revert SlashExceedsLimit(assets, maximum);
        }

        _accountedAssets -= assets;

        IERC20(asset()).safeTransfer(UMBRELLA_CORE, assets);

        emit Slashed(assets, _accountedAssets);

        return assets;
    }

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override nonReentrant {
        super._deposit(caller, receiver, assets, shares);

        _accountedAssets += assets;
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
        nonReentrant
    {
        Cooldown storage cd = _cooldowns[owner];

        if (block.timestamp < cd.end || block.timestamp >= uint256(cd.end) + UNSTAKE_WINDOW || cd.end == 0) {
            revert CooldownNotActive();
        }

        if (shares > cd.shares) {
            revert InsufficientCooldownShares();
        }

        cd.shares -= shares;

        _accountedAssets -= assets;

        super._withdraw(caller, receiver, owner, assets, shares);
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);

        if (from != address(0) && from != to) {
            Cooldown storage cd = _cooldowns[from];

            uint256 currentBalance = balanceOf(from);

            if (cd.shares > currentBalance) {
                cd.shares = currentBalance;
            }
        }
    }

    function cooldown() external {
        uint256 shares = balanceOf(msg.sender);

        if (shares == 0) revert ZeroStake();

        uint40 end = uint40(block.timestamp + COOLDOWN_SECONDS);

        _cooldowns[msg.sender] = Cooldown({ shares: shares, end: end });

        emit CooldownActivated(msg.sender, shares, end);
    }

    function getCooldown(address user) external view returns (Cooldown memory) {
        return _cooldowns[user];
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        Cooldown memory cd = _cooldowns[owner];

        if (cd.end == 0 || block.timestamp < cd.end || block.timestamp >= uint256(cd.end) + UNSTAKE_WINDOW) {
            return 0;
        }

        return Math.min(super.maxRedeem(owner), cd.shares);
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        return previewRedeem(maxRedeem(owner));
    }

    function maxSlashableAssets() public view returns (uint256) {
        uint256 assets = totalAssets();

        return assets > MIN_ASSETS_REMAINING ? assets - MIN_ASSETS_REMAINING : 0;
    }

    function totalAssets() public view override returns (uint256) {
        return _accountedAssets;
    }
}
