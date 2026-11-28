# Lending Safety Module: Dynamic Rewards, Asset Recovery and Solvency

**Project:** [`defi-protocol-lab`](https://github.com/VitalR/defi-protocol-lab) · **Scope:** Aave-inspired Umbrella safety module, PR2C–PR2D · **Type:** Implementation / learning / interview reference · **Updated:** 2026-11-28

> **Suggested repository path:** `docs/guides/lending-safety-module-rewards-and-asset-recovery.md`
>
> **Status and evidence:** This guide captures the work and reasoning in the current development conversation. The user reported **702/702 passing tests across 58 suites** after PR2D work. The attached CI size report separately identified a deployability limitation in `Pool`. The GitHub `main` branch inspected during the conversation did not always include the user's newest local changes (particularly `reservedRewards`), so conceptual snippets below are **reference patterns**, not asserted verbatim snapshots or an audit. No fresh local Forge test was executed while writing this guide.

## 1. Scope and architectural snapshot

This milestone extends the Aave-V3-inspired indexed lending market with a **Safety Module**. The goals are to provide slashable capital for recognized bad debt, reward stakers, control incentive spending according to safety coverage, and recover accidentally transferred tokens **without taking user-owned backing or committed rewards**.

```text
USDC underlying
      │ supply into Pool
      ▼
aUSDC: indexed supplier claim (scaled internally)
      │ wrap
      ▼
stataUSDC: non-rebasing ERC-4626 wrapper shares
      │ stake
      ▼
stkUSDC: ERC-4626 staking shares
      │                 │
      │                 ├─ RewardsController: FIXED / DYNAMIC RWD emission
      │                 └─ cooldown → unstake window → redeem
      ▼
UmbrellaCore.coverDeficit()
      │ slash stkUSDC backing, not stkUSDC shares
      ▼
stataUSDC → aUSDC → Pool.coverDeficit()
```

| Component | Responsibility / important state |
|---|---|
| `Pool` | Lending cash, indexed claims/debt, liquidation, recognized reserve `deficit`, authorized `deficitBackstop` |
| `StaticAToken` | USDC-facing ERC-4626 interface wrapping indexed aUSDC into fixed-balance stataUSDC shares |
| `StakeToken` | ERC-4626 stkUSDC shares; `_accountedAssets` denominated in stataUSDC; cooldown, slashing, reward hooks, excess-only rescue |
| `UmbrellaCore` | Registered StakeToken, deficit coverage, stataUSDC→aUSDC conversion, scaled aToken deficit settlement |
| `RewardsController` | Prefunded RWD schedules, global/user reward indices, claims, FIXED and DYNAMIC mode, recovery restrictions |
| `EmissionCurve` | Pure function mapping staking backing to aggregate reward rate |
| `PoolConfigurator` | Governance-authorized forwarding and target verification for sensitive safety operations |

**Important distinction:** `_accountedAssets` and `StakeToken.totalAssets()` are quantities of **stataUSDC shares**, *not* nominal USDC, not `stkUSDC.totalSupply()`, and not the wallet's raw stataUSDC balance. Growth of the StaticAToken exchange rate can increase USDC-equivalent coverage without increasing the count of stataUSDC units. Target-liquidity policy must specify its unit explicitly.

### Core mental models

1. **Indexes settle the past; rates price the future.** Apply this both to reserve interest and reward emissions.
2. **Staking shares are not backing.** Slashing reduces backing while the share supply may be unchanged.
3. **ERC-20 custody balance is not free balance.** Economic liabilities determine rescue capacity.
4. **A lazy global index is not an aggregate liability register.** Users' unclaimed rewards can exist without eagerly populating every `accruedRewards[user]` entry.
5. **Authorization, membership validation, and economic limits are three different controls.**

---

## 2. Safety-capital mechanics and the slashing boundary

Our `StakeToken` derives from ERC-4626 and exposes `totalAssets() = _accountedAssets`. The wrapper's underlying is stataUSDC. Stakers own stkUSDC shares; the contract holds stataUSDC. A recognized reserve deficit may be covered by burning part of that backing through `UmbrellaCore`.

**Illustrative slash:**

```text
Before:
    StakeToken.totalAssets() = 1,000 stataUSDC
    StakeToken.totalSupply() = 1,000 stkUSDC
    stkUSDC claim ≈ 1 stataUSDC per share

Slash 400 stataUSDC:
    StakeToken.totalAssets() =   600 stataUSDC
    StakeToken.totalSupply() = 1,000 stkUSDC (unchanged)
    stkUSDC claim ≈ 0.6 stataUSDC per share
```

- Slash is **not** a token burn of every user's share balance.
- Staker rewards already accrued should not disappear from an unrelated capital loss.
- Under FIXED emission, future RWD emission stays at the configured rate after slash.
- Under DYNAMIC emission, **future** aggregate RWD emission may change because `totalAssets()` changed. It may increase or decrease depending on the position on the three-part curve.
- Slashed stataUSDC flows through `UmbrellaCore` to aUSDC and then `Pool.coverDeficit`; this lowers outstanding supplier claims to offset recognized deficit, not simply transfers USDC to suppliers.
- The coverage pathway uses actual/scaled aToken conversions; preserve existing aToken balances held by UmbrellaCore instead of treating historical donations as fresh coverage.

**Safety invariants:**

```text
stake backing claim <= accounted stataUSDC (rounding-aware)
actual stataUSDC custody >= StakeToken.totalAssets()   // for the supported non-rebasing token
slash does not change stkUSDC.totalSupply()
slash does not erase earned RWD
successful coverage does not consume pre-existing UmbrellaCore aUSDC claims
```

The `MIN_ASSETS_REMAINING` threshold limits slashable capital. Cooldown + unstake-window mechanics constrain withdrawals, not necessarily reward eligibility: rewards continue on shares until the actual share burn.

---

## 3. PR2C: RewardsController V1 (fixed emission)

The fixed-rate model established the accounting foundation **before** introducing any dynamic policy.

### State and units

| Variable | Meaning | Units |
|---|---|---|
| `rewardRate` | Constant RWD emission, or *maximum* RWD emission in dynamic mode | RWD base units / second |
| `periodFinish` | Schedule end | timestamp |
| `lastUpdateTime` | Last global emission settlement | timestamp |
| `rewardPerTokenStored` | Cumulative reward index | RWD base units × `1e27` / stkUSDC base-unit share |
| `userRewardPerTokenPaid[user]` | User's latest settled global index | same index scale |
| `accruedRewards[user]` | User's settled but unclaimed entitlement | RWD base units |
| `STAKE_TOKEN.totalSupply()` | Sum of stkUSDC shares | stkUSDC base units (6 decimals in this setup) |
| `STAKE_TOKEN.balanceOf(user)` | User's reward-eligible shares | stkUSDC base units |
| `PRECISION` | Reward index scaler | `1e27` |

For constant rate `r`, eligible share supply `S`, elapsed seconds `dt`:

```text
emitted      = r * dt
indexDelta   = floor(emitted * 1e27 / S)
userPending  = floor(userShares * (newIndex - userPaidIndex) / 1e27)
userEarned   = accruedRewards[user] + userPending
```

The zero-supply interval must not be allocated retroactively to the first depositor. A properly checkpointed `lastUpdateTime` advances even when no shares exist.

### Checkpoint ordering

`StakeToken._update(from,to,value)` invokes `RewardsController.handleAction(user, balanceBefore, supplyBefore)` **before** mint, burn, or transfer. The controller settles global index and then the affected user's pending rewards with pre-action shares. This prevents new depositors from earning the past and prevents withdrawals from forfeiting accrued incentives.

The owner funds `notifyRewardAmount(amount,duration)` by an **exact** ERC-20 `transferFrom` into the controller. The rate is `floor(amount/duration)`; leftover `amount % duration` remains undistributed. Active schedule replacement was deliberately prohibited. Claims checkpoint, zero the user's accrued balance, then transfer via `SafeERC20`, with `nonReentrant` protection and double-claim tests.

**Notable bug caught in implementation:** After factoring funding into `_startSchedule`, leaving the old body inside `notifyRewardAmount()` would charge treasury twice. The final function should call `_startSchedule(...)` *once*. A regression test verifies exactly one funding transfer.

### PR2C hardening scenarios

- Pro-rata Alice/Bob accrual; late depositor cannot capture previous rewards.
- Transfer checkpoint preserves rewards of sender and receiver.
- Cooldown continues earning; withdrawal preserves already earned rewards.
- Claim once vs double claim; invalid receiver; another account cannot claim somebody else's rewards.
- Reward stream stops at `periodFinish`; consecutive schedules preserve accrued, unclaimed entitlements.
- Zero-supply periods and `amount % duration` dust are not claimable.
- Cumulative claims do not exceed funded amount in tested scenarios.
- Direct `StakeToken.slash()` and real `UmbrellaCore.coverDeficit()` do not erase accrued or future FIXED rewards.

The initial PR2C tests, PR2C.4 slash/coverage regressions and PR2C.5 accounting hardening were completed before the dynamic-curve work.

---

## 4. PR2C.6A: Aave-style three-part dynamic emission curve

Dynamic emission responds to *backing*, not share count. Let:

- `L` = `StakeToken.totalAssets()` (stataUSDC base units)
- `T` = configured `targetLiquidity` (same units)
- `M` = `maxEmissionPerSecond` (RWD base units/s)
- `x = L / T`, for `T > 0`

The emission function follows Aave Umbrella's economic shape:

```text
                  { M * (2x - x²),    0 <= x <= 1
E(L) =            { M * (2 - x),     1 < x < 1.2
                  { 0.8 M,          x >= 1.2
```

The middle segment declines linearly from maximum at target to 80% of maximum at 120% target. Above 120%, the **aggregate** emission remains at 80% maximum; **per-share APR** keeps falling if supply grows. The first segment rises quadratically, limiting runaway APR at tiny nonzero liquidity compared to an unconditional fixed budget.

| `L/T` | `E/M` | Interpretation |
|---:|---:|---|
| 0% | 0% | No aggregate incentives (no backing) |
| 25% | 43.75% | Early-capital incentive |
| 50% | 75% | Aggregate emission 75%; per-capital reward 1.5× target |
| 100% | 100% | Maximum emission |
| 110% | 90% | Linear discouragement beyond target |
| 120% | 80% | Flat region starts |
| 150% | 80% | Aggregate fixed, APR diluted by more capital |

**Why the curve matters:** `M` is a *system-wide* reward spend rate; it is not the user's APR. Indicative incentive APR depends on emitted reward quantity, reward-token market price and aggregate stake value. Staking can also receive separate underlying lending yield through stataUSDC.

**Implementation:** `src/lending/safety/libraries/EmissionCurve.sol` uses a `pure` `getEmissionRate(totalAssets,targetLiquidity,maxEmissionPerSecond)`. Our simplified library returns RWD base-units/s directly and uses a `1e18` intermediate ratio. Do not confuse it with the `RewardsController` global reward-index scaler (`1e27`). Aave's original `EmissionMath` uses additional virtual decimal scaling, target/rate bounds and a small-supply safety floor; our lab implementation is not identical in rounding limits or supported parameter range.

Five `EmissionCurveTest` tests passed (including 256-run fuzz tests on monotonicity and max-bound). The zero-target revert test required an **external wrapper**: an `internal` library call reverts at the same Foundry call depth, so a default `vm.expectRevert` expecting a deeper call produced `call didn't revert at a lower depth`.

**Reference:** [Aave Umbrella `EmissionMath.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/libraries/EmissionMath.sol).

---

## 5. PR2C.6B/C: two reward modes and temporal checkpoints

A single RewardsController supports:

```solidity
enum EmissionMode { FIXED, DYNAMIC }

// Existing schedule API => FIXED
notifyRewardAmount(amount, duration);

// Additional schedule API => DYNAMIC
notifyDynamicRewardAmount(amount, duration, targetLiquidity);
```

`rewardRate` remains the actual constant rate in FIXED and **maximum** rate in DYNAMIC. User balances, indices and accrued rewards are **shared across modes**. Mode changes happen *only on new schedules*, after the prior schedule has ended and its past index is settled. Avoid arbitrary mid-schedule `setEmissionMode` until explicit policy/funding accounting exists.

`STAKE_TOKEN` needs the `IERC4626` interface, not plain `IERC20`, because the controller calls `totalAssets()`. An `IERC20`-typed immutable caused compilation failure; migrating the interface preserved separation from the concrete `StakeToken` implementation.

### Historical settlement before backing mutation

```text
Old assets + old share supply
          ↓
Global reward checkpoint at old E(assets)
          ↓
User checkpoint before share mutation (when shares change)
          ↓
Deposit / withdraw / slash changes backing and/or shares
          ↓
New E(assets) applies to the NEXT time interval
```

- **Deposit:** `super._deposit` mints shares, invoking pre-mint `_update` and the old-asset checkpoint, then `_accountedAssets += assets`. No extra explicit global checkpoint required in this sequence.
- **Withdraw:** `_checkpointGlobalRewards()` is called **before** `_accountedAssets -= assets`; the subsequent `super._withdraw` burn triggers user `handleAction`. Its global elapsed interval is zero in the same timestamp, so no double counting.
- **Slash:** `_checkpointGlobalRewards()` must run **before** `_accountedAssets -= assets`, even though no ERC-20 share transfer occurs. Otherwise the controller retroactively applies the post-slash rate to past elapsed time.
- **Share transfer:** `handleAction` continues using pre-transfer balance and supply. Backing does not change.
- **Direct ERC-20 donation or rescue of excess:** neither should change `_accountedAssets`; neither should change dynamic emission.

`checkpointGlobal(assetsBefore,supplyBefore)` is callable **only by StakeToken**; it updates `rewardPerTokenStored` and `lastUpdateTime` but not every user's mapping. The controller trusts the registered StakeToken's pre-action snapshot. Eventual per-user claims resolve the index difference lazily.

**Example:** `T=1,000` stataUSDC, `M=10 RWD/s`:

```text
Day 0:  L=500; E=7.5 RWD/s
Day 10: deposit 500 -> settle past 10 days at 7.5 first
Day 10+: L=1,000; E=10 RWD/s
```

Ten days before deposit yield `864,000 × 7.5 = 6,480,000 RWD` system-wide. The next ten days yield `864,000 × 10 = 8,640,000 RWD`. New shares do not capture prior rewards.

If `L=1,000` and a slash reduces it to `600`, then `E/M = 2(0.6)-0.6² = 0.84`: past time gets 10 RWD/s, future time 8.4 RWD/s.

**Verified regression names reported during development:**

```text
test_dynamicEmission_depositSettlesOldRate
test_dynamicEmission_withdrawSettlesOldRate
test_dynamicEmission_slashSettlesOldRate
test_fixedSchedule_fundsExactlyOnce
test_rewards_switchingEmissionModesPreservesAccrued
```

The FIXED→DYNAMIC→FIXED test preserves Alice's old unclaimed rewards and demonstrates that unused dynamic funding stays in the controller rather than becoming claimable.

---

## 6. PR2D.1: ERC-4626 backing and recoverable surplus

Token custody and ownership differ. A governance-controlled rescue function must never infer recoverability from the raw `balanceOf(contract)` alone.

For `StakeToken`:

```text
B = stataUSDC.balanceOf(address(stkUSDC))
A = stkUSDC.totalAssets()       // accounted stataUSDC
maxRescue(stataUSDC) = max(0, B - A)
```

Suppose 1,000 stataUSDC back 1,000 stkUSDC shares, then someone mistakenly transfers another 150 stataUSDC **directly**:

```text
Before:  B=1,000, A=1,000, maxRescue=0
Donation: B=1,150, A=1,000, maxRescue=150
Rescue:   B=1,000, A=1,000, maxRescue=0
```

The rescue does not change total shares, per-user shares, `previewRedeem`, backing or dynamic emission. In other words:

```text
B_after >= A_after     // under supported asset assumptions
A_after == A_before
stkUSDC.totalSupply_after == totalSupply_before
previewRedeem(userShares)_after == previewRedeem(userShares)_before
E(A_after) == E(A_before)
```

`StakeToken.maxRescue(address)` protects staking underlying by checking accounted surplus; other valid ERC-20 donations may be rescued subject to access. Reject zero address, no-code token, and the stake share token itself in generic recovery. Mutating `rescueToken(token,receiver,amount)` is limited to the configurator and is `nonReentrant`; it rejects zero receiver and requests above `maxRescue`.

**Caveat:** This relies on non-rebasing, well-behaved stataUSDC transfer semantics. Fee-on-transfer, negative-rebase or malicious callback tokens require a different threat model. `maxRescue = 0` where `B < A` does not repair undercollateralization.

**Donation manipulation regression:** Alice stakes 1,000; dynamic emission is 10 RWD/s at target. Bob obtains 200 stataUSDC and sends it directly to StakeToken. The raw balance becomes 1,200 but `totalAssets` stays 1,000, so emission remains 10. Governance rescues 200 through the real configurator path; future emission and Alice's accrual remain unchanged.

**Reference:** [Aave Umbrella `StakeToken.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/stakeToken/StakeToken.sol) uses an analogous `maxRescue(asset) = balanceOf - totalAssets` limit for underlying; arbitrary other ERC-20 recovery is governed by its rescue roles.

---

## 7. PR2D.2: governance forwarding and target registration

The desired trusted call path:

```text
Governance / PoolConfigurator.owner()
      ↓ onlyOwner
PoolConfigurator.rescueStakeToken(...)
      ↓ validate current Pool.deficitBackstop()
Trusted UmbrellaCore
      ↓ validate UmbrellaCore.STAKE_TOKEN()
Registered StakeToken
      ↓ onlyConfigurator, maxRescue()
Transfer recoverable tokens to receiver
```

Checks implemented/proposed in the milestone:

1. Pool configured and `Pool.deficitBackstop()` is a deployed UmbrellaCore.
2. StakeToken target has code.
3. `UmbrellaCore.STAKE_TOKEN()` matches the requested target (primary **membership** check).
4. `StakeToken.UMBRELLA_CORE()` and `ADDRESSES_PROVIDER()` match trusted addresses (consistency checks).
5. `StakeToken.rescueToken()` independently enforces its own caller authorization and economic cap.

This is **defense in depth**, not redundant checking:

| Layer | Question answered |
|---|---|
| `onlyOwner` | Who can initiate? |
| Pool → UmbrellaCore → StakeToken identity | Is this contract an authorized target? |
| `onlyConfigurator` | Did the action arrive through the permitted execution path? |
| `maxRescue` | What assets can economically leave? |

Counterexample: a counterfeit StakeToken can report legitimate-looking `UMBRELLA_CORE()`/`ADDRESSES_PROVIDER()` getters while never being registered by UmbrellaCore. Its self-reported dependencies **do not prove membership**.

**Design trade-off:** Using active `deficitBackstop()` as a trust anchor blocks governance rescue of an old StakeToken when the Pool disables/replaces its current backstop. A multi-market / retired-module deployment should use an explicit governance-maintained registry of past/current authorized modules, decoupled from active coverage. The current single-market design can accept the coupling as a documented limitation.

Suggested integration regressions: authorized governance forwarding; unregistered real StakeToken rejection; unauthorized EOA rejection; no registered backstop rejection; backing and `previewRedeem` unchanged.

---

## 8. PR2D.3: protected reward-token recovery, reserve ledger, and limitations

Unlike Aave's external reward-payer model, our `RewardsController` keeps prefunded RWD. Governance recovery must distinguish **foreign token rescue** from **withdrawal of uncommitted RWD budget**.

### Two different APIs

```text
rescueToken(foreignToken, receiver, amount)
    -> cannot sweep REWARD_TOKEN

recoverUnreservedRewards(receiver, amount)
    -> RWD only, bounded by explicit conservative accounting
```

**Conservative reference model discussed during PR2D.3:**

```solidity
// Conceptual ledger, not a verbatim code claim.
uint256 reservedRewards;

// On a newly prefunded schedule:
uint256 newRate = amount / duration;
reservedRewards += newRate * duration;

// After a valid claim, once settled:
reservedRewards -= claimedAmount;

// Only the surplus above commitments can be recovered:
maxRecoverableRewards = max(0, RWD.balanceOf(controller) - reservedRewards);
```

This **protects** the budget but **does not precisely release** unused dynamic emission. It also assumes ledger initialization at deployment and that all RWD payment routes are accounted for. Adding it to a live contract with legacy reward liabilities requires explicit migration, not a default zero reserve.

Illustration:

```text
Funded maximum: 1,000 RWD for 100 seconds at M=10 RWD/s
Actual curve emission: 7.5 RWD/s for all 100 seconds
Actually distributed: 750 RWD
Unallocated: 250 RWD
Conservative reservedRewards (before claims): 1,000 RWD
Immediately recoverable under conservative model: 0 RWD
```

**Critical detail:** `rewardPerTokenStored` and `accruedRewards[user]` do not sum all outstanding liabilities. Uncheckpointed Alice/Bob may own rewards virtually through their index delta. Arbitrary withdrawal of controller RWD can make future claims insolvent.

### Future extension: safe unused-budget release

If a schedule settles an interval with old maximum rate `M`, actual rate `E(oldAssets)` and share supply `S`:

```text
maxCommitmentForInterval = M * elapsed
allocatedEmission        = (S == 0) ? 0 : E(oldAssets) * elapsed
conservativeUnused       = maxCommitmentForInterval - allocatedEmission
```

When the global reward index is committed atomically for that interval, the **provably unused** part can potentially be released from `reservedRewards`. Previous intervals must never be released twice; a claim must still reduce the reserve. At `periodFinish`, settle the final interval before permitting recovery.

**Important caution:** This is a design sketch, not a ready patch. Exact bookkeeping must consider index floor rounding, per-user truncation, historical undistributed zero-supply intervals, previously closed schedules, immediate vs delayed claims, and any fee/rebase behavior of reward tokens. Conservative rounding dust can remain reserved. Strong property:

```text
At every reachable state:
    RWD.balanceOf(controller) >= reservedRewards
and, more importantly:
    every valid user claim can still be paid after permitted recovery
```

Reserve comparison alone is insufficient if the ledger undercounts actual liabilities. Test interleavings of deposit/transfer/withdraw/slash/checkpoint/claim/recovery and multiple schedules. **Backlog:** `Rewards Treasury Accounting V2`, which can release precisely proved unused funding after dynamic schedules.

### Aave Umbrella comparison

Aave's `RewardsController` configures a per-reward **`rewardPayer`** and on claim calls `IERC20(reward).safeTransferFrom(rewardPayer, receiver, accrued)`. Thus Aave's controller is principally an accounting/distribution coordinator, not the prefunded custodian of all future incentives. The payer's available balance and allowance remain critical to payout availability. Aave's `RewardsController.maxRescue()` can allow broad DAO-controlled rescue; that policy is **not safe to copy** unchanged into our prefunded controller.

References:

- [Aave `RewardsController.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/RewardsController.sol)
- [Aave rewards architecture README](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/README.md)

---

## 9. PR2D.4: coverage, donations, and recovery invariants

A high-value integration test spans genuine user stake + dynamic funding + direct donation + authorized recovery + future claims. It should check these states independently:

| Observable | Before donation | After donation | After recovery |
|---|---:|---:|---:|
| Raw stataUSDC held by StakeToken | 1,000 | 1,200 | 1,000 |
| `StakeToken.totalAssets()` | 1,000 | 1,000 | 1,000 |
| `stkUSDC.totalSupply()` | 1,000 | 1,000 | 1,000 |
| `StakeToken.maxRescue(stataUSDC)` | 0 | 200 | 0 |
| Dynamic emission at target | 10 RWD/s | 10 RWD/s | 10 RWD/s |
| Alice claim value | unchanged | unchanged | unchanged |

**Do not call `_stake(bob,200e6)` in the donation test.** That is a legitimate ERC-4626 deposit which increases `_accountedAssets`, rather than a direct transfer. The distinction is central to the regression.

Other useful regression cases: sender/receiver not owner; zero receiver; donation during live rewards; fixed/dynamic schedule transitions; rewarded users who claim much later; slashing while rewards remain claimable.

---

## 10. Foundry and CI lessons: correct accounting is not deployability

### Reported testing milestone

The user reported **58 suites, 702 passing tests, 0 failed, 0 skipped** after PR2D. Earlier checkpoints included 5/5 `EmissionCurve` tests and 21/21 `RewardsController` tests. These are user-reported runs, **not a claim this guide freshly ran Forge**.

### Actual CI failure examined

`.github/workflows/test.yml` originally ran:

```yaml
- name: Build contracts
  run: forge build --sizes

- name: Run tests
  run: forge test -vvv
```

Foundry built successfully but `--sizes` failed before tests because EIP-170 permits only **24,576 bytes** of deployed runtime code for contracts on applicable EVM networks. From the shared CI size table:

| Contract | Reported runtime (bytes) | Over EIP-170 |
|---|---:|---:|
| `Pool` | 39,659 | 15,083 |
| `PoolHarness` | 39,727 | 15,151 |
| `PoolConfigurator` | 4,281 | none |
| `StakeToken` | 8,945 | none |
| `RewardsController` | 6,503 | none |
| `UmbrellaCore` | 7,364 | none |

The 39,659-byte monolithic `Pool` is **not deployable under the normal EIP-170 limit**, regardless of passing unit tests. This size issue was not caused by the modest PR2D safety contracts. The build's failure stopped CI before its `Run tests` step.

### Pragmatic temporary CI split

```yaml
- name: Build contracts
  run: forge build

- name: Report sizes (known Pool EIP-170 debt)
  run: |
    if forge build --sizes; then
      echo "Contract-size report within limits"
    else
      echo "::warning::Size limit or size-report issue; investigate Pool"
    fi

- name: Run tests
  run: forge test -vvv
```

**This is a temporary advisory, not a deployability pass.** It makes compilation and regression tests independent of known size debt, but softens failure of the entire size-report command. Keep a future **strict deployability gate** for production builds; consider capturing and parsing the report or explicitly recording known oversized artifacts rather than silencing new failures.

The repo's inspected `foundry.toml` used `optimizer = true` and `optimizer_runs = 10000`. Try comparing `--optimizer-runs 200` and `--via-ir --optimizer-runs 200` for size exploration. An excess of ~15KB probably needs architectural decomposition, not optimizer tuning alone. Moving `internal` functions into an `internal` library ordinarily does not remove their bytecode from Pool; consider contract splitting or external linked libraries with their storage/call-context implications.

**References:** [CI workflow](https://github.com/VitalR/defi-protocol-lab/blob/main/.github/workflows/test.yml), [Foundry config](https://github.com/VitalR/defi-protocol-lab/blob/main/foundry.toml), [Pool](https://github.com/VitalR/defi-protocol-lab/blob/main/src/lending/Pool.sol).

---

## 11. Security review checklist

- [ ] All amounts have named units (USDC, aUSDC nominal, aUSDC scaled, stataUSDC, stkUSDC, RWD units/s, reward index scale).
- [ ] Dynamic-emission checkpoints use **pre-mutation** totalAssets and totalSupply; no retroactive repricing.
- [ ] No double claim or double funding when refactoring schedule helpers.
- [ ] Zero share supply does not allocate historical emissions to the next depositor.
- [ ] No user loop in global checkpoint or slash.
- [ ] Slashing reduces backing without changing reward ownership history.
- [ ] Underlying rescue never reduces ERC-4626 accounted assets; direct donations never manipulate dynamic emission.
- [ ] Governance forwarded recovery verifies trusted registration, not only caller or `code.length`.
- [ ] Protected reward-token recovery never exceeds conservative uncommitted RWD balance.
- [ ] Unclaimed user rewards remain collectible after schedule expiry/mode switching and recovery.
- [ ] Any reward-ledger release is checkpointed once with correct rounding and historical schedule boundaries.
- [ ] Unit, fuzz, invariant, fork/integration and runtime-size/deployment checks are distinguished.
- [ ] Timelock, guardian and role boundaries are reviewed before mainnet deployment.

---

## 12. Senior Protocol Engineer Q&A

### Q1. Why base dynamic emission on `totalAssets()` instead of `totalSupply()`?

**A:** Emission policy targets the economic safety capital, measured in staking backing. A slash reduces backing but may leave stkUSDC share supply unchanged. `totalSupply()` is appropriate as the denominator for distributing rewards among shares; `totalAssets()` determines the aggregate emission rate.

### Q2. Why doesn't Aave's dynamic emission simply have a fixed APR?

**A:** The curve controls the **aggregate** reward spend as a function of capital. Individual incentive APR is approximately reward value per unit time divided by staked capital value. It varies with backing, share supply, exchange rates and reward-token price. The three-part shape encourages coverage toward target and reduces incentive pressure above it.

### Q3. What is the single most important time-ordering invariant?

**A:** *Settle the past under the old state before changing the rate-driving state.* Before deposit/withdraw/slash modifies backing, advance the global index with old `assets` and `supply`. Then future time uses the new emission rate.

### Q4. Why is a global checkpoint needed on slash but not every user checkpoint?

**A:** Slash changes the aggregate emission determinant (`totalAssets`) without minting/burning/transferring stkUSDC shares. A single global index checkpoint partitions past/future emission. Lazy per-user settlement can happen later, without an unbounded loop.

### Q5. Is an extra global checkpoint at withdraw double counting?

**A:** No when correctly ordered. It advances the global timestamp first. The later burn hook runs within the same timestamp, sees zero remaining elapsed time and still settles the withdrawing owner's old shares. Care is needed not to checkpoint after changing backing.

### Q6. What's the difference between `PRECISION=1e27` and `1e18` in the emission library?

**A:** `1e27` scales the reward-per-share index; `1e18` was the intermediate fixed-point ratio used by the pure emission curve. The curve returns real RWD **base units per second**, not ray-scaled tokens. Mixing these units creates catastrophic over- or under-distribution.

### Q7. Why did `vm.expectRevert` fail on the zero-target library test?

**A:** An `internal` Solidity library function executes in the caller's frame. Default Foundry revert expectations may require a deeper external call. Calling an `external` wrapper via `this.wrapper()` created that call frame and allowed the revert test to pass.

### Q8. Does preserving `accruedRewards[user]` alone guarantee claims survive slashing?

**A:** Not alone. The global reward index, user-paid indices, RWD custody/funding, and the change of rate across slash must all be consistent. Tests should assert historical accrued entitlement, future emission and actual claim payout.

### Q9. Why is `balanceOf(address(this))` not a safe rescue limit?

**A:** It includes assets backing shares or rewards already owed to users. For staking underlying, the allowed surplus is at most `max(0, actualBalance - accountedAssets)`. For RWD, it is the balance beyond rigorously reserved liabilities and future commitments.

### Q10. Why keep two recovery functions?

**A:** Foreign-token accidental rescue and deliberate RWD budget recovery have different economic semantics, access-control expectations and audit trails. A dedicated `recoverUnreservedRewards` method makes the liability boundary explicit.

### Q11. Could governance recover all RWD after `periodFinish`?

**A:** No. End of emission is not end of ownership of previously earned rewards. Users can claim late. Only funds proven to have remained unallocated (plus excess donations beyond commitments) are candidates for recovery.

### Q12. Why isn't summing `accruedRewards[user]` enough to compute total outstanding rewards?

**A:** This protocol uses lazy accounting. A user's entitlement can be encoded in `balance * (globalIndex - paidIndex)` without being checkpointed into `accruedRewards` yet. On-chain enumeration/summation is neither available nor gas-safe.

### Q13. What is the main danger of releasing unused dynamic rewards?

**A:** Releasing budget before settling the old interval, releasing it twice, overlooking uncheckpointed users, or underestimating liabilities due to rounding can render valid future claims unpayable. Design the release as an atomic state-machine transition and prove solvency under action sequences.

### Q14. Why not port Aave `RewardsController.maxRescue()` wholesale?

**A:** Aave uses an external `rewardPayer` and `safeTransferFrom` at claim time. Our controller *holds prefunded RWD*. Its balance contains user commitments, so unrestricted admin RWD rescue is unsafe.

### Q15. What's the point of validating registered StakeToken if `onlyOwner` already exists?

**A:** Governance authorization establishes **who** may act, not **which target** is legitimate. A target may be malicious or merely misconfigured. A trusted UmbrellaCore registration check prevents forwarding into a counterfeit contract with self-reported, easily spoofed getters.

### Q16. What does EIP-170 size failure tell us even if 702 tests pass?

**A:** Runtime deployability is independent of behavioral test success. The 39,659-byte Pool exceeds the 24,576-byte EIP-170 code limit; EVM deployment fails on compliant networks. Treat size as architecture/deployment debt and keep a strict release gate, even if the educational CI temporarily reports it as advisory.

### Q17. Why doesn't merely extracting an internal Solidity library solve code size?

**A:** Internal library code is normally incorporated into the caller's bytecode. To reduce caller runtime meaningfully, reconsider external linked libraries, contracts and orchestration boundaries—with explicit review of storage, `delegatecall`, gas and trust boundaries.

### Q18. What would you audit before shipping this Safety Module?

**A:** Authorization and timelocks; state-ordering and rounding; ERC-4626 exchange-rate behaviors; zero-supply handling; reward insolvency and free-budget recovery; slashing/deficit atomicity; strange token behavior; share-transfer callbacks; storage and trusted module membership; EIP-170 deployability; and stateful fuzz/invariant results.

---

## 13. Status, deferred work and next milestone

### Completed in this conversation (per reported results)

| Milestone | Key outcome |
|---|---|
| PR2C fixed RewardsController + hardening | Prefunded schedules, index accounting, claims, cooldown/transfer, slashing/coverage regression, zero-supply/rounding/funding tests |
| PR2C.6A | Independent Aave-inspired dynamic `EmissionCurve`, fuzz and key-point tests |
| PR2C.6B/C | FIXED / DYNAMIC schedule selection, pre-backing global checkpoints, mode-switch preservation |
| PR2D.1 | StakeToken excess-only asset rescue |
| PR2D.2 | Governance forwarding and trusted StakeToken validation |
| PR2D.3 | Conservative protection of prefunded RWD recovery, as reported locally |
| PR2D.4 | Donation/recovery does not manipulate dynamic emissions or user claims |
| Regression | 702/702 tests passed across 58 suites (user-reported) |

### Known deferred items

1. **Rewards Treasury Accounting V2:** exact unused dynamic schedule release; checkpoint-based aggregate reserved-liability proof; conservation under arbitrary action sequences.
2. **Pool EIP-170 deployability:** break up the ~39.7KB runtime Pool or otherwise redesign; restore strict deployment check before production.
3. **Protocol Access Control & Governance Hardening:** emergency/risk/governance/recovery separation, timelock, multi-market lifecycle, authorization regression.
4. **Broader safety module hardening:** recovery policies for UmbrellaCore/StaticAToken, nonstandard assets, fork validation, governance changes, operational monitoring and failure drills.

### Recommended immediate next milestone

**PR3 — Protocol Access Control & Governance Hardening.** Inspect current `PoolAddressProvider`, `PoolConfigurator`, `Pool`, `UmbrellaCore`, `StakeToken` and RewardsController owner paths; build a permission matrix; separate slow governance actions from emergency operations; add precise role tests. **In parallel**, track Pool modularization as a production deployability blocker, rather than pretending the size limitation is cleared by green unit tests.

### Handoff / continuation context for a new chat

```text
Project: VitalR/defi-protocol-lab; Aave-inspired indexed lending market.
Completed: PR2C/PR2D safety module and dynamic rewards milestones.
Architecture: Pool -> aUSDC -> StaticAToken (stataUSDC) -> StakeToken
(stkUSDC), UmbrellaCore slash/deficit coverage; prefunded RewardsController
with FIXED and DYNAMIC EmissionCurve, global pre-mutation reward checkpoints;
StakeToken excess-only rescue; Configurator governance forwarding; RWD
reserve/recovery controls.
Reported tests: 702/702 PASS, 58 suites.
Known limitation: Pool 39,659 runtime bytes > EIP-170 24,576; build --sizes
CI failed and a temporary advisory size-report approach was proposed.
Backlog: exact unused dynamic RWD release is not implemented/verified,
Pool modularization/deployability, and governance roles/timelock.
Next: PR3 governance/access-control review OR Pool modularization.
Working style: incremental, code-grounded Foundry tests, explicit
unit/accounting invariants, Aave comparison, review after each checkpoint.
Always re-read current GitHub files before proposing patches: local commits
may differ from the last visible main branch.
```

---

## 14. Useful source pointers

**Our project**

- [`src/lending/safety/EmissionCurve` / `RewardsController` / `StakeToken` / `UmbrellaCore`](https://github.com/VitalR/defi-protocol-lab/tree/main/src/lending/safety)
- [`PoolConfigurator.sol`](https://github.com/VitalR/defi-protocol-lab/blob/main/src/lending/PoolConfigurator.sol)
- [`Pool.sol`](https://github.com/VitalR/defi-protocol-lab/blob/main/src/lending/Pool.sol)
- [`test/unit/lending/safety/`](https://github.com/VitalR/defi-protocol-lab/tree/main/test/unit/lending/safety)
- [`docs/guides/lending-market-lifecycle-risk-and-controls.md`](lending-market-lifecycle-risk-and-controls.md)
- [`docs/guides/lending-testing-unit-fuzz-invariant-guide.md`](lending-testing-unit-fuzz-invariant-guide.md)
- [`docs/guides/lending-reserve-state-and-interest-accounting.md`](lending-reserve-state-and-interest-accounting.md)

**Aave Umbrella**

- [Aave Umbrella `EmissionMath.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/libraries/EmissionMath.sol)
- [Aave Umbrella `StakeToken.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/stakeToken/StakeToken.sol)
- [Aave Umbrella `RewardsController.sol`](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/RewardsController.sol)
- [Aave Umbrella rewards README](https://github.com/aave-dao/aave-umbrella/blob/main/src/contracts/rewards/README.md)

> **Final mnemonic:** **Past index → current mutation → future rate. Accounted backing ≠ raw custody. Governance authority ≠ economic ownership. Passing tests ≠ deployability.**
