// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC4626 } from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { EmissionCurve } from "src/lending/safety/libraries/EmissionCurve.sol";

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
    event EmissionModeConfigured(EmissionMode mode, uint256 targetLiquidity);

    IERC20 public immutable REWARD_TOKEN;
    IERC4626 public immutable STAKE_TOKEN;

    uint256 public constant PRECISION = 1e27;

    uint256 public rewardRate;
    uint256 public periodFinish;
    uint256 public lastUpdateTime;
    uint256 public rewardPerTokenStored;

    enum EmissionMode {
        FIXED,
        DYNAMIC
    }

    EmissionMode public emissionMode;

    uint256 public targetLiquidity;

    mapping(address => uint256) public userRewardPerTokenPaid;

    mapping(address => uint256) public accruedRewards;

    constructor(address admin, IERC20 rewardToken, IERC4626 stakeToken) Ownable(admin) {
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
        _startSchedule(amount, duration, EmissionMode.FIXED, 0);
    }

    function notifyDynamicRewardAmount(uint256 amount, uint256 duration, uint256 target)
        external
        onlyOwner
        nonReentrant
    {
        if (target == 0) {
            revert EmissionCurve.InvalidTargetLiquidity();
        }

        _startSchedule(amount, duration, EmissionMode.DYNAMIC, target);
    }

    function checkpointGlobal(uint256 assetsBefore, uint256 supplyBefore) external {
        if (msg.sender != address(STAKE_TOKEN)) {
            revert OnlyStakeToken(msg.sender);
        }

        rewardPerTokenStored = _indexAt(supplyBefore, assetsBefore);

        lastUpdateTime = lastTimeRewardApplicable();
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

    // function rewardPerToken() public view returns (uint256) {
    //     uint256 supply = STAKE_TOKEN.totalSupply();

    //     if (supply == 0) {
    //         return rewardPerTokenStored;
    //     }

    //     uint256 applicableTime = lastTimeRewardApplicable();

    //     if (applicableTime <= lastUpdateTime) {
    //         return rewardPerTokenStored;
    //     }

    //     uint256 elapsed = applicableTime - lastUpdateTime;

    //     uint256 emitted = elapsed * rewardRate;

    //     return rewardPerTokenStored + Math.mulDiv(emitted, PRECISION, supply, Math.Rounding.Floor);
    // }

    function earned(address user) public view returns (uint256) {
        uint256 indexDelta = rewardPerToken() - userRewardPerTokenPaid[user];

        uint256 pending = Math.mulDiv(STAKE_TOKEN.balanceOf(user), indexDelta, PRECISION, Math.Rounding.Floor);

        return accruedRewards[user] + pending;
    }

    function lastTimeRewardApplicable() public view returns (uint256) {
        return Math.min(block.timestamp, periodFinish);
    }

    function rewardPerToken() public view returns (uint256) {
        return _indexAt(STAKE_TOKEN.totalSupply(), STAKE_TOKEN.totalAssets());
    }

    function currentEmissionRate() public view returns (uint256) {
        return _emissionRate(STAKE_TOKEN.totalAssets());
    }

    function _emissionRate(uint256 assets) internal view returns (uint256) {
        if (emissionMode == EmissionMode.FIXED) {
            return rewardRate;
        }

        return EmissionCurve.getEmissionRate(assets, targetLiquidity, rewardRate);
    }

    function _indexAt(uint256 supply, uint256 assets) internal view returns (uint256) {
        uint256 index = rewardPerTokenStored;
        uint256 applicableTime = lastTimeRewardApplicable();

        if (supply == 0 || applicableTime <= lastUpdateTime) {
            return index;
        }

        uint256 elapsed = applicableTime - lastUpdateTime;
        uint256 rate = _emissionRate(assets);

        uint256 emitted = elapsed * rate;

        return index + Math.mulDiv(emitted, PRECISION, supply, Math.Rounding.Floor);
    }

    function _checkpoint(address user, uint256 balanceBefore, uint256 supplyBefore) internal {
        uint256 updatedIndex = _indexAt(supplyBefore, STAKE_TOKEN.totalAssets());

        rewardPerTokenStored = updatedIndex;
        lastUpdateTime = lastTimeRewardApplicable();

        uint256 pending =
            Math.mulDiv(balanceBefore, updatedIndex - userRewardPerTokenPaid[user], PRECISION, Math.Rounding.Floor);

        accruedRewards[user] += pending;
        userRewardPerTokenPaid[user] = updatedIndex;
    }

    function _startSchedule(uint256 amount, uint256 duration, EmissionMode mode, uint256 target) internal {
        if (amount == 0) revert InvalidRewardAmount();
        if (duration == 0) revert InvalidDuration();

        if (block.timestamp < periodFinish) {
            revert RewardScheduleActive();
        }

        // Finish accounting under the OLD reward policy.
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

        // Configure the NEXT schedule only after settling the past.
        emissionMode = mode;
        targetLiquidity = target;

        rewardRate = newRate;
        lastUpdateTime = block.timestamp;
        periodFinish = block.timestamp + duration;

        emit RewardScheduleStarted(amount, newRate, periodFinish);

        emit EmissionModeConfigured(mode, target);
    }

    // function _checkpoint(address user, uint256 balanceBefore, uint256 supplyBefore) internal {
    //     uint256 applicableTime = lastTimeRewardApplicable();
    //     uint256 updatedIndex = rewardPerTokenStored;

    //     if (supplyBefore != 0 && applicableTime > lastUpdateTime) {
    //         uint256 emitted = (applicableTime - lastUpdateTime) * rewardRate;

    //         updatedIndex += Math.mulDiv(emitted, PRECISION, supplyBefore, Math.Rounding.Floor);
    //     }

    //     rewardPerTokenStored = updatedIndex;
    //     lastUpdateTime = applicableTime;

    //     uint256 pending =
    //         Math.mulDiv(balanceBefore, updatedIndex - userRewardPerTokenPaid[user], PRECISION, Math.Rounding.Floor);

    //     accruedRewards[user] += pending;
    //     userRewardPerTokenPaid[user] = updatedIndex;
    // }
}
