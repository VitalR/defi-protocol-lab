// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { ERC1271WalletMock } from "@openzeppelin/contracts/mocks/ERC1271WalletMock.sol";

contract MockERC1271Wallet is ERC1271WalletMock {
    constructor(address originalOwner) ERC1271WalletMock(originalOwner) { }
}
