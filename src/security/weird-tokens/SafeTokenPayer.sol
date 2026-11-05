// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/interfaces/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract SafeTokenPayer {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;

    mapping(address => bool) public paid;

    constructor(IERC20 token_) {
        token = token_;
    }

    function pay(address user, uint256 amount) external {
        paid[user] = true;

        token.safeTransfer(user, amount);
    }
}
