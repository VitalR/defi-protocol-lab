// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import { Test } from "@forge-std/Test.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Pool } from "src/lending/Pool.sol";
import { ScaledSupplyToken } from "src/lending/tokens/ScaledSupplyToken.sol";
import { ScaledDebtToken } from "src/lending/tokens/ScaledDebtToken.sol";
import { DataTypes } from "src/lending/libraries/DataTypes.sol";
import { MockUSDC } from "test/mocks/MockUSDC.sol";
import { MockWETH } from "test/mocks/MockWETH.sol";
import { MockAggregatorV3 } from "test/mocks/MockAggregatorV3.sol";

/// @dev Stateful actions use real Pool. No reserve/harness setters are targeted.
///      Seeded actors and stable oracle prices deliberately bound the first campaign.
contract PoolHandler is Test {
    Pool public immutable pool;
    MockUSDC public immutable usdc;
    MockWETH public immutable weth;
    MockAggregatorV3 public immutable usdcFeed;
    MockAggregatorV3 public immutable wethFeed;
    ScaledSupplyToken public immutable aUSDC;
    ScaledSupplyToken public immutable aWETH;
    ScaledDebtToken public immutable vdUSDC;

    address public immutable alice;
    address public immutable bob;
    address public immutable charlie;
    address public immutable treasury;

    // Independent flow ledgers. They start from the fixture's actual custody balance.
    uint256 public initialUsdcCash;
    uint256 public initialWethCash;
    uint256 public usdcInflows;
    uint256 public usdcOutflows;
    uint256 public wethInflows;
    uint256 public wethOutflows;

    uint256 public supplyCalls;
    uint256 public withdrawCalls;
    uint256 public borrowCalls;
    uint256 public repayCalls;
    uint256 public transferCalls;
    uint256 public treasuryCalls;
    uint256 public warpCalls;
    uint256 public skips;
    uint256 public effectiveTreasuryMints;

    constructor(
        Pool pool_,
        MockUSDC usdc_,
        MockWETH weth_,
        MockAggregatorV3 usdcFeed_,
        MockAggregatorV3 wethFeed_,
        address alice_,
        address bob_,
        address charlie_,
        address treasury_
    ) {
        pool = pool_;
        usdc = usdc_;
        weth = weth_;
        usdcFeed = usdcFeed_;
        wethFeed = wethFeed_;
        alice = alice_;
        bob = bob_;
        charlie = charlie_;
        treasury = treasury_;

        DataTypes.ReserveData memory u = pool_.getReserveData(address(usdc_));
        DataTypes.ReserveData memory w = pool_.getReserveData(address(weth_));
        aUSDC = ScaledSupplyToken(u.supplyToken);
        vdUSDC = ScaledDebtToken(u.debtToken);
        aWETH = ScaledSupplyToken(w.supplyToken);
        initialUsdcCash = usdc_.balanceOf(u.supplyToken);
        initialWethCash = weth_.balanceOf(w.supplyToken);
    }

    function supplyUsdc(uint256 actorSeed, uint256 amountSeed) external {
        address actor = actorSeed % 2 == 0 ? bob : charlie;
        uint256 available = usdc.balanceOf(actor);
        if (available < 10e6) skips++;
        return;
        uint256 amount = bound(amountSeed, 10e6, Math.min(available, 300e6));
        vm.prank(actor);
        pool.supply(address(usdc), amount, actor);
        usdcInflows += amount;
        supplyCalls++;
    }

    function supplyWeth(uint256 amountSeed) external {
        uint256 available = weth.balanceOf(alice);
        if (available < 0.01 ether) skips++;
        return;
        uint256 amount = bound(amountSeed, 0.01 ether, Math.min(available, 0.25 ether));
        vm.prank(alice);
        pool.supply(address(weth), amount, alice);
        wethInflows += amount;
        supplyCalls++;
    }

    function withdrawUsdc(uint256 actorSeed, uint256 amountSeed) external {
        address actor = actorSeed % 2 == 0 ? bob : charlie;
        uint256 balance = aUSDC.balanceOf(actor);
        uint256 cash = pool.availableLiquidity(address(usdc));
        uint256 limit = Math.min(balance / 2, cash / 2);
        if (limit < 1e6) skips++;
        return;
        uint256 amount = bound(amountSeed, 1e6, limit);
        vm.prank(actor);
        uint256 paid = pool.withdraw(address(usdc), amount, actor);
        usdcOutflows += paid;
        withdrawCalls++;
    }

    function borrowUsdc(uint256 amountSeed) external {
        DataTypes.AccountData memory account = pool.getUserAccountData(alice);
        // USDC price is fixed at $1; convert USD WAD to USDC's 6 decimals.
        uint256 safeBorrow = account.availableBorrowsWad / 1e12 / 4;
        uint256 cash = pool.availableLiquidity(address(usdc));
        uint256 limit = Math.min(Math.min(safeBorrow, cash / 2), 100e6);
        if (limit < 1e6) skips++;
        return;
        uint256 amount = bound(amountSeed, 1e6, limit);
        vm.prank(alice);
        pool.borrow(address(usdc), amount, alice);
        usdcOutflows += amount;
        borrowCalls++;
    }

    function repayUsdc(uint256 amountSeed) external {
        uint256 debt = vdUSDC.balanceOf(alice);
        if (debt == 0) skips++;
        return;
        uint256 amount = bound(amountSeed, 1, debt);
        // For small payments scaled burn could be zero; request a full close instead.
        if (Math.mulDiv(amount, 1e18, pool.currentBorrowIndex(address(usdc))) == 0) amount = debt;
        vm.prank(alice);
        uint256 paid = pool.repay(address(usdc), amount, alice);
        usdcInflows += paid;
        repayCalls++;
    }

    function transferUsdc(uint256 directionSeed, uint256 amountSeed) external {
        address from = directionSeed % 2 == 0 ? bob : charlie;
        address to = from == bob ? charlie : bob;
        uint256 balance = aUSDC.balanceOf(from);
        if (balance < 4) skips++;
        return;
        uint256 amount = bound(amountSeed, 1, balance / 2);
        vm.prank(from);
        aUSDC.transfer(to, amount);
        transferCalls++;
    }

    function mintTreasury() external {
        address[] memory assets = new address[](2);
        assets[0] = address(usdc);
        assets[1] = address(weth);

        DataTypes.ReserveData memory beforeUsdc = pool.getReserveData(address(usdc));

        uint256 issuedBefore = aUSDC.scaledTotalSupply();

        pool.mintToTreasury(assets);

        DataTypes.ReserveData memory afterUsdc = pool.getReserveData(address(usdc));

        assertGe(afterUsdc.state.borrowIndex, beforeUsdc.state.borrowIndex, "borrow index decreased");

        assertGe(afterUsdc.state.liquidityIndex, beforeUsdc.state.liquidityIndex, "liquidity index decreased");

        uint256 issuedAfter = aUSDC.scaledTotalSupply();

        assertGe(issuedAfter, issuedBefore, "issued shares decreased");

        // If no time elapsed, mint must convert pending claims into issued shares.
        if (beforeUsdc.state.lastUpdateTimestamp == block.timestamp) {
            assertEq(
                issuedAfter + afterUsdc.state.accruedToTreasuryScaled,
                issuedBefore + beforeUsdc.state.accruedToTreasuryScaled,
                "treasury share conversion"
            );
        }

        if (issuedAfter > issuedBefore) {
            effectiveTreasuryMints++;
        }

        treasuryCalls++;
    }

    function advanceTime(uint256 secondsSeed) external {
        uint256 elapsed = bound(secondsSeed, 1, 1 hours);
        vm.warp(block.timestamp + elapsed);
        _refresh(usdcFeed, 1e8);
        _refresh(wethFeed, 2000e8);
        warpCalls++;
    }

    function _refresh(MockAggregatorV3 feed, int256 price) internal {
        feed.setLatestRoundData(
            MockAggregatorV3.PriceData({
                roundId: 1, answer: price, startedAt: block.timestamp, updatedAt: block.timestamp, answeredInRound: 1
            })
        );
    }

    function ghostUsdcCash() external view returns (uint256) {
        return initialUsdcCash + usdcInflows - usdcOutflows;
    }

    function ghostWethCash() external view returns (uint256) {
        return initialWethCash + wethInflows - wethOutflows;
    }
}
