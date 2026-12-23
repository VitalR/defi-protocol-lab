// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { IClaimIssuer } from "../../../src/rwa/interfaces/IClaimIssuer.sol";

contract MockClaimIssuer is IClaimIssuer {
    error ValidationUnavailable();

    enum Mode {
        Valid,
        Invalid,
        Revert
    }

    Mode public mode;

    function setMode(Mode newMode) external {
        mode = newMode;
    }

    function isClaimValid(address, uint256, bytes calldata, bytes calldata) external view override returns (bool) {
        if (mode == Mode.Revert) {
            revert ValidationUnavailable();
        }

        return mode == Mode.Valid;
    }
}
