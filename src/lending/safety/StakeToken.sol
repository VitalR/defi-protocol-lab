// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC20, IERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC4626 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IPoolAddressProvider } from "src/lending/interfaces/IPoolAddressProvider.sol";
import { IRewardsController } from "src/lending/interfaces/IRewardsController.sol";

contract StakeToken is ERC4626, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error InvalidDependency();
    error ZeroStake();
    error CooldownNotActive();
    error InsufficientCooldownShares();
    error OnlyUmbrellaCore();
    error OnlyConfigurator();
    error SlashExceedsLimit(uint256 requested, uint256 maximum);
    error RewardsControllerAlreadyInitialized();
    error InvalidRescueToken();
    error InvalidRescueReceiver();
    error RescueExceedsAvailable(uint256 requested, uint256 maximum);

    event CooldownActivated(address indexed user, uint256 shares, uint40 end);
    event Slashed(uint256 assets, uint256 remainingAssets);
    event RewardsControllerInitialized(address indexed controller);
    event TokensRescued(address indexed token, address indexed receiver, uint256 amount);

    IPoolAddressProvider public immutable ADDRESSES_PROVIDER;

    address public immutable UMBRELLA_CORE;

    uint256 public immutable MIN_ASSETS_REMAINING;

    IRewardsController public REWARDS_CONTROLLER;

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

    modifier onlyConfigurator() {
        require(msg.sender == address(ADDRESSES_PROVIDER.getPoolConfigurator()), OnlyConfigurator());
        _;
    }

    constructor(IERC20 underlying, address umbrella, uint256 minAssets, IPoolAddressProvider provider)
        ERC20("Stake USDC", "stkUSDC")
        ERC4626(underlying)
    {
        require(
            address(underlying) != address(0) && address(umbrella) != address(0) && address(provider) != address(0),
            ZeroAddress()
        );

        if (
            address(underlying).code.length == 0 || address(umbrella).code.length == 0
                || address(provider).code.length == 0
        ) revert InvalidDependency();

        ADDRESSES_PROVIDER = provider;
        UMBRELLA_CORE = umbrella;
        MIN_ASSETS_REMAINING = minAssets; // 100e6; could be zero.
    }

    function initializeRewardsController(address controller) external onlyConfigurator {
        if (address(REWARDS_CONTROLLER) != address(0)) {
            revert RewardsControllerAlreadyInitialized();
        }

        if (controller == address(0)) revert ZeroAddress();

        if (controller.code.length == 0) {
            revert InvalidDependency();
        }

        if (address(IRewardsController(controller).STAKE_TOKEN()) != address(this)) {
            revert InvalidDependency();
        }

        REWARDS_CONTROLLER = IRewardsController(controller);

        emit RewardsControllerInitialized(controller);
    }

    function slash(uint256 assets) external nonReentrant onlyUmbrellaCore returns (uint256) {
        uint256 maximum = maxSlashableAssets();

        if (assets == 0 || assets > maximum) {
            revert SlashExceedsLimit(assets, maximum);
        }

        // Settle historical emission using old backing.
        _checkpointGlobalRewards();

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

        // Settle old emission before reducing backing.
        _checkpointGlobalRewards();

        _accountedAssets -= assets;

        super._withdraw(caller, receiver, owner, assets, shares);
    }

    function _update(address from, address to, uint256 value) internal override {
        address controller = address(REWARDS_CONTROLLER);

        if (controller != address(0) && value > 0) {
            uint256 supplyBefore = totalSupply();

            if (from != address(0)) {
                IRewardsController(controller).handleAction(from, balanceOf(from), supplyBefore);
            }

            if (to != address(0) && to != from) {
                IRewardsController(controller).handleAction(to, balanceOf(to), supplyBefore);
            }
        }

        super._update(from, to, value);

        // Existing cooldown accounting remains unchanged.
        if (from != address(0) && from != to) {
            Cooldown storage cd = _cooldowns[from];

            uint256 currentBalance = balanceOf(from);

            if (cd.shares > currentBalance) {
                cd.shares = currentBalance;
            }
        }
    }

    function _checkpointGlobalRewards() internal {
        address controller = address(REWARDS_CONTROLLER);

        if (controller != address(0)) {
            IRewardsController(controller).checkpointGlobal(totalAssets(), totalSupply());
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

    function rescueToken(address token, address receiver, uint256 amount) external onlyConfigurator nonReentrant {
        if (receiver == address(0)) {
            revert InvalidRescueReceiver();
        }

        uint256 maximum = maxRescue(token);

        if (amount > maximum) {
            revert RescueExceedsAvailable(amount, maximum);
        }

        IERC20(token).safeTransfer(receiver, amount);

        emit TokensRescued(token, receiver, amount);
    }

    function maxRescue(address token) public view returns (uint256) {
        if (token == address(0) || token == address(this) || token.code.length == 0) {
            revert InvalidRescueToken();
        }

        uint256 balance = IERC20(token).balanceOf(address(this));

        if (token == asset()) {
            uint256 accounted = totalAssets();

            return balance > accounted ? balance - accounted : 0;
        }

        return balance;
    }
}
