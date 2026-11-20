// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC20, IERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC4626 } from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { StakeToken } from "src/lending/safety/StakeToken.sol";
import { TokenTransfer } from "src/common/token/TokenTransfer.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";

contract RewardsController is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error InvalidDependency();
    error OnlyStakeToken(address caller);
    error InvalidRewardAmount();
    error InvalidDuration();
    error RewardScheduleActive();
    error InsufficientRewardFunding(uint256 expected, uint256 received);
    error InvalidReceiver();

    event RewardScheduleStarted(uint256 fundedAmount, uint256 rewardRate, uint256 periodFinish);
    event RewardsClaimed(address indexed user, address indexed receiver, uint256 amount);

    IERC20 public immutable REWARD_TOKEN;
    IERC20 public immutable STAKE_TOKEN;

    uint256 public constant PRECISION = 1e27;

    uint256 public rewardRate;
    uint256 public periodFinish;
    uint256 public lastUpdateTime;
    uint256 public rewardPerTokenStored;

    mapping(address => uint256) public userRewardPerTokenPaid;

    mapping(address => uint256) public accruedRewards;

    constructor(address admin, IERC20 rewardToken, IERC20 stakeToken) Ownable(admin) {
        if (admin == address(0) || address(rewardToken) == address(0) || address(stakeToken) == address(0)) {
            revert ZeroAddress();
        }

        if (
            address(rewardToken).code.length == 0 || address(stakeToken).code.length == 0
                || address(rewardToken) == address(stakeToken)
        ) revert InvalidDependency();

        REWARD_TOKEN = rewardToken;
        STAKE_TOKEN = stakeToken;
    }

    function notifyRewardAmount(uint256 amount, uint256 duration) external onlyOwner nonReentrant {
        if (amount == 0) revert InvalidRewardAmount();
        if (duration == 0) revert InvalidDuration();

        if (block.timestamp < periodFinish) {
            revert RewardScheduleActive();
        }

        // Settle previous global emission before changing the rate.
        rewardPerTokenStored = rewardPerToken();

        uint256 balanceBefore = REWARD_TOKEN.balanceOf(address(this));

        REWARD_TOKEN.safeTransferFrom(msg.sender, address(this), amount);

        uint256 received = REWARD_TOKEN.balanceOf(address(this)) - balanceBefore;

        if (received != amount) {
            revert InsufficientRewardFunding(amount, received);
        }

        uint256 newRate = amount / duration;

        if (newRate == 0) {
            revert InvalidRewardAmount();
        }

        rewardRate = newRate;
        lastUpdateTime = block.timestamp;
        periodFinish = block.timestamp + duration;

        emit RewardScheduleStarted(amount, newRate, periodFinish);
    }

    function handleAction(address user, uint256 balanceBefore, uint256 totalSupplyBefore) external {
        if (msg.sender != address(STAKE_TOKEN)) {
            revert OnlyStakeToken(msg.sender);
        }

        _checkpoint(user, balanceBefore, totalSupplyBefore);
    }

    function claimRewards(address receiver) external nonReentrant returns (uint256 amount) {
        if (receiver == address(0)) revert InvalidReceiver();

        address user = msg.sender;

        _checkpoint(user, STAKE_TOKEN.balanceOf(user), STAKE_TOKEN.totalSupply());

        amount = accruedRewards[user];

        if (amount == 0) {
            return 0;
        }

        accruedRewards[user] = 0;

        REWARD_TOKEN.safeTransfer(receiver, amount);

        emit RewardsClaimed(user, receiver, amount);
    }

    function rewardPerToken() public view returns (uint256) {
        uint256 supply = STAKE_TOKEN.totalSupply();

        if (supply == 0) {
            return rewardPerTokenStored;
        }

        uint256 applicableTime = lastTimeRewardApplicable();

        if (applicableTime <= lastUpdateTime) {
            return rewardPerTokenStored;
        }

        uint256 elapsed = applicableTime - lastUpdateTime;

        uint256 emitted = elapsed * rewardRate;

        return rewardPerTokenStored + Math.mulDiv(emitted, PRECISION, supply, Math.Rounding.Floor);
    }

    function earned(address user) public view returns (uint256) {
        uint256 indexDelta = rewardPerToken() - userRewardPerTokenPaid[user];

        uint256 pending = Math.mulDiv(STAKE_TOKEN.balanceOf(user), indexDelta, PRECISION, Math.Rounding.Floor);

        return accruedRewards[user] + pending;
    }

    function lastTimeRewardApplicable() public view returns (uint256) {
        return Math.min(block.timestamp, periodFinish);
    }

    function _checkpoint(address user, uint256 balanceBefore, uint256 supplyBefore) internal {
        uint256 applicableTime = lastTimeRewardApplicable();
        uint256 updatedIndex = rewardPerTokenStored;

        if (supplyBefore != 0 && applicableTime > lastUpdateTime) {
            uint256 emitted = (applicableTime - lastUpdateTime) * rewardRate;

            updatedIndex += Math.mulDiv(emitted, PRECISION, supplyBefore, Math.Rounding.Floor);
        }

        rewardPerTokenStored = updatedIndex;
        lastUpdateTime = applicableTime;

        uint256 pending =
            Math.mulDiv(balanceBefore, updatedIndex - userRewardPerTokenPaid[user], PRECISION, Math.Rounding.Floor);

        accruedRewards[user] += pending;
        userRewardPerTokenPaid[user] = updatedIndex;
    }
}
