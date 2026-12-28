# TimeLockMerkleDropH24

Hour 24 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 24 — Full Circle (360°): The Mirror Box Unmasks on the Other Side".

One standalone Solidity 0.8.24 contract, `src/TimeLockMerkleDropH24.sol`, for a contracts-only launch on
Sepolia (chain id 11155111). It is a non-token, time-locked Merkle claim vault: during one fixed 24-hour
window, anyone holding a leaf and a proof for the baked-in Merkle root can record a claim against an index.
A claim records who claimed, with which leaf and when. It mints nothing and pays nothing.

- No protocol token (`totalSupply()` is always 0), no fees, no pause switch, no proxy, no upgrade path.
- No constructor arguments. Every parameter is a compile-time constant, and the constructor never reads
  `block.timestamp`, so it deploys at any time.
- One privileged action: after expiry the owner may sweep any native ETH the contract holds.

## Deployment parameters

All of these are constants in the bytecode. None can be changed after deployment.

| Constant | Value | Meaning |
| --- | --- | --- |
| `DROP_HOUR` | `24` | Hour of the series, first topic of `DropClaimed` |
| `UNLOCK_AT` | `1798736400` | 2026-12-31T17:00:00Z, first second claims are accepted |
| `EXPIRES_AT` | `1798822800` | 2027-01-01T17:00:00Z, first second claims are refused and the sweep opens |
| window | `86400` s | `EXPIRES_AT - UNLOCK_AT`, exactly 24 hours, half-open `[UNLOCK_AT, EXPIRES_AT)` |
| `MERKLE_ROOT` | `0xacfc730ed38a49899b4c65f3738ba955af3ca5774fa7c82504f51638c90220dc` | Root claims are proven against |
| `LAUNCH_OWNER` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` | Initial `owner()`, the launch owner |
| `symbol()` / `name()` | `TLMD24` / `TimeLockMerkleDropH24` | Labels only; this is not a token |

The owner is a constant because the brief asks for zero constructor arguments and the contract is deployed
by a factory: `msg.sender` at construction is the factory and must not become the owner. Whoever deploys
the bytecode, `owner()` is the launch owner.

## Interface

| Function | Access | Behaviour |
| --- | --- | --- |
| `claim(uint256 index, bytes32 leaf, bytes32[] proof)` | anyone | Records a claim. Reverts, in this order: `NotYetUnlocked` if `block.timestamp < UNLOCK_AT`; `DropExpired` if `block.timestamp >= EXPIRES_AT`; `AlreadyClaimed` if the index is taken; `InvalidProof` if `proof` is empty or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false. On success sets the index's bit in a packed bitmap, stores `msg.sender`, the leaf and `uint64(block.timestamp)`, and emits `DropClaimed`. |
| `isWindowOpen()` | view | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT` |
| `isClaimed(uint256 index)` | view | Whether the index has a claim |
| `claimRecord(uint256 index)` | view | `(address claimant, bytes32 leaf, uint64 claimedAt)`, all zero if unclaimed |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | pure | `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`; independent of time and of claims. True for `MERKLE_ROOT` with an empty proof, which `claim` refuses (note 2) |
| `symbol()`, `name()`, `totalSupply()` | pure | `"TLMD24"`, `"TimeLockMerkleDropH24"`, `0` |
| `sweepAfterExpiry(address payable to)` | owner, `nonReentrant` | Sends the whole ETH balance to `to`. Reverts `NotYetExpired` while `block.timestamp < EXPIRES_AT`, `InvalidRecipient` for the zero address or the contract itself, `SweepFailed` if the recipient refuses. Repeatable if more ETH arrives later. |
| `receive()` | anyone | Accepts optional ETH and emits `NativeReceived` |
| `transferOwnership` / `acceptOwnership` | owner / pending owner | Two-step handover (OpenZeppelin `Ownable2Step`) |
| `renounceOwnership()` | — | Always reverts (`RenounceDisabled`): with no owner, held ETH could never be swept |

Events:

```solidity
event DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt);
event NativeReceived(address indexed from, uint256 amount);
event SweptAfterExpiry(address indexed to, uint256 amount);
```

Boundaries, each covered by a `vm.warp` test:

| `block.timestamp` | `claim` | `sweepAfterExpiry` (owner) |
| --- | --- | --- |
| `UNLOCK_AT - 1` | reverts `NotYetUnlocked` | reverts `NotYetExpired` |
| `UNLOCK_AT` | succeeds | reverts `NotYetExpired` |
| `EXPIRES_AT - 1` | succeeds | reverts `NotYetExpired` |
| `EXPIRES_AT` | reverts `DropExpired` | succeeds |

## Administrative powers and trust

- The owner can do exactly two things: sweep the ETH balance once `block.timestamp >= EXPIRES_AT`, and hand
  ownership to another address in two steps. The owner cannot claim on anyone's behalf, block or undo a
  claim, change the root or the window, pause, upgrade, or touch ETH before expiry.
- ETH sent to the contract is not owed to claimants. Claims never pay out; anything deposited goes to
  whichever address the owner names after expiry. Do not send ETH expecting it back.
- IMD deploys the launch and holds no role in the contract.

## Security notes and assumptions

These follow from the interface the brief specifies. They are covered by tests named `test_Documented_*`
and `test*ClaimRejects*`.

1. **The leaf is taken as given.** `claim` checks that `leaf` and `proof` resolve to `MERKLE_ROOT`. It does
   not derive the leaf from `index` or from `msg.sender`, because the brief fixes the root without fixing a
   leaf encoding. So:
   - the recorded claimant is whoever submitted the proof first, and a proof seen in the public mempool
     can be copied and submitted by someone else first;
   - one proven leaf can be recorded under more than one index;
   - an index can be taken by any valid leaf, not only "its own".
2. **The root is not a credential; an empty proof is refused.** `MerkleProof.verify` with an empty proof
   is the comparison `leaf == MERKLE_ROOT`, and the root is a public constant. `claim` therefore reverts
   `InvalidProof` whenever `proof` is empty, so nobody can record a claim from public constants alone.
   Two consequences:
   - **The Hour 24 tree must have at least two leaves.** In a one-leaf tree the leaf is the root and its
     only proof is empty, so that leaf can never be claimed on this contract. (Such a drop would not have
     been restricted to anyone in the first place, its one leaf being public.) The requester must confirm
     this before launch; see "Operational responsibilities".
   - `verifyLeaf(MERKLE_ROOT, [])` still returns `true`, because `verifyLeaf` is the plain
     `MerkleProof.verify` the brief specifies, while `claim` with the same input reverts.
3. **Inner nodes still verify as leaves.** With a caller-supplied leaf hash, an inner node of the tree
   passes with the remainder of its path, and those values can be read from the calldata of any mined
   claim. The contract cannot tell an inner node from a leaf without knowing the leaf encoding, which the
   brief does not give. So `isClaimed(index)` alone proves only that someone recorded a node of the tree
   at that index during the window. Anything that gives a claim meaning off chain must read the recorded
   `leaf` (from `claimRecord` or `DropClaimed`) and accept it only if it is one of the published leaves of
   the Hour 24 tree, and should decide by leaf rather than by index. No funds depend on this: a claim moves
   no value. Closing this and note 1 on chain means recomputing the leaf inside `claim` from `index` and
   `msg.sender`, which needs the requester to state the leaf encoding behind the fixed root; it is a
   decision for the requester, not a value this work can guess.
4. **Timestamps.** The window edges use `block.timestamp`, which a block proposer can shift by a few
   seconds. That only matters within seconds of either edge.
5. **Proof hashing.** OpenZeppelin `MerkleProof.verify` hashes sorted pairs with keccak256. The tree behind
   `MERKLE_ROOT` must have been built the same way (as OpenZeppelin's `merkle-tree` and `murky` do).
6. **Not audited.** Passing tests are not a security audit. An independent adversarial review should
   precede any use where the claim records carry value.

## Operational responsibilities

Requester / owner (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`):

- **Before launch, confirm the tree behind `MERKLE_ROOT` has two or more leaves.** A one-leaf tree cannot
  be claimed from on this contract (note 2), and neither the root nor that rule can be changed after
  deployment.
- Give the leaves and proofs for `MERKLE_ROOT` to the intended claimants before `UNLOCK_AT`, and state
  how a leaf is encoded. Check that the tree really hashes to the root above: the root cannot be
  corrected after deployment. A leaf with its proof works for whoever submits it, at any free index
  (note 1): hand each claimant theirs privately rather than posting all proofs in public, unless that is
  intended.
- When reading results, validate recorded leaves as described in note 3.
- Keep control of the owner key until any ETH has been swept. If ETH is ever sent to the contract, call
  `sweepAfterExpiry(to)` at or after 2027-01-01T17:00:00Z. If no ETH is sent, the owner never needs to act.
- The contract is only useful if it is live before `EXPIRES_AT`. Deployed later, it still deploys, but no
  claim can ever succeed.

Claimants:

- Claim between 2026-12-31T17:00:00Z and 2027-01-01T16:59:59Z inclusive. After that the drop is closed for
  good; there is no extension.
- A claim costs only gas on Sepolia and pays nothing.

## Deployment

IMD's deployer launches the contract through its factory from the bytecode this repository builds; no
script here broadcasts anything and no key is needed for this work. Facts for the manifest step:

- kind: `evm_contracts`; one contract, Solidity name `TimeLockMerkleDropH24` (21 characters);
- constructor arguments: none; the constructor is non-payable, reads no clock and calls no other contract;
- no libraries to link: every library function used is internal;
- compiler settings in `foundry.toml`: solc `0.8.24`, EVM version `shanghai`, optimizer on with 200 runs,
  `bytecode_hash = "none"`. Runtime size is about 3 KB.

`script/Deploy.s.sol` is a reference for local rehearsal only. It reads no environment variables, and
because the owner is a constant, the result does not depend on which account runs it.

### After launch

Nothing has to be configured: there are no setters and no values to install.

| Action | Who | When |
| --- | --- | --- |
| `sweepAfterExpiry(to)` | owner | Optional, from 2027-01-01T17:00:00Z, only if the contract holds ETH |
| `transferOwnership(newOwner)` then `acceptOwnership()` | owner, then new owner | Optional, for example to move the sweep right to a multisig |
| Explorer source verification | deployer | Open item for the launch; settings as listed above |

## Assumptions made

- The owner is the launch owner given for this launch (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`, the
  owner address the launch assignment states) and is baked in, since the brief asks for zero constructor
  arguments and a manifest with no arguments cannot pass one.
- The tree behind `MERKLE_ROOT` has two or more leaves, so every genuine proof has at least one element
  (note 2).
- "No global admin beyond the sweep" is read as allowing the owner to hand over the sweep right
  (two-step), and renouncing is disabled so ETH cannot be stranded.
- The sweep refuses the zero address and the contract itself as recipient, and succeeds as a no-op on a
  zero balance.
- `name()` and the `NativeReceived` / `SweptAfterExpiry` events are additions for readability on explorers;
  `receive()` exists so the "optional native ETH balance" the brief mentions can arrive.
- Custom errors take no arguments, so they can be matched by selector.

## Testing

```sh
forge build
forge test
forge fmt --check
```

74 tests in `test/`, run with the compiler pinned in `foundry.toml`. They read no environment variables,
keep no shared state and pass in any order.

- `TimeLockMerkleDropH24.t.sol`: constants and labels; owner is the launch owner whoever deploys; the
  constructor deploys at any timestamp (fuzz) and refuses ETH; `isWindowOpen` (fuzz); `verifyLeaf` against
  a reference computation (fuzz) and on random trees (fuzz); claim revert at `UNLOCK_AT - 1`, success at
  `UNLOCK_AT` and `EXPIRES_AT - 1`, revert at `EXPIRES_AT`, each also fuzzed over its whole range; error
  precedence; duplicate claims by the same caller, another caller, another leaf, another time (fuzz);
  wrong, truncated, extended and tampered proofs (fuzz); bitmap packing and word boundaries up to
  `type(uint256).max`; claims never move ETH; the root with an empty proof is refused for any index, caller
  and time in the window (fuzz), on the unmodified contract and on the fixture tree, leaving the index free
  for a real leaf; a two-leaf tree is claimable and a one-leaf tree is not; the documented properties above.
- `SweepAfterExpiry.t.sol`: time gate at every boundary (fuzz); owner gate for any caller at any time
  (fuzz); the deployer has no rights; whole-balance conservation (fuzz); zero, self and refusing
  recipients; repeat sweeps; a reentering owner contract is stopped by the guard; two-step ownership;
  renounce disabled.
- `Invariants.t.sol`: a handler drives random sequences of time jumps, claims, bad proofs, root-as-leaf
  attempts, deposits and sweeps across both window edges and compares every outcome with a model of the specification. Invariants:
  ETH balance equals deposits minus sweeps, nothing is swept before expiry, claim records are permanent
  and dated inside the window, unclaimed indexes stay empty.

How valid proofs are tested: the preimage of the production root belongs to the requester and is not in
this repository. `test/utils/DropFixture.sol` therefore deploys the real contract and replaces only the
32-byte root constant in its runtime code (`vm.etch`) with the root of a tree built in the tests. The
logic under test is the production bytecode; only the root differs. Every successful claim in the suite
uses a real leaf with a real proof on such a tree. The unmodified contract is tested too (constants,
window, sweep, rejection of foreign leaves, and refusal of the root itself at every boundary); a
successful claim against the production root cannot be shown here without the requester's leaves.

Tools run for this delivery: `forge build`, `forge test` (also with the verifier's fuzz seed),
`forge fmt --check`, `forge lint`. `forge lint` reports the `block.timestamp` comparisons, which are the
purpose of the contract, and two reentrancy heuristics that do not apply (`claim` makes no external call;
the sweep is guarded and emits before it sends). Slither 0.11.6 was run on the revised tree and
reported no high or medium findings; Mythril was not run.

## Layout and dependencies

```
src/TimeLockMerkleDropH24.sol   the contract
script/Deploy.s.sol             reference deployment, local rehearsal only
test/                           unit, fuzz, warp and invariant tests
lib/                            vendored dependencies, ordinary files, no submodules (see lib/VENDORED.md)
```

- OpenZeppelin Contracts v5.0.2: `MerkleProof`, `ReentrancyGuard`, `Ownable2Step`, `Ownable`, `Context`.
- forge-std v1.11.0, used by tests and the script only.
