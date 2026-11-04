// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/interfaces/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract AllowanceManager {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;

    constructor(IERC20 token_) {
        token = token_;
    }

    function setAllowance(address spender, uint256 amount) external {
        token.forceApprove(spender, amount);
    }

    function decreaseAllowance(address spender, uint256 amount) external {
        token.safeDecreaseAllowance(spender, amount);
    }
}
