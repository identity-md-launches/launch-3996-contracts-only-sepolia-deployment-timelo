// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

contract TimeLockMerkleDropH24Test is DropFixture {
    // ---------------------------------------------------------------------------------------------
    // Deployment and constants
    // ---------------------------------------------------------------------------------------------

    function test_Constants() public view {
        assertEq(drop.DROP_HOUR(), 24);
        assertEq(drop.UNLOCK_AT(), 1_798_736_400);
        assertEq(drop.EXPIRES_AT(), 1_798_822_800);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86_400);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 24 hours);
        assertEq(drop.MERKLE_ROOT(), 0xacfc730ed38a49899b4c65f3738ba955af3ca5774fa7c82504f51638c90220dc);
    }

    function test_Metadata() public view {
        assertEq(drop.name(), "TimeLockMerkleDropH24");
        assertEq(drop.symbol(), "TLMD24");
        assertEq(drop.totalSupply(), 0);
    }

    function test_OwnerIsLaunchOwnerNotDeployer() public view {
        assertEq(drop.owner(), OWNER);
        assertEq(drop.LAUNCH_OWNER(), OWNER);
        assertEq(drop.pendingOwner(), address(0));
        assertTrue(drop.owner() != address(this));
        assertTrue(drop.owner() != tx.origin);
        assertTrue(drop.owner() != address(0));
    }

    function test_OwnerIsTheSameWhoeverDeploys() public {
        vm.prank(alice, bob);
        TimeLockMerkleDropH24 other = new TimeLockMerkleDropH24();
        assertEq(other.owner(), OWNER);
    }

    function test_FreshDeploymentIsEmpty() public view {
        assertEq(address(drop).balance, 0);
        assertFalse(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    /// The constructor must deploy at any time: long before unlock, inside the window, after expiry.
    function testFuzz_ConstructorNeverRevertsOnTimestamp(uint64 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH24 fresh = new TimeLockMerkleDropH24();
        assertEq(fresh.owner(), OWNER);
        assertEq(fresh.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    function test_ConstructorDeploysAtBoundaryTimestamps() public {
        uint256[6] memory moments = [uint256(0), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT, type(uint64).max];
        for (uint256 i; i < moments.length; ++i) {
            vm.warp(moments[i]);
            assertEq(new TimeLockMerkleDropH24().owner(), OWNER);
        }
    }

    function test_ConstructorIsNotPayable() public {
        bytes memory initCode = type(TimeLockMerkleDropH24).creationCode;
        vm.deal(address(this), 1 ether);
        address created;
        assembly ("memory-safe") {
            created := create(1, add(initCode, 32), mload(initCode))
        }
        assertEq(created, address(0));
    }

    function test_RuntimeFitsEip170() public view {
        assertLe(address(drop).code.length, 24_576);
    }

    function test_DeployScriptFunction() public {
        TimeLockMerkleDropH24 deployed = new Deploy().deploy();
        assertEq(deployed.owner(), OWNER);
        assertEq(deployed.symbol(), "TLMD24");
        assertEq(deployed.MERKLE_ROOT(), PRODUCTION_ROOT);
        assertEq(address(deployed).code, address(drop).code);
    }

    // ---------------------------------------------------------------------------------------------
    // isWindowOpen
    // ---------------------------------------------------------------------------------------------

    function test_IsWindowOpenBoundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen());
    }

    function testFuzz_IsWindowOpen(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // verifyLeaf
    // ---------------------------------------------------------------------------------------------

    function test_VerifyLeafAcceptsEveryTreeLeaf() public view {
        for (uint256 i; i < LEAF_COUNT; ++i) {
            assertTrue(treeDrop.verifyLeaf(leaves[i], _proof(i)));
        }
    }

    function test_VerifyLeafRejectsLeafWithAnotherLeafsProof() public view {
        assertFalse(treeDrop.verifyLeaf(leaves[0], _proof(1)));
        assertFalse(treeDrop.verifyLeaf(leaves[3], _proof(7)));
    }

    function test_VerifyLeafRejectsTruncatedAndExtendedProofs() public view {
        bytes32[] memory full = _proof(2);
        bytes32[] memory shorter = new bytes32[](full.length - 1);
        bytes32[] memory longer = new bytes32[](full.length + 1);
        for (uint256 i; i < shorter.length; ++i) {
            shorter[i] = full[i];
        }
        for (uint256 i; i < full.length; ++i) {
            longer[i] = full[i];
        }
        longer[full.length] = leaves[5];
        assertFalse(treeDrop.verifyLeaf(leaves[2], shorter));
        assertFalse(treeDrop.verifyLeaf(leaves[2], longer));
    }

    function test_VerifyLeafIsIndependentOfTimeAndClaims() public {
        vm.warp(1);
        assertTrue(treeDrop.verifyLeaf(leaves[4], _proof(4)));
        vm.warp(UNLOCK_AT);
        treeDrop.claim(4, leaves[4], _proof(4));
        assertTrue(treeDrop.verifyLeaf(leaves[4], _proof(4)));
        vm.warp(EXPIRES_AT + 365 days);
        assertTrue(treeDrop.verifyLeaf(leaves[4], _proof(4)));
    }

    /// The production contract verifies against the production root, with the patched one unaffected.
    /// `verifyLeaf` is the plain `MerkleProof.verify` the brief asks for, so it reports the root with
    /// an empty proof as resolving; `claim` refuses that input (see test_ClaimRejectsRootWithEmptyProof).
    function test_VerifyLeafUsesProductionRoot() public view {
        assertFalse(drop.verifyLeaf(leaves[0], _proof(0)));
        assertTrue(drop.verifyLeaf(PRODUCTION_ROOT, _noProof()));
        assertFalse(treeDrop.verifyLeaf(PRODUCTION_ROOT, _noProof()));
    }

    function testFuzz_VerifyLeafMatchesReferenceComputation(bytes32 leaf, bytes32[] memory proof) public view {
        vm.assume(proof.length <= 16);
        bytes32 computed = leaf;
        for (uint256 i; i < proof.length; ++i) {
            computed = MerkleTreeLib.hashPair(computed, proof[i]);
        }
        assertEq(drop.verifyLeaf(leaf, proof), computed == PRODUCTION_ROOT);
        assertEq(treeDrop.verifyLeaf(leaf, proof), computed == treeRoot);
    }

    function testFuzz_VerifyLeafOnRandomTree(uint256 seed, uint8 sizeSeed, uint8 positionSeed) public {
        uint256 size = bound(uint256(sizeSeed), 1, 33);
        uint256 position = bound(uint256(positionSeed), 0, size - 1);
        bytes32[] memory randomLeaves = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            randomLeaves[i] = keccak256(abi.encode(seed, i));
        }
        TimeLockMerkleDropH24 randomDrop = _deployWithRoot(MerkleTreeLib.root(randomLeaves));
        bytes32[] memory proof = MerkleTreeLib.proof(randomLeaves, position);
        assertTrue(randomDrop.verifyLeaf(randomLeaves[position], proof));
        assertFalse(randomDrop.verifyLeaf(keccak256(abi.encode(randomLeaves[position])), proof));

        vm.warp(UNLOCK_AT);
        // A one-leaf tree is its own root: the only "proof" is empty, which `claim` refuses.
        if (proof.length == 0) vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(alice);
        randomDrop.claim(position, randomLeaves[position], proof);
        assertEq(randomDrop.isClaimed(position), size > 1);
    }

    // ---------------------------------------------------------------------------------------------
    // claim: time lock
    // ---------------------------------------------------------------------------------------------

    function test_ClaimRevertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        vm.prank(alice);
        treeDrop.claim(0, leaves[0], _proof(0));
        assertFalse(treeDrop.isClaimed(0));
    }

    function test_ClaimSucceedsExactlyAtUnlock() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK_AT);
        vm.expectEmit(true, true, true, true, address(treeDrop));
        emit DropClaimed(24, 0, alice, leaves[0], uint64(UNLOCK_AT));
        vm.prank(alice);
        treeDrop.claim(0, leaves[0], proof);

        assertTrue(treeDrop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[0]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function test_ClaimSucceedsOneSecondBeforeExpiry() public {
        bytes32[] memory proof = _proof(10);
        vm.warp(EXPIRES_AT - 1);
        vm.expectEmit(true, true, true, true, address(treeDrop));
        emit DropClaimed(24, 10, bob, leaves[10], uint64(EXPIRES_AT - 1));
        vm.prank(bob);
        treeDrop.claim(10, leaves[10], proof);

        assertTrue(treeDrop.isClaimed(10));
        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(10);
        assertEq(claimant, bob);
        assertEq(leaf, leaves[10]);
        assertEq(claimedAt, EXPIRES_AT - 1);
    }

    function test_ClaimRevertsExactlyAtExpiry() public {
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        vm.prank(alice);
        treeDrop.claim(0, leaves[0], _proof(0));
        assertFalse(treeDrop.isClaimed(0));
    }

    /// The contract as it deploys, with the production root. The root itself is public and is not a
    /// credential: outside the window it gets the time errors, inside it `InvalidProof`. Valid claims
    /// against the production root need the requester's leaves, which are not in this repository.
    function test_ProductionRootBoundaries() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        drop.claim(1, PRODUCTION_ROOT, _noProof());

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        drop.claim(1, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(1));

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        drop.claim(2, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(2));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        drop.claim(3, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(3));
    }

    function test_ProductionRootRejectsForeignLeaves() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
            drop.claim(i, leaves[i], _proof(i));
        }
    }

    function testFuzz_ClaimRevertsBeforeUnlock(uint256 timestamp, uint256 index, uint8 position) public {
        timestamp = bound(timestamp, 0, UNLOCK_AT - 1);
        uint256 at = bound(uint256(position), 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        treeDrop.claim(index, leaves[at], _proof(at));
        assertFalse(treeDrop.isClaimed(index));
    }

    function testFuzz_ClaimRevertsFromExpiryOn(uint256 timestamp, uint256 index, uint8 position) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        uint256 at = bound(uint256(position), 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(index, leaves[at], _proof(at));
        assertFalse(treeDrop.isClaimed(index));
    }

    function testFuzz_ClaimSucceedsAnywhereInWindow(uint256 timestamp, uint256 index, uint8 position, address claimant)
        public
    {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        uint256 at = bound(uint256(position), 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(at);
        vm.warp(timestamp);

        vm.expectEmit(true, true, true, true, address(treeDrop));
        emit DropClaimed(24, index, claimant, leaves[at], uint64(timestamp));
        vm.prank(claimant);
        treeDrop.claim(index, leaves[at], proof);

        assertTrue(treeDrop.isClaimed(index));
        (address recorded, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(index);
        assertEq(recorded, claimant);
        assertEq(leaf, leaves[at]);
        assertEq(claimedAt, timestamp);

        // Neighbouring indexes are untouched.
        unchecked {
            assertFalse(treeDrop.isClaimed(index + 1));
            assertFalse(treeDrop.isClaimed(index - 1));
            assertFalse(treeDrop.isClaimed(index + 256));
        }
    }

    /// Time checks come before the duplicate and proof checks, whatever the other arguments are.
    function test_TimeErrorsTakePrecedence() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK_AT);
        treeDrop.claim(0, leaves[0], proof);

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        treeDrop.claim(0, leaves[0], proof);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        treeDrop.claim(1, bytes32(uint256(1)), proof);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(0, leaves[0], proof);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(1, bytes32(uint256(1)), proof);
    }

    // ---------------------------------------------------------------------------------------------
    // claim: duplicates
    // ---------------------------------------------------------------------------------------------

    function test_DuplicateClaimReverts() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(3, leaves[3], proof);

        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(alice);
        treeDrop.claim(3, leaves[3], proof);
    }

    function test_DuplicateClaimRevertsForAnotherCallerLeafAndTime() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(3, leaves[3], _proof(3));

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(3, leaves[3], _proof(3));

        // A different valid leaf cannot overwrite the index either.
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(3, leaves[4], _proof(4));

        // A claimed index reports AlreadyClaimed before the proof is looked at.
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(3, bytes32(uint256(0xdead)), _noProof());

        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(3);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[3]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function testFuzz_DuplicateClaimReverts(uint256 index, uint8 first, uint8 second, uint256 gap) public {
        uint256 a = bound(uint256(first), 0, LEAF_COUNT - 1);
        uint256 b = bound(uint256(second), 0, LEAF_COUNT - 1);
        gap = bound(gap, 0, 86_399);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(index, leaves[a], _proof(a));

        vm.warp(UNLOCK_AT + gap);
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(index, leaves[b], _proof(b));

        (address claimant, bytes32 leaf,) = treeDrop.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[a]);
    }

    // ---------------------------------------------------------------------------------------------
    // claim: proofs
    // ---------------------------------------------------------------------------------------------

    function test_ClaimRevertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(0, leaves[0], _proof(1));

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(0, leaves[0], _noProof());

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(0, bytes32(0), _proof(0));

        bytes32[] memory tampered = _proof(0);
        tampered[tampered.length - 1] ^= bytes32(uint256(1));
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(0, leaves[0], tampered);

        assertFalse(treeDrop.isClaimed(0));
        (address claimant,,) = treeDrop.claimRecord(0);
        assertEq(claimant, address(0));
    }

    /// A failed proof leaves the index open for the valid claim that follows.
    function test_InvalidProofDoesNotConsumeIndex() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(bob);
        treeDrop.claim(6, leaves[6], _proof(5));

        vm.prank(alice);
        treeDrop.claim(6, leaves[6], _proof(6));
        (address claimant,,) = treeDrop.claimRecord(6);
        assertEq(claimant, alice);
    }

    function testFuzz_ClaimRevertsOnInvalidProof(uint256 index, bytes32 leaf, bytes32[] memory proof, uint256 timestamp)
        public
    {
        vm.assume(proof.length <= 16);
        bytes32 computed = leaf;
        for (uint256 i; i < proof.length; ++i) {
            computed = MerkleTreeLib.hashPair(computed, proof[i]);
        }
        vm.assume(computed != treeRoot && computed != PRODUCTION_ROOT);
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(index, leaf, proof);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        drop.claim(index, leaf, proof);
        assertFalse(treeDrop.isClaimed(index));
        assertFalse(drop.isClaimed(index));
    }

    function test_EveryLeafClaimableAtItsOwnIndex() public {
        vm.warp(UNLOCK_AT + 1 hours);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            address claimant = address(uint160(0x1000 + i));
            vm.prank(claimant);
            treeDrop.claim(i, leaves[i], _proof(i));
        }
        for (uint256 i; i < LEAF_COUNT; ++i) {
            assertTrue(treeDrop.isClaimed(i));
            (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(i);
            assertEq(claimant, address(uint160(0x1000 + i)));
            assertEq(leaf, leaves[i]);
            assertEq(claimedAt, UNLOCK_AT + 1 hours);
        }
        assertFalse(treeDrop.isClaimed(LEAF_COUNT));
    }

    // ---------------------------------------------------------------------------------------------
    // claim: packed bitmap
    // ---------------------------------------------------------------------------------------------

    function test_BitmapWordBoundaries() public {
        vm.warp(UNLOCK_AT);
        uint256[7] memory indexes = [uint256(0), 255, 256, 257, 511, 1 << 200, type(uint256).max];
        for (uint256 i; i < indexes.length; ++i) {
            assertFalse(treeDrop.isClaimed(indexes[i]));
        }
        for (uint256 i; i < indexes.length; ++i) {
            treeDrop.claim(indexes[i], leaves[i], _proof(i));
            for (uint256 j; j < indexes.length; ++j) {
                assertEq(treeDrop.isClaimed(indexes[j]), j <= i);
            }
        }
        assertFalse(treeDrop.isClaimed(1));
        assertFalse(treeDrop.isClaimed(254));
        assertFalse(treeDrop.isClaimed(258));
        assertFalse(treeDrop.isClaimed(type(uint256).max - 1));
    }

    /// Indexes 0..255 share one storage word: bit `index` of word 0.
    function test_BitmapIsPackedOneBitPerIndex() public {
        vm.warp(UNLOCK_AT);
        vm.record();
        treeDrop.claim(5, leaves[0], _proof(0));
        (, bytes32[] memory writes) = vm.accesses(address(treeDrop));
        bytes32 word;
        for (uint256 i; i < writes.length; ++i) {
            if (uint256(vm.load(address(treeDrop), writes[i])) == 1 << 5) word = writes[i];
        }
        assertTrue(word != bytes32(0), "bitmap word not found");

        treeDrop.claim(200, leaves[1], _proof(1));
        assertEq(uint256(vm.load(address(treeDrop), word)), (1 << 5) | (1 << 200));
        treeDrop.claim(256, leaves[2], _proof(2));
        assertEq(uint256(vm.load(address(treeDrop), word)), (1 << 5) | (1 << 200));
    }

    function testFuzz_ClaimsAreIndependentPerIndex(uint256 indexA, uint256 indexB) public {
        vm.assume(indexA != indexB);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(indexA, leaves[0], _proof(0));
        assertTrue(treeDrop.isClaimed(indexA));
        assertFalse(treeDrop.isClaimed(indexB));

        vm.prank(bob);
        treeDrop.claim(indexB, leaves[1], _proof(1));
        assertTrue(treeDrop.isClaimed(indexA));
        assertTrue(treeDrop.isClaimed(indexB));
        (address claimantA, bytes32 leafA,) = treeDrop.claimRecord(indexA);
        (address claimantB, bytes32 leafB,) = treeDrop.claimRecord(indexB);
        assertEq(claimantA, alice);
        assertEq(claimantB, bob);
        assertEq(leafA, leaves[0]);
        assertEq(leafB, leaves[1]);
    }

    // ---------------------------------------------------------------------------------------------
    // claim: documented properties of the requested interface (README, "Security notes")
    // ---------------------------------------------------------------------------------------------

    /// The leaf is not bound to the index: one proven leaf can be recorded under several indexes.
    function test_Documented_LeafIsNotBoundToIndex() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(0, leaves[0], _proof(0));
        vm.prank(bob);
        treeDrop.claim(77, leaves[0], _proof(0));
        assertTrue(treeDrop.isClaimed(0));
        assertTrue(treeDrop.isClaimed(77));
    }

    /// The leaf is not bound to the caller: whoever submits a proof first is the recorded claimant.
    function test_Documented_LeafIsNotBoundToCaller() public {
        vm.warp(UNLOCK_AT);
        vm.prank(bob);
        treeDrop.claim(0, leaves[0], _proof(0));
        (address claimant,,) = treeDrop.claimRecord(0);
        assertEq(claimant, bob);
    }

    /// An inner node of the tree still passes as a "leaf" with the rest of its path: the contract is
    /// given a hash, not a leaf encoding, and cannot tell the two apart. Readers of the records must
    /// check the recorded leaf against the published leaf set. The root with an empty proof is refused.
    function test_Documented_InnerNodesVerifyAsLeaves() public {
        bytes32 inner = MerkleTreeLib.hashPair(leaves[0], leaves[1]);
        bytes32[] memory full = _proof(0);
        bytes32[] memory rest = new bytes32[](full.length - 1);
        for (uint256 i; i < rest.length; ++i) {
            rest[i] = full[i + 1];
        }
        assertTrue(treeDrop.verifyLeaf(inner, rest));
        assertTrue(treeDrop.verifyLeaf(treeRoot, _noProof()));

        vm.warp(UNLOCK_AT);
        treeDrop.claim(8, inner, rest);
        (, bytes32 recorded,) = treeDrop.claimRecord(8);
        assertEq(recorded, inner);

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(9, treeRoot, _noProof());
        assertFalse(treeDrop.isClaimed(9));
    }

    // ---------------------------------------------------------------------------------------------
    // claim: the public root is not a credential
    // ---------------------------------------------------------------------------------------------

    /// `MerkleProof.verify` with an empty proof is `leaf == MERKLE_ROOT`. The root is a public
    /// constant, so `claim` refuses an empty proof: a caller who knows nothing of the tree gets
    /// nothing, and the index stays free for a holder of a real leaf.
    function test_ClaimRejectsRootWithEmptyProof() public {
        vm.warp(UNLOCK_AT);

        assertTrue(drop.verifyLeaf(PRODUCTION_ROOT, _noProof()));
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(0, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(0));

        assertTrue(treeDrop.verifyLeaf(treeRoot, _noProof()));
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(bob);
        treeDrop.claim(2, treeRoot, _noProof());
        assertFalse(treeDrop.isClaimed(2));
        (address nobody, bytes32 nothing, uint64 never) = treeDrop.claimRecord(2);
        assertEq(nobody, address(0));
        assertEq(nothing, bytes32(0));
        assertEq(never, 0);

        // The holder of leaf 2 is not pre-empted.
        vm.prank(alice);
        treeDrop.claim(2, leaves[2], _proof(2));
        (address claimant, bytes32 leaf,) = treeDrop.claimRecord(2);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[2]);
    }

    function testFuzz_ClaimRejectsRootWithEmptyProof(uint256 index, address caller, uint256 timestamp) public {
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(caller);
        drop.claim(index, PRODUCTION_ROOT, _noProof());
        assertFalse(drop.isClaimed(index));

        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(caller);
        treeDrop.claim(index, treeRoot, _noProof());
        assertFalse(treeDrop.isClaimed(index));
    }

    /// No value at all passes with an empty proof, whatever the leaf.
    function testFuzz_ClaimRejectsAnyLeafWithEmptyProof(uint256 index, bytes32 leaf, uint8 position) public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(index, leaf, _noProof());
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(index, leaves[bound(uint256(position), 0, LEAF_COUNT - 1)], _noProof());
        assertFalse(treeDrop.isClaimed(index));
    }

    /// The empty-proof refusal comes last, after the time and duplicate checks, like any bad proof.
    function test_EmptyProofKeepsErrorOrder() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        treeDrop.claim(0, treeRoot, _noProof());

        vm.warp(UNLOCK_AT);
        treeDrop.claim(0, leaves[0], _proof(0));
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        treeDrop.claim(0, treeRoot, _noProof());
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        treeDrop.claim(1, treeRoot, _noProof());

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(1, treeRoot, _noProof());
    }

    /// The smallest tree that can be claimed from has two leaves: each proof is the other leaf.
    function test_TwoLeafTreeIsClaimable() public {
        bytes32[] memory pair = new bytes32[](2);
        pair[0] = keccak256("two-leaf-a");
        pair[1] = keccak256("two-leaf-b");
        TimeLockMerkleDropH24 pairDrop = _deployWithRoot(MerkleTreeLib.root(pair));

        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        pairDrop.claim(0, pair[0], MerkleTreeLib.proof(pair, 0));
        vm.prank(bob);
        pairDrop.claim(1, pair[1], MerkleTreeLib.proof(pair, 1));
        assertTrue(pairDrop.isClaimed(0));
        assertTrue(pairDrop.isClaimed(1));
    }

    /// Documented limit: a tree of one leaf is its own root, so its only leaf cannot be claimed.
    /// Such a drop would have been open to everybody anyway, the root being public.
    function test_Documented_SingleLeafTreeCannotBeClaimed() public {
        bytes32[] memory single = new bytes32[](1);
        single[0] = keccak256("only-leaf");
        TimeLockMerkleDropH24 singleDrop = _deployWithRoot(MerkleTreeLib.root(single));
        assertEq(singleDrop.MERKLE_ROOT(), single[0]);
        assertTrue(singleDrop.verifyLeaf(single[0], _noProof()));

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        singleDrop.claim(0, single[0], MerkleTreeLib.proof(single, 0));
        assertFalse(singleDrop.isClaimed(0));
    }

    // ---------------------------------------------------------------------------------------------
    // claim: no value moves
    // ---------------------------------------------------------------------------------------------

    function test_ClaimIsNotPayable() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) =
            address(treeDrop).call{value: 1 wei}(abi.encodeCall(TimeLockMerkleDropH24.claim, (0, leaves[0], _proof(0))));
        assertFalse(ok);
        assertFalse(treeDrop.isClaimed(0));
    }

    function testFuzz_ClaimNeverMovesEth(uint96 held, uint256 index, uint8 position) public {
        uint256 at = bound(uint256(position), 0, LEAF_COUNT - 1);
        vm.deal(address(treeDrop), held);
        vm.warp(UNLOCK_AT);
        uint256 before = alice.balance;
        vm.prank(alice);
        treeDrop.claim(index, leaves[at], _proof(at));
        assertEq(address(treeDrop).balance, held);
        assertEq(alice.balance, before);
    }
}
