# Smart Contract Security Foundations — Quick Reference

> Practical security notes from the first half of the `defi-protocol-lab` security track.  
> Focus: senior Solidity / protocol-engineering mental models, review heuristics, and interview refreshers.

This document is intentionally a **reference**, not a replacement for the executable labs. The labs prove each failure mode in Foundry; this note captures what should remain in memory when reviewing or designing production smart contracts.

---

## Progress map

### Foundations / Solidity & EVM

- [x] **#1 ABI packed-encoding collisions**
- [x] **#2 `tx.origin` authentication / call-chain trust**
- [x] **#3 Unexpected ETH / dangerous balance assumptions**
- [x] **#4 External calls + unchecked return values**
- [x] **#5 `delegatecall` / storage-context hazards**

### Control flow & tokens

- [x] **#6 Reentrancy**
  - single-function
  - cross-function
  - read-only
- [x] **#7 ERC20 approvals and allowance vulnerabilities**
- [x] **#8 Weird / non-standard tokens + callback surfaces**

### Authentication

- [x] **#9 Signature replay + EIP-712 domain separation**
- [x] **#10 ECDSA / ERC-1271 / permit validation mistakes**
  - raw `ecrecover` pitfalls
  - EOA vs smart-contract signatures
  - ERC-2612 permit semantics
  - DAI-style permit compatibility

### Next: DeFi / protocol security

- [ ] **#11 Oracle manipulation**
- [ ] **#12 Slippage / frontrunning / unprotected swaps**
- [ ] **#13 Precision, rounding & share/accounting attacks**
- [ ] **#14 ERC-4626 inflation / donation attack**
- [ ] **#15 Protocol invariants / lending-specific attack lab**

Cross-cutting topics remain relevant throughout: access control, upgrade/initialization safety, DoS/griefing, timestamp assumptions, assembly hazards, and protocol-specific invariants.

---

# 0. Security mental model

A useful senior-level framing is:

```text
Security bug = broken assumption at a trust boundary
```

Typical trust boundaries:

```text
user input
external token
external protocol
proxy implementation
signature / signer
oracle
callback
mempool ordering
chain / contract domain
```

For every operation ask:

1. **What assumption does this code make?**
2. **Who or what can violate it?**
3. **What invariant breaks if they do?**
4. **Can the violation happen before state is finalized?**
5. **Does reverting restore all nested state?**
6. **Is the authority broader or longer-lived than intended?**

---

# 1. ABI packed-encoding collisions

## Core issue

`abi.encodePacked` removes ABI padding and boundaries. If multiple **dynamic** values are concatenated, different inputs can produce the same byte stream.

Example mental model:

```text
authorized:
[alice] | [charlie, bob]

malicious re-partitioning:
[alice, charlie] | [bob]

same packed concatenation
=> same keccak256 hash
```

The attack is not arbitrary reordering. It is **boundary ambiguity while preserving concatenated order**.

## Dangerous pattern

```solidity
keccak256(abi.encodePacked(dynamicA, dynamicB));
```

when the boundaries between `dynamicA` and `dynamicB` carry semantic meaning.

## Safer pattern

```solidity
keccak256(abi.encode(dynamicA, dynamicB));
```

`abi.encode` preserves length/offset information and therefore structural boundaries.

## Review heuristic

Whenever you see:

```solidity
keccak256(abi.encodePacked(...))
```

ask:

- Are there two or more dynamic-length arguments?
- Can the same concatenated bytes be partitioned differently?
- Does the hash protect authorization, signatures, allowlists, roles, IDs, or uniqueness?

## Senior Q&A

**Q: Is `abi.encodePacked` always unsafe?**  
No. It is often fine for fixed-width values or when only one dynamic value is present. The risk is ambiguous concatenation of multiple dynamic fields.

**Q: Why does `keccak256` not solve the issue?**  
Because the collision happens **before hashing**. If two input tuples produce identical bytes, their hashes are necessarily identical.

---

# 2. `tx.origin` authentication and call-chain trust

## Core model

```text
Alice EOA
  ↓
PhishingContract
  ↓
Vault
```

Inside `Vault`:

```text
tx.origin  = Alice
msg.sender = PhishingContract
```

`tx.origin` tracks the original EOA that began the transaction. `msg.sender` tracks the immediate caller.

## Vulnerable pattern

```solidity
require(tx.origin == owner);
```

If Alice is tricked into calling a malicious contract, that contract can call the vault while `tx.origin` is still Alice.

## Correct authentication principle

```solidity
require(msg.sender == owner);
```

or use a role/access-control system appropriate to the protocol.

## Foundry detail

When a test needs both values to represent Alice:

```solidity
vm.prank(alice, alice);
```

The first value is `msg.sender`; the second is `tx.origin`.

## Senior Q&A

**Q: Is `tx.origin` always forbidden?**  
It should not be used for authorization. It can occasionally be used for non-security-sensitive introspection, but designs should not depend on it for permissions.

**Q: Why is `msg.sender` safer?**  
Because it authenticates the immediate caller—the entity the callee is actually interacting with.

---

# 3. Unexpected ETH and dangerous balance assumptions

## Core issue

```solidity
address(this).balance
```

is the contract's **physical ETH balance**, not necessarily protocol-accounted ETH.

ETH can arrive outside the intended deposit path.

Examples:

- forced ETH via `SELFDESTRUCT` value transfer;
- ETH sent to a deterministic / precomputed address before deployment;
- protocol mistakes or unrelated transfers.

Modern EIP-6780 changed code/storage deletion semantics of `SELFDESTRUCT`, but forced value transfer is still relevant to the accounting lesson.

## Vulnerable assumption

```text
raw ETH balance == protocol deposits
```

This can break invariants like:

```solidity
require(address(this).balance == accountedDeposits);
```

or logic based on exact raw-balance thresholds.

## Safer model

Track protocol liabilities explicitly:

```solidity
uint256 public accountedDeposits;
```

Treat raw balance as an external fact, not the source of truth for user accounting.

```text
physical balance != accounting balance
```

## Senior Q&A

**Q: Can a contract prevent every ETH transfer by reverting in `receive()`?**  
No. Some mechanisms can increase its balance without executing its `receive`/`fallback` logic.

**Q: What is the general lesson for ERC20s too?**  
External asset balances are not automatically equal to protocol liabilities. Track accounting explicitly and validate deltas where appropriate.

---

# 4. External calls and unchecked return values

## Core issue

A low-level call:

```solidity
(bool success, bytes memory returndata) = target.call(data);
```

returns control to the caller even when `success == false` unless the caller explicitly handles it.

## Vulnerable pattern

```solidity
credits[user] = 0;
(bool success,) = user.call{value: amount}("");
// success ignored
```

If the recipient rejects ETH, internal state can say the payment happened even though funds never moved.

## Correct model

```text
EVM call completion
!=
application-level success
```

Always define what success means at the protocol level.

For ETH:

```solidity
(bool success,) = recipient.call{value: amount}("");
require(success);
```

If the outer transaction reverts, prior state writes in the call tree revert too.

## Important nuance

A low-level call to an EOA can return `success == true` even though no contract function executed.

Therefore:

```text
CALL succeeded
!=
expected application code executed
```

## CEI

Checks-Effects-Interactions remains useful:

```text
checks
→ effects
→ interaction
→ revert if the interaction failed
```

Updating state before the interaction is safe only when failure causes a full revert.

## Senior Q&A

**Q: Why not always transfer before updating state?**  
Because doing the external interaction first can create a reentrancy window. CEI minimizes stale-state exposure.

**Q: If a call returns false after state updates, are those updates permanently lost?**  
Not if the caller reverts. Revert restores the transaction's nested state changes atomically.

---

# 5. `delegatecall` and storage-context hazards

## CALL vs DELEGATECALL

```text
CALL
----
code      = callee
storage   = callee
balance   = callee
address(this) = callee
msg.sender = caller

DELEGATECALL
------------
code      = implementation
storage   = caller/proxy
balance   = caller/proxy
address(this) = caller/proxy
msg.sender = preserved
msg.value  = preserved
```

The implementation code executes **inside the proxy's state context**.

## Storage collision

Storage is positional. Variable names do not matter.

```text
Proxy:
slot 0 -> owner
slot 1 -> implementation

Implementation:
slot 0 -> version
slot 1 -> owner
```

A write to implementation slot 1 via `delegatecall` writes proxy slot 1 and can corrupt the implementation pointer.

## Takeaway

```text
storage layout is part of the protocol ABI
```

for upgradeable systems.

## Proxy implementation slots

Use standardized dedicated slots such as ERC-1967 rather than ordinary sequential state slots.

A compile-time constant like:

```solidity
bytes32 constant IMPLEMENTATION_SLOT = ...;
```

does not itself consume a normal storage slot. The constant value can be used as the explicit slot index for `sload`/`sstore`.

## Fallback return data

A proxy must propagate **both** revert data and successful return data.

Typical assembly shape:

```solidity
assembly {
    if iszero(success) {
        revert(add(returndata, 0x20), mload(returndata))
    }
    return(add(returndata, 0x20), mload(returndata))
}
```

Without the success `return`, typed calls through the proxy may fail because the proxy returns empty bytes.

## Senior Q&A

**Q: Why can changing variable order break an upgrade?**  
Because implementation code reads/writes the proxy's existing slots. Changing layout changes the meaning of those slots.

**Q: What remains from the implementation during `delegatecall`?**  
Its code. The execution context—storage, balance, and `address(this)`—belongs to the caller/proxy.

---

# 6. Reentrancy

Reentrancy is broader than "withdraw calls itself again." The real problem is:

> External code regains control while a protocol invariant is temporarily inconsistent.

## 6.1 Single-function reentrancy

Vulnerable order:

```text
read balance
→ external send
→ clear balance
```

During the send, the attacker re-enters `withdraw()` while the old balance is still present.

Safe CEI order:

```text
read/check balance
→ clear balance
→ external send
```

## 6.2 Cross-function reentrancy

Reentry does not need to call the same function.

Example:

```text
withdraw()
  external call
    ↓ callback
transferBalance()
```

If both functions depend on the same stale balance, the attacker may receive assets physically while also preserving an internal claim elsewhere.

Senior rule:

> Protect invariants across **all external entry points** that can mutate or consume the same state.

## 6.3 Read-only reentrancy

A view function can be dangerous when another protocol reads it during an inconsistent intermediate state.

Example:

```text
initial:
assets = 10
shares = 10
price  = 1

withdraw sends 5 assets before shares are reduced:
assets = 5
shares = 10
price  = 0.5   ← callback observes this

final:
assets = 5
shares = 5
price  = 1
```

A dependent protocol can snapshot the temporary incorrect quote even though the source protocol later becomes consistent again.

## Reentrancy guards

Conceptual persistent-storage guard:

```solidity
if (_status == ENTERED) revert;
_status = ENTERED;
_;
_status = NOT_ENTERED;
```

A revert rolls back the lock write too.

Classic implementations often use integer states such as `1/2` rather than a packed `bool` because of storage/packing and historical SSTORE gas behavior.

### `nonReentrantView`

A read-only guard does not need to set the lock. It only checks whether a mutable guarded execution is active.

```solidity
modifier nonReentrantView() {
    require(!locked);
    _;
}
```

This can prevent dependent protocols from reading an intermediate state.

### EIP-1153 transient storage

Transient storage exists for one transaction:

```text
memory    -> call frame
transient -> transaction
storage   -> persistent chain state
```

It is a natural place for reentrancy locks on chains supporting EIP-1153.

## Senior Q&A

**Q: Does CEI make `nonReentrant` unnecessary?**  
Not always. CEI protects a specific sequence; a guard can protect a wider invariant across multiple entry points. High-value code often uses both where appropriate.

**Q: Can `view` code participate in reentrancy?**  
Yes. It cannot mutate its own state, but it can expose a temporarily inconsistent state to another protocol during a callback.

---

# 7. ERC20 approvals and allowance vulnerabilities

## Allowance is a capability

```text
approve(spender, X)
=
spender may move up to X tokens under ERC20 rules
```

Security questions:

```text
Who is spender?
How much authority?
How long does it remain?
Can spender be upgraded/compromised?
What future balances become reachable?
```

## 7.1 Approval overwrite race

`approve(spender, newAmount)` is assignment, not a relative change.

Example:

```text
allowance = 100
Bob spends 100 before Alice's update
allowance = 0
Alice's approve(50) lands
allowance = 50
Bob spends another 50

Total spent = 150
```

The issue is transaction ordering around a live allowance.

Setting allowance to zero before another non-zero value avoids direct non-zero → non-zero replacement semantics, but it does not retroactively stop the spender from using existing authority before revocation confirms.

## 7.2 Delta allowance changes

`SafeERC20.safeDecreaseAllowance` expresses:

```text
new allowance = current allowance - decrease
```

rather than:

```text
new allowance = fixed target
```

Important implementation detail:

```solidity
token.allowance(address(this), spender)
```

means these helpers manage the **calling contract's own allowance**, not an arbitrary EOA's allowance.

## 7.3 Unlimited approvals

```solidity
approve(spender, type(uint256).max);
```

creates a large, long-lived trust boundary.

If the spender is later compromised, newly received tokens may also be reachable.

In OpenZeppelin ERC20, max allowance is treated as effectively infinite and is not decremented by `transferFrom`.

## 7.4 Exact approvals

```text
approve 20
spend 20
allowance = 0
```

Later balances are not automatically reachable.

Exact approval reduces blast radius but may add gas/UX overhead for repeated integrations.

## Senior Q&A

**Q: Are infinite approvals always a bug?**  
No. They are a trust/gas tradeoff. The key is whether the spender's trust model and value-at-risk justify persistent authority.

**Q: What is more dangerous in DeFi: user → protocol approval or protocol → router approval?**  
Either can matter, but protocol → external router approval can expose pooled user funds and therefore often deserves stronger scrutiny.

---

# 8. Weird / non-standard ERC20s and callback surfaces

Core rule:

> `IERC20` shape does not guarantee standard return behavior, standard economics, or standard control flow.

## 8.1 False-return token

Some tokens can return `false` instead of reverting.

Unsafe:

```solidity
token.transfer(user, amount); // return ignored
paid[user] = true;
```

Protocol state can say the payment succeeded even when the token reported failure.

`SafeERC20` rejects explicit `false` returns.

## 8.2 No-return token

Some legacy tokens return no data for transfer operations.

A direct typed call expecting `bool` may be incompatible.

`SafeERC20` accepts:

```text
successful call + no return data
```

while still rejecting an explicit decoded `false`.

## 8.3 `SafeERC20` is not economic validation

```text
SafeERC20 answers:
"Did the token interaction report success in a compatible way?"

Balance deltas answer:
"What actually moved?"
```

Do not confuse the two.

## 8.4 Fee-on-transfer accounting

Vulnerable deposit:

```solidity
token.safeTransferFrom(user, address(this), amount);
balances[user] += amount;
```

If the token transfers less than requested:

```text
requested = 100
received  = 98
credited  = 100
```

The protocol creates an underbacked liability.

Safer balance-delta model:

```solidity
uint256 beforeBalance = token.balanceOf(address(this));
token.safeTransferFrom(user, address(this), amount);
uint256 received = token.balanceOf(address(this)) - beforeBalance;
```

Then credit `received` if variable-receipt tokens are supported.

Alternatively, explicitly reject non-exact tokens when your accounting model requires exact transfer semantics.

## 8.5 Token callbacks

A token call is an external interaction:

```solidity
token.transferFrom(...);
```

can execute arbitrary token code and potentially reenter the protocol.

Lab observation:

```text
token transfer completed
protocol token balance changed
callback runs
internal deposit accounting not yet updated
```

So even `SafeERC20.safeTransferFrom` is still a reentrancy boundary.

## Senior Q&A

**Q: Does `SafeERC20` make fee-on-transfer tokens safe?**  
No. It normalizes call/return behavior. Economic correctness still requires balance-delta accounting or explicit rejection.

**Q: Why treat ERC20 calls as callbacks even though ERC20 has no callback in the base standard?**  
Because the called token contract is arbitrary executable code and can implement extended/malicious behavior.

---

# 9. Signature replay and EIP-712 domain separation

A signature can be cryptographically valid and still be insecure if it is valid in too many contexts.

Senior framing:

> A signed authorization should be valid for the intended action, intended subject, intended contract/chain, intended time window, and intended number of uses.

## 9.1 Same-contract replay

Vulnerable signed message:

```text
recipient
amount
```

If the contract never consumes unique state, the same signature can be submitted repeatedly.

```text
claim #1 -> +100
claim #2 -> +100
claim #3 -> +100
```

## 9.2 Nonce protection

Sign:

```text
recipient
amount
nonce
```

and consume:

```solidity
nonces[recipient] = nonce + 1;
```

Old signature for nonce `0` becomes invalid when current nonce is `1`.

## 9.3 Used digest / order ID

Alternative one-time model:

```solidity
mapping(bytes32 => bool) used;
```

Useful for independent one-shot authorizations.

```text
nonce        -> ordered sequence
used digest  -> independent one-time authorization
```

## 9.4 EIP-712 domain separation

Mental digest:

```text
keccak256(
  0x1901
  || domainSeparator
  || structHash
)
```

Useful domain fields:

```text
name
version
chainId
verifyingContract
```

These bind otherwise identical messages to a specific application context.

## 9.5 Type hash = action separation

```text
Claim(address recipient,uint256 amount,...)
```

and

```text
Withdraw(address recipient,uint256 amount,...)
```

produce different `TYPEHASH` values.

Therefore a signature intended for one action should not validate for another.

## 9.6 Deadline

Nonce controls:

```text
how many times?
```

Deadline controls:

```text
until when?
```

They solve different problems.

## 9.7 EIP-712 does not provide replay protection alone

Perfect domain separation does not stop repeated use inside the same domain.

You still need:

```text
nonce
used order ID
used digest
salt / unique authorization identifier
```

depending on the protocol model.

## 9.8 Signature front-running

If a signed payload says:

```text
recipient = Alice
```

and Bob submits it first, Bob may only be paying the gas while Alice still receives the authorized outcome.

Therefore:

```text
front-running a signature
!=
automatically stealing its result
```

Ask whether transaction submitter identity matters to the signed semantics.

## Senior Q&A

**Q: What does domain separation solve?**  
It limits where/what a signature is valid—application, contract, chain, type/version context.

**Q: What does a nonce solve?**  
Reuse within that domain.

**Q: Why include `verifyingContract`?**  
So a signature intended for contract A does not automatically authenticate the same message in contract B.

---

# 10. ECDSA, ERC-1271 and permit validation mistakes

These answer different authentication questions:

```text
ECDSA
→ which EOA key signed this digest?

ERC-1271
→ does this contract account currently consider this signature valid?

ERC-2612 permit
→ did the token owner authorize this spender allowance?
```

Do not treat them as interchangeable.

## 10.1 Raw `ecrecover` zero-address pitfall

`ecrecover` can return `address(0)` for malformed signatures.

Vulnerable:

```solidity
return ecrecover(digest, v, r, s) == expectedSigner;
```

If `expectedSigner == address(0)`, malformed input can accidentally validate.

Prefer mature validation such as OpenZeppelin `ECDSA` and explicitly reject impossible/zero signer states where relevant.

## 10.2 EOA-only validation vs smart wallets

```solidity
ECDSA.recover(digest, signature) == signer
```

works if `signer` is an EOA.

It cannot authenticate a Safe-like smart-account address because there is no private key whose ECDSA recovery equals the contract address.

## 10.3 ERC-1271

ERC-1271 standardizes:

```solidity
isValidSignature(bytes32 hash, bytes signature)
```

A valid contract signature returns the magic value:

```text
0x1626ba7e
```

ERC-1271 standardizes the **interface**, not the internal cryptographic policy.

A wallet may validate using:

```text
single owner ECDSA
multisig threshold
session keys
BLS
custom policy
other contract state
```

The application asks:

```text
"Contract account, do YOU currently accept this authorization?"
```

## 10.4 SignatureChecker

OpenZeppelin `SignatureChecker.isValidSignatureNow` provides a useful abstraction:

```text
EOA signer
→ ECDSA validation

contract signer
→ ERC-1271 validation
```

## 10.5 ERC-1271 validity can change over time

Example:

```text
wallet owner = Alice
Alice signature → valid

wallet owner changes to Bob
same digest + same signature → invalid
```

Contract-signature validity is therefore partly **state-dependent**.

This differs from the pure mathematical fact of an ECDSA signature recovering a specific EOA.

## 10.6 ERC-2612 permit semantics

Permit is essentially signed `approve`.

It authorizes:

```text
allowance[owner][spender] = value
```

It does **not** inherently authorize:

```text
deposit()
borrow()
swap()
withdraw()
```

Those are separate business operations.

## 10.7 Permit can be submitted by anyone

`msg.sender` is not part of ERC-2612 permit authorization.

An observer can submit Alice's permit before Alice's intended transaction.

That does not redirect the allowance if the signed spender is still the intended protocol.

## 10.8 Permit front-running griefing

Naive integration:

```solidity
permit(...);          // must succeed
transferFrom(...);
```

Flow:

```text
Alice signs permit nonce 0
attacker submits permit first
allowance becomes valid
nonce becomes 1
Alice's depositWithPermit calls same permit
permit reverts because nonce 0 is consumed
whole deposit reverts
```

No theft occurred. The permit's intended allowance already exists, but strict coupling creates a DoS/griefing vector.

Safer integration:

```solidity
try token.permit(...) {
} catch {
}

token.safeTransferFrom(owner, address(this), amount);
```

The final security decision is whether `transferFrom` is authorized and succeeds.

Cases:

```text
permit succeeds
→ allowance established
→ transferFrom succeeds

permit already front-run
→ permit fails/caught
→ existing allowance enables transferFrom

invalid permit + no allowance
→ permit fails/caught
→ transferFrom fails
→ whole operation reverts
```

So permit remains useful: it normally removes the need for a separate `approve` transaction.

## 10.9 ERC-2612 and contract wallets

Do not assume standard ERC-2612 supports ERC-1271 owners.

Standard permit is ECDSA-oriented: a Safe contract does not have an ECDSA private key whose recovered address equals the Safe address.

Therefore protocols should generally keep a normal non-permit entry point in addition to permit-assisted convenience flows.

## 10.10 DAI-style permit

Canonical DAI permit differs from ERC-2612.

### ERC-2612

```solidity
permit(
    owner,
    spender,
    value,
    deadline,
    v,
    r,
    s
)
```

Signed structure:

```text
Permit(owner, spender, value, nonce, deadline)
```

Effect:

```text
allowance = value
```

### DAI-style

```solidity
permit(
    holder,
    spender,
    nonce,
    expiry,
    allowed,
    v,
    r,
    s
)
```

Signed structure:

```text
Permit(holder, spender, nonce, expiry, allowed)
```

Effect:

```text
allowed = true  -> allowance = uint256.max
allowed = false -> allowance = 0
```

Important compatibility lesson:

```text
"supports permit"
!=
"implements IERC20Permit / ERC-2612 ABI"
```

DAI-style permit has different fields, selector, and semantics.

Also remember the DAI-style expiry convention:

```text
expiry == 0
→ no expiry restriction
```

for the canonical behavior studied in the lab.

## Senior Q&A

**Q: Why is ERC-1271 trusted if the contract can return the magic value however it wants?**  
Because the contract account itself defines its authorization policy. ERC-1271 is not a universal proof algorithm; it is a standard way for an application to ask the account whether the signature is valid under that account's rules.

**Q: Does permit authenticate the deposit transaction?**  
No. It authenticates an allowance. The protocol must independently define and enforce deposit semantics.

**Q: Why catch permit failure? Doesn't that allow replay?**  
The token itself rejects replay. Catching failure prevents a previously submitted valid permit from griefing a higher-level operation when the required allowance already exists. The subsequent `transferFrom` remains the asset-authorization check.

**Q: What is the DAI permit interview trap?**  
DAI-style permit is not standard ERC-2612: it uses `holder/nonce/expiry/allowed`, and `allowed=true` grants max allowance rather than an arbitrary signed amount.

---

# Cross-topic senior review heuristics

## Authentication

- Never use `tx.origin` for authorization.
- Distinguish EOA signatures from contract-account signatures.
- Treat signature context as part of the authorization: nonce, type, contract, chain, version, deadline.
- Do not interpret permit as business-operation intent.

## External interactions

Treat every external call as hostile until proven otherwise:

```text
ETH call
ERC20 call
router call
oracle call
callback
ERC-1271 validation call
proxy delegatecall
```

Ask:

- Can it reenter?
- Can it return false/no data/malformed data?
- Can it succeed without doing what we expect?
- Can it mutate another shared dependency?
- What state is temporarily inconsistent while it runs?

## Accounting

Separate:

```text
physical assets
protocol-accounted assets
user liabilities
requested transfer amount
actual sender spend
actual recipient receipt
```

Never collapse these concepts without an explicit invariant.

## Authority / blast radius

For any approval, role, signature, router, or implementation address ask:

```text
Who gets authority?
Over what assets/state?
For how much?
For how long?
Can that authority be upgraded or transferred?
How is it revoked?
```

## Upgradeability

- Storage layout is persistent protocol state.
- `delegatecall` executes foreign code over local storage.
- Use standard implementation slots.
- Initialization and upgrade authorization deserve the same scrutiny as business logic.

---

# Fast interview refresh — senior questions & answers

## 1. Why is `abi.encodePacked` dangerous with multiple dynamic arguments?
Because boundaries are not encoded, so different tuples can produce identical packed bytes and therefore identical hashes.

## 2. `msg.sender` vs `tx.origin`?
`msg.sender` is the immediate caller. `tx.origin` is the original EOA and persists through intermediate contracts, making it unsafe for authentication.

## 3. Can a contract receive ETH despite a reverting `receive()`?
Yes. Raw balance can change outside normal deposit logic; therefore `address(this).balance` should not automatically represent protocol accounting.

## 4. What is wrong with ignoring `(bool success,) = target.call(...)`?
The protocol may update state as if an interaction succeeded when the external call actually failed.

## 5. Can low-level `call` return true when no intended function ran?
Yes—for example when calling an EOA. EVM-level success is weaker than application-level success.

## 6. What storage does `delegatecall` use?
The caller/proxy's storage. It runs the callee's code in the caller's execution context.

## 7. Why do proxy storage collisions happen?
Storage slots are positional. Implementation variable names do not protect proxy slots.

## 8. What is cross-function reentrancy?
A callback enters a different function that shares the same temporarily inconsistent state/invariant.

## 9. What is read-only reentrancy?
A callback reads an intermediate state and another protocol consumes that incorrect view, even though the source protocol later restores consistency.

## 10. CEI vs `nonReentrant`?
CEI minimizes stale-state windows for a particular operation; a reentrancy guard can protect a shared invariant across multiple entry points. They are complementary.

## 11. Why can max ERC20 approval be dangerous?
It creates long-lived authority over current and future balances, increasing blast radius if the spender is compromised.

## 12. Why did `SafeERC20.safeDecreaseAllowance` read the test contract's allowance instead of Alice's?
Because it changes the calling contract's own allowance and internally uses `address(this)` as allowance owner.

## 13. What does `SafeERC20` protect against?
Common ERC20 call/return incompatibilities such as false or no-return behavior. It does not guarantee economic transfer amounts.

## 14. How do you support fee-on-transfer deposits safely?
Either reject them explicitly or credit based on actual balance delta rather than requested amount.

## 15. Why can `transferFrom` be a reentrancy boundary?
The token is arbitrary external code and can call back before the protocol finishes its own state transition.

## 16. Does EIP-712 prevent replay?
No. It provides structured hashing and domain separation. Replay still requires application-level nonce/order/digest consumption.

## 17. What should an EIP-712 domain bind?
Typically application name/version, chain ID, and verifying contract, plus typed message/action semantics through the struct type hash.

## 18. Why use different type hashes for `Claim` and `Withdraw`?
To prevent one signed action from being interpreted as another even when fields have similar types/values.

## 19. Why prefer `ECDSA.recover` to raw `ecrecover`?
It handles malformed/non-canonical signatures more safely; raw `ecrecover` can return `address(0)` on invalid input.

## 20. What is ERC-1271?
A standard interface allowing a smart-contract account to define whether a given hash/signature is valid. The internal validation policy is contract-defined.

## 21. Why can ERC-1271 validity change?
Because wallet state/policy can change—for example owner or multisig threshold changes.

## 22. What does ERC-2612 permit authorize?
A token allowance for a spender. It does not inherently authorize a deposit, swap, or other protocol action.

## 23. Why can anyone submit a permit?
Permit validation is based on the signed owner/spender/value/nonce/deadline data, not transaction `msg.sender`.

## 24. Why can strict `permit(); action();` composition be griefed?
Another party can submit the permit first, consuming its nonce. Requiring the same permit to succeed again makes the higher-level action revert even though the allowance already exists.

## 25. Why does best-effort permit not weaken token authorization?
Because the subsequent `transferFrom` still must succeed. If there is no valid allowance, the operation reverts.

## 26. ERC-2612 vs DAI-style permit?
ERC-2612 signs an arbitrary `value`; DAI-style signs `allowed` and maps it to either max allowance or zero, with a different ABI/type hash.

## 27. Does ERC-2612 automatically support Safe / ERC-1271 wallets?
No. Standard permit is generally ECDSA-owner oriented. Smart-wallet support must be handled separately or by a different permit mechanism.

---

# Two-minute checklist before reviewing a contract

```text
ENCODING
[ ] Any ambiguous abi.encodePacked hashes?

AUTH
[ ] Any tx.origin authentication?
[ ] Any unchecked zero signer / raw ecrecover?
[ ] EOA-only signature assumptions where smart wallets matter?
[ ] Nonces / deadlines / domain separation correct?

EXTERNAL CALLS
[ ] Return values checked?
[ ] Reentrancy boundary identified?
[ ] Shared-state cross-function reentry considered?
[ ] View/read-only reentry relevant?

ASSET ACCOUNTING
[ ] Raw ETH/token balance confused with protocol accounting?
[ ] Requested amount confused with received amount?
[ ] Fee-on-transfer / weird-token behavior intentionally supported or rejected?

ALLOWANCES
[ ] Exact vs long-lived approval intentional?
[ ] External spender trust/blast radius acceptable?
[ ] Permit treated as allowance authorization, not business intent?

UPGRADEABILITY
[ ] delegatecall/storage layout safe?
[ ] implementation slot standardized?
[ ] successful returndata/revert data correctly forwarded?
```

---

# What comes next

The first ten labs establish the Solidity/EVM, control-flow, token-integration, and authentication foundations needed before moving into **protocol-economic security**.

The next phase should shift from local implementation mistakes toward adversarial DeFi state and pricing:

```text
#11 oracle manipulation
#12 slippage / frontrunning / swap protection
#13 precision, rounding, shares and accounting attacks
#14 ERC-4626 inflation / donation attack
#15 lending/protocol invariants and attack sequences
```

That second half should be treated as a companion guide rather than appended indefinitely to this file.

---

## Reference standards / libraries

Useful primary references for topics covered here:

- Solidity ABI specification — encoding / packed encoding
- ERC-20 / EIP-20
- ERC-1967 — proxy storage slots
- EIP-1153 — transient storage
- EIP-712 — typed structured data hashing and signing
- EIP-1271 — contract signature validation
- EIP-2612 — ERC20 permit
- OpenZeppelin `ECDSA`, `EIP712`, `SignatureChecker`, `SafeERC20`, `ERC20Permit`, proxy utilities

For this repository, the executable Foundry labs under `src/security/` and `test/security/` remain the source of truth for the concrete demonstrations.
