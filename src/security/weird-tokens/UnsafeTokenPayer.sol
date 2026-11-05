// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/interfaces/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract UnsafeTokenPayer {
    IERC20 public immutable token;

    mapping(address => bool) public paid;

    constructor(IERC20 token_) {
        token = token_;
    }

    function pay(address user, uint256 amount) external {
        token.transfer(user, amount); // return ignored

        paid[user] = true;
    }
}
