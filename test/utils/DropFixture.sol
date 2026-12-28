// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH24} from "../../src/TimeLockMerkleDropH24.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Shared setup. `drop` is the contract exactly as it deploys, with the production root.
/// `treeDrop` is the same deployed bytecode with only the 32-byte root constant replaced by the
/// root of a tree built here, so real multi-level proofs can be exercised: the preimage of the
/// production root belongs to the requester and is not in this repository.
abstract contract DropFixture is Test {
    uint256 internal constant UNLOCK_AT = 1_798_736_400;
    uint256 internal constant EXPIRES_AT = 1_798_822_800;
    bytes32 internal constant PRODUCTION_ROOT = 0xacfc730ed38a49899b4c65f3738ba955af3ca5774fa7c82504f51638c90220dc;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant LEAF_COUNT = 11;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event NativeReceived(address indexed from, uint256 amount);
    event SweptAfterExpiry(address indexed to, uint256 amount);

    TimeLockMerkleDropH24 internal drop;
    TimeLockMerkleDropH24 internal treeDrop;
    bytes32[] internal leaves;
    bytes32 internal treeRoot;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public virtual {
        drop = new TimeLockMerkleDropH24();

        for (uint256 i; i < LEAF_COUNT; ++i) {
            // Double-hashed leaves, as OpenZeppelin's standard tree produces.
            leaves.push(keccak256(bytes.concat(keccak256(abi.encode(i, "hour-24-test-leaf")))));
        }
        treeRoot = MerkleTreeLib.root(leaves);
        treeDrop = _deployWithRoot(treeRoot);
    }

    /// @dev Deploys the production contract, then swaps every occurrence of the production root in
    /// its runtime code for `newRoot`. Storage (owner, reentrancy status) is the constructor's.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH24 patched) {
        patched = new TimeLockMerkleDropH24();
        bytes memory code = address(patched).code;
        uint256 hits;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == PRODUCTION_ROOT) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), newRoot)
                }
                ++hits;
                i += 31;
            }
        }
        require(hits > 0, "root constant not found in runtime code");
        vm.etch(address(patched), code);
        require(patched.MERKLE_ROOT() == newRoot, "root not replaced");
        require(patched.owner() == OWNER, "owner lost");
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, position);
    }

    function _noProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }
}
