# Foundry Testing for a DeFi Lending Pool

**Project:** `defi-protocol-lab` · **Scope:** Unit, Fuzz and Stateful Invariant Testing · **Status:** Learning/reference guide · **Updated:** 2026-10-28

> Suggested repository path: `docs/guides/lending-testing-unit-fuzz-invariant-guide.md`
>
> This guide describes testing techniques using our indexed WETH/USDC lending Pool. It is a learning note, not an audit report or claim that every suggested test was executed.

## 1. The mental model

We test a lending protocol at three complementary levels:

1. **Unit / scenario tests:** Does a specific state transition do what the specification requires?
2. **Fuzz / property-based tests:** Does that rule hold for many generated inputs?
3. **Stateful invariant tests:** Do core protocol truths remain valid after many different operations in arbitrary order?

**Mnemonic:** *Unit = example; fuzz = input space; invariant = state-transition sequences.*

| Dimension | Unit | Fuzz | Stateful invariant |
|---|---|---|---|
| Test driver | Hand-written scenario | Randomized inputs to a test | Foundry chooses calls and inputs from handler selectors |
| Typical sequence | Explicit | Usually fixed | Generated, variable order |
| What we assert | Expected result/revert | Property across input domain | Property that must hold across reachable states |
| Pool example | Borrow against 1 WETH, repay after one year | Partial repayment at a raised borrow index | Supply, borrow, repay, transfer and treasury mint sequences never break scaled accounting |
| Strength | Clear causality, regression | Boundaries, rounding, edge cases | Interaction bugs and accounting drift |
| Weakness | Only written examples | Often misses complex interactions | Coverage depends heavily on handler design and reachable states |
| Where in repo | `test/unit/lending/` | `test/fuzz/lending/` | `test/invariant/lending/` |

These approaches overlap: a unit test can use fuzzed parameters; an invariant can assert a transition property in its handler. The names describe the *principal testing strategy*, not mutually exclusive Foundry features.

## 2. Our Pool: state and units

The current Pool tracks reserves for WETH (18 decimals) and USDC (6 decimals). Each reserve has:

- **Cash**: `reserve.state.availableLiquidity`, denominated in underlying token smallest units, stored as explicit accounting state.
- **Custody**: underlying ERC-20 held by the reserve's `ScaledSupplyToken`.
- **Supplier shares**: `ScaledSupplyToken.scaledBalanceOf(user)` and `scaledTotalSupply()`.
- **Borrower debt shares**: `ScaledDebtToken.scaledBalanceOf(user)` and `scaledTotalSupply()`.
- **Borrow index** `B` and **liquidity index** `L`, both WAD (`1e18`).
- **Treasury pending claims**: `accruedToTreasuryScaled`, in scaled supply units.

At a chosen index:

```text
actualSupplierClaim(user) = floor(scaledSupply(user) * L / WAD)
actualBorrowerDebt(user)  = ceil(scaledDebt(user)  * B / WAD)
```

**Critical distinction:** `getReserveData(asset)` reports stored indexes, whereas current `balanceOf`/aggregate views preview index growth at the current timestamp. Compare values at the *same time domain*.

Do not assert that the sum of individual actual balances always equals aggregate actual supply/debt: rounding is applied to each position independently.

## 3. Unit tests: specification through concrete scenarios

A unit test sets up a known state, performs an operation, and checks detailed effects and reversions.

**Example:** With Alice supplying 1 WETH as collateral, Bob supplying 2,000 USDC, and Alice borrowing 1,000 USDC, verify that an elapsed interval grows debt at the old stored borrow rate; a partial repay transfers exactly `paid` USDC, burns the expected scaled debt, and updates reserve cash. A failing `RepayTooSmall` call must roll back its attempted accrual and not transfer funds.

A useful unit test often follows **Arrange → Act → Assert** and validates:

- return values and events;
- token balances and custody balances;
- scaled shares/debt and reserve indexes;
- access control, errors and atomic rollback;
- risk postconditions (e.g. borrow capacity or withdrawal health).

**Best use:** New feature implementation; precise rounding examples; reproducing a fuzz/invariant counterexample as a deterministic regression; explaining expected protocol behavior in a code review.

## 4. Fuzz tests: input-domain robustness

Foundry generates parameters for `testFuzz_...` and repeats the test. `bound(seed, min, max)` constrains values to a meaningful domain. We must deliberately include hard boundary cases, not only large convenient amounts.

### 4.1 Supply then full withdrawal at elevated liquidity index

Our existing test sets a synthetic index *before* supply to isolate scaled conversion from organic interest. With deposit `A`, index `L`, and `W=1e18`:

```text
shares    = floor(A * W / L)
withdrawn = floor(shares * L / W)
```

Properties:

```text
withdrawn <= A
remaining scaled shares == 0
actual custody == accounted cash == A - withdrawn
rounding dust bounded by ceil(L/W)
```

This checks no round-trip profit and correct full-share burning. Remaining accounted custody after withdrawing all shares can be **rounding dust**, not an unaccounted donation.

### 4.2 Repayment at an accrued borrow index

Use a real borrow and elapsed time, not a synthetic borrow-index setter. With payment `P`, index `B`:

```text
partial scaled burn = floor(P * W / B)
full repayment      = burn all remaining scaled debt shares
```

Check cash paid, actual reserve inflow, scaled burn and **no excessive debt forgiveness**:

```text
actualDebtBefore - actualDebtAfter <= actualPayment
```

If a tiny partial payment produces zero scaled burn, `RepayTooSmall` is a valid expected revert. A full close uses its separate all-shares branch. Test actual fractional rounding, not only WAD-friendly numbers.

### 4.3 LiquidationMath quote

Fuzz across debt amount, collateral amount, asset decimals, prices and liquidation bonus. Check:

```text
0 < debtRepaid <= debtBudget
0 < collateralSeized <= collateralBalance
value(seizedCollateral) <= value(debtRepaid) * bonus  (rounding-aware)
```

Force a **collateral-limited** scenario explicitly: first quote a fully backed liquidation; then reduce collateral below the quoted seizure and re-quote. Confirm repayment drops rather than charging full debt budget while seizing only available collateral. Expect `LiquidationTooSmall` for legitimate dust domains, but don't broadly catch every revert.

**Best use:** Conversion math, decimal normalization, boundary conditions, pricing formulas, share rounding, liquidation quote properties.

**Limit:** 256 successful fuzz runs are useful evidence, not proof for every value. A fuzz test with overconstrained inputs may miss important cases.

## 5. Stateful invariants: the whole accounting system

A stateful campaign is composed of:

1. A **fixture** with the real Pool, asset mocks, oracle router, initialized reserves, selected collateral, liquidity and a starting loan.
2. A **handler**, an adapter exposing meaningful actions (`supplyUsdc`, `supplyWeth`, `withdrawUsdc`, `borrowUsdc`, `repayUsdc`, `transferUsdc`, `mintTreasury`, `advanceTime`).
3. A **selector target**: `targetSelector(...)`/`targetContract(...)` restrict Foundry to those actions rather than arbitrary contract methods.
4. **Invariant assertions** evaluated as Foundry explores generated action sequences.

A generated campaign might follow:

```text
supply USDC -> borrow USDC -> advanceTime -> repay USDC
-> transfer aUSDC -> mintTreasury -> withdraw USDC -> advanceTime
```

The handler picks allowed actors, bounds amounts based on current state, refreshes price feeds when advancing time, and maintains independently tracked flows. It must avoid uninteresting, systematically invalid requests **without skipping all risk-bearing actions**. Unexpected reverts should fail; `fail_on_revert = true` is appropriate for this valid-action campaign.

### 5.1 Scaled supply conservation

```text
sum(scaledSupply(actor) for all possible owners including treasury)
    == supplyToken.scaledTotalSupply()
```

Transfers conserve total shares; supply mints shares; withdrawals burn them; treasury mint moves pending claims to issued shares. **Every possible recipient must be tracked**, or the invariant is incorrectly scoped.

### 5.2 Scaled debt conservation

```text
sum(scaledDebt(actor) for all borrowers)
    == debtToken.scaledTotalSupply()
```

Interest changes the index and hence actual debt; it does *not* create scaled debt shares. Borrow mints and repay burns scaled debt.

### 5.3 Cash reconciliation and ghost accounting

```text
custodyERC20Balance == reserve.availableLiquidity
reserve.availableLiquidity == initialCash + ghostInflows - ghostOutflows
```

Record ghost inflows/outflows from **successful actual movements**: supply and repay increase cash; borrow and withdraw decrease it; transfers of claim tokens, time advancement and treasury mint do not move underlying. The ledger must be independent of the accounting value it tests. This campaign assumes exact-transfer ERC-20s and **no unsolicited donations**.

### 5.4 Stored reserve backing, including treasury

A candidate economic property for supported balanced states is:

```text
cash + ceil(scaledDebt * storedBorrowIndex / WAD)
    >= floor((issuedScaledSupply + pendingTreasuryScaled)
             * storedLiquidityIndex / WAD)
```

Think: reserve assets (cash + receivables) must cover issued supplier claims **plus** not-yet-minted treasury claims. `mintToTreasury()` issues shares but should not magically add underlying cash. This is a **candidate for the present accounting model**, not a universal theorem for all lending protocols or bad-debt states. If it fails, investigate rounding, accounting domains, ghost model and actual protocol behavior before adding tolerances.

### 5.5 Preview index bound and transition monotonicity

```text
currentBorrowIndex >= storedBorrowIndex
currentLiquidityIndex >= storedLiquidityIndex
```

These are view-time consistency properties. **Different** from a historical transition check comparing old stored and new stored indexes around a successful mutation. For treasury conversion within a synchronized timestamp:

```text
issuedSharesAfter + pendingSharesAfter
    == issuedSharesBefore + pendingSharesBefore
```

If accrual also occurs between snapshots, include newly accrued pending claims independently or check the special case where no elapsed accrual exists. Do not define a difference term from the same equation and then claim to have independently tested it.

## 6. What is NOT a valid universal invariant?

| Tempting assertion | Why it can fail legitimately |
|---|---|
| `healthFactor >= 1` always | Interest or price movements can make a position liquidatable without an invalid transaction. |
| `totalDebt <= borrowCap` always | Accrued interest can exceed a cap after origination. |
| `totalSupply <= supplyCap` always | Accrued interest increases claims independently of admission limits. |
| `sum(balanceOf(user)) == totalSupply()` | Individual and aggregate rounding differ. |
| `cash == totalSupply()` | Outstanding loans are receivables; pending treasury claims and rounding also matter. |
| `currentIndex == storedIndex` | Time may advance without committing accrual. |

Better: validate **transition-specific conditions** (e.g. borrow must enforce LTV at origination; collateral withdrawal must meet post-action health) and accounting invariants that remain true across legitimate transitions.

## 7. Interpreting Foundry output correctly

In the reported current main lending suite:

```text
6 invariant tests PASS
128 runs × 64 calls = 8,192 generated handler calls per property
0 reverts
```

The selectors received roughly even call counts. **Important:** a handler invocation may return early because its precondition is false. Foundry's selector call count does **not** equal a successful `Pool` state transition.

The `afterInvariant()` replay diagnostic showed zeros for some successful-action counters while `effectiveTreasuryMints` was nonzero. Do **not** interpret those values as the totals over all 128 campaigns: a replay/hook context need not aggregate all generated runs. Counters only have evidentiary value when their lifecycle and reporting scope are clear.

For genuine coverage confidence:

- Maintain counters incremented **after** successful `Pool` calls; distinguish selectors, skips, actual success and effective (nonzero) treasury mints.
- Use a dedicated deterministic multi-action scenario to exercise each handler method and assert its counter increments and ghost deltas. That confirms instrumentation, not overall fuzz coverage.
- Inspect invariant traces and, if needed, use event/counter diagnostics or dedicated coverage checks for representative sequences. Avoid asserting every action must happen in *every* 64-step run.
- Watch for `bound` output noise; `Bound result N` describes generated-value normalization, not an accounting failure.

**Status accuracy:** Earlier report confirms 256 runs each for the first two fuzz tests and passing results for the current invariant suite. Do not infer that the liquidation quote fuzz tests have passed unless their Forge output is separately provided.

## 8. Foundry commands and test organization

```bash
forge test --match-contract PoolFuzzTest -vv
forge test --match-contract PoolInvariantTest -vv
forge test --match-path 'test/unit/lending/*.t.sol' -vv
forge test
forge config
```

Example `foundry.toml` for the current campaign:

```toml
[invariant]
runs = 128
depth = 64
fail_on_revert = true
```

Use larger runs/depth after the baseline is healthy and meaningful action coverage is established. Increasing run count cannot compensate for a handler that systematically skips borrow or repay.

Suggested placement:

```text
docs/guides/lending-testing-unit-fuzz-invariant-guide.md  <-- this note
test/unit/lending/...
test/fuzz/lending/Pool.Fuzz.t.sol
test/invariant/lending/Pool.Invariant.t.sol
test/invariant/lending/handlers/PoolHandler.sol
```

## 9. Debugging a failed invariant: a practical checklist

1. **Preserve the seed and minimized sequence** from Foundry; reproduce before changing code.
2. **Identify the exact property** and whether it uses stored vs preview indexes and the correct token units.
3. **Inspect handler guards and ownership tracking**. Could this be a vacuous call, untracked recipient, broken ghost delta or stale oracle?
4. **Reconstruct cash/share/debt changes step by step**, including rounding directions and treasury accrual.
5. **Classify**: real protocol defect, invalid invariant, erroneous handler, or supported model limitation.
6. **Write a deterministic regression** for any real defect; fix the root cause and rerun relevant suites.
7. **Do not hide failures** using broad catches, arbitrary tolerances or loose `assume` restrictions.

## 10. Interview questions with concise answers

**Q1. What is the difference between fuzz testing and invariant testing?**  
Fuzz varies input values of a specified test; stateful invariant testing additionally varies the order and composition of operations and checks properties of reachable global states.

**Q2. Why do we need a handler in Foundry?**  
To restrict calls to meaningful actions/actors, generate valid amounts for current state, maintain independent ghost state and prevent irrelevant reverts from dominating the test campaign.

**Q3. What is ghost accounting?**  
A test-only independent state model of expected token flows. For Pool cash: `initialCash + successful supply/repay inflows - successful borrow/withdraw outflows` must reconcile with on-chain accounted cash.

**Q4. Why compare scaled totals rather than summed actual balances?**  
Scaled shares/debt are exact ownership units; actual values use indexes with floor/ceil rounding applied per user, so summed actual positions may differ from aggregate previews.

**Q5. Why include pending treasury in backing?**  
Because accrued treasury claims are economic liabilities even before the treasury mints issued supply shares; omitting them overstates backing.

**Q6. Does `HF >= 1` qualify as an invariant?**  
No. Debt interest or adverse oracle price changes can make a healthy borrower liquidatable. Validate action-level risk admission and solvency accounting instead.

**Q7. Explain stored vs preview indexes.**  
Stored indexes are committed through the last reserve action; preview indexes extend growth from stored rates through the current timestamp without mutating state. Comparing different time domains can produce false positives.

**Q8. What does `fail_on_revert = true` buy us?**  
An unexpected handler revert fails the campaign instead of being ignored. It requires handlers to construct mostly valid calls and to treat intentional negative paths explicitly.

**Q9. Is 8,192 calls with zero reverts proof of safety?**  
No. It is bounded evidence conditioned on the fixture, target selectors, input domains and reachable transitions. Verify effective action coverage and test excluded adversarial scenarios separately.

**Q10. What is the most valuable liquidation quote property?**  
When collateral is insufficient, debt repayment must be reduced conservatively. A liquidator cannot be charged the full proposed debt budget while receiving only a truncated collateral payout.

**Q11. Why can a withdrawal leave cash after all supply shares are burned?**  
Scaled mint rounds down and actual redemption rounds down. Their difference can leave accounted underlying dust that no longer corresponds to redeemable shares.

**Q12. How should you react when an invariant fails?**  
Minimize/reproduce the sequence, check its mathematical validity and handler assumptions, identify the exact accounting transition, fix a demonstrated protocol issue, and add a deterministic regression.

## 11. One-minute quick recovery

```text
UNIT: one known scenario -> exact return/event/state/revert
FUZZ: same property -> many amounts/indexes/prices/decimals
INVARIANT: many operations/orderings -> core accounting truths

SCALED SUPPLY: sum actors' shares == total scaled shares
SCALED DEBT: sum actors' debt shares == total scaled debt
CASH: custody == accounted == independent ghost ledger
BACKING: cash + debt >= issued supplier claims + pending treasury claims
INDEXES: preview >= stored; transitions should not decrease stored indexes

NEVER ASSUME: HF always healthy, caps never exceeded, sums of actual
balances equal aggregates, or Foundry handler calls == useful mutations.
```

