// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC20Permit } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract SafePermitVault {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;
    IERC20Permit public immutable permitToken;

    mapping(address => uint256) public balances;

    constructor(address token_) {
        token = IERC20(token_);

        permitToken = IERC20Permit(token_);
    }

    function depositWithPermit(uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external {
        address owner = msg.sender;

        try permitToken.permit(owner, address(this), amount, deadline, v, r, s) { } catch { }

        token.safeTransferFrom(owner, address(this), amount);

        balances[owner] += amount;
    }
}
