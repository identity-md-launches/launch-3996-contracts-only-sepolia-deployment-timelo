// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Drives the drop through random sequences of time jumps, claims, deposits and sweeps, and
/// checks each call's outcome against a model of the specification.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_736_400;
    uint256 internal constant EXPIRES_AT = 1_798_822_800;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH24 public immutable drop;
    address payable public immutable sink;
    bytes32[] internal leaves;

    uint256 public deposited;
    uint256 public swept;
    uint256 public sweptBeforeExpiry;
    uint256 public mismatches;
    uint256 public claimsMade;
    uint256 public sweepsMade;

    uint256[] public claimedIndexes;
    mapping(uint256 index => bool) public modelClaimed;
    mapping(uint256 index => address) public modelClaimant;
    mapping(uint256 index => bytes32) public modelLeaf;
    mapping(uint256 index => uint256) public modelClaimedAt;

    constructor(TimeLockMerkleDropH24 drop_, bytes32[] memory leaves_, address payable sink_) {
        drop = drop_;
        sink = sink_;
        for (uint256 i; i < leaves_.length; ++i) {
            leaves.push(leaves_[i]);
        }
    }

    function claimedCount() external view returns (uint256) {
        return claimedIndexes.length;
    }

    function advanceTime(uint256 step) external {
        vm.warp(block.timestamp + bound(step, 0, 6 hours));
    }

    function claim(uint256 indexSeed, uint256 position, address caller) external {
        // A small index space, so duplicates are common, spread across bitmap words.
        uint256 index = bound(indexSeed, 0, 23) * 97;
        position = bound(position, 0, leaves.length - 1);
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bool open = block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
        bool expectSuccess = open && !modelClaimed[index];

        vm.prank(caller);
        try drop.claim(index, leaves[position], proof) {
            if (!expectSuccess) ++mismatches;
            modelClaimed[index] = true;
            modelClaimant[index] = caller;
            modelLeaf[index] = leaves[position];
            modelClaimedAt[index] = block.timestamp;
            claimedIndexes.push(index);
            ++claimsMade;
        } catch (bytes memory reason) {
            bytes4 expected = block.timestamp < UNLOCK_AT
                ? TimeLockMerkleDropH24.NotYetUnlocked.selector
                : block.timestamp >= EXPIRES_AT
                    ? TimeLockMerkleDropH24.DropExpired.selector
                    : TimeLockMerkleDropH24.AlreadyClaimed.selector;
            if (expectSuccess || bytes4(reason) != expected) ++mismatches;
        }
    }

    function claimWithBadProof(uint256 indexSeed, bytes32 leaf, address caller) external {
        uint256 index = bound(indexSeed, 0, 23) * 97;
        bool open = block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
        vm.prank(caller);
        try drop.claim(index, leaf, MerkleTreeLib.proof(leaves, 0)) {
            // Only the genuine first leaf can pass with the first leaf's proof.
            if (leaf != leaves[0] || !open || modelClaimed[index]) ++mismatches;
            modelClaimed[index] = true;
            modelClaimant[index] = caller;
            modelLeaf[index] = leaf;
            modelClaimedAt[index] = block.timestamp;
            claimedIndexes.push(index);
        } catch {}
    }

    /// The root is public: offered as a leaf with an empty proof it must never record a claim.
    function claimWithRootAndNoProof(uint256 indexSeed, address caller) external {
        uint256 index = bound(indexSeed, 0, 23) * 97;
        bytes4 expected = block.timestamp < UNLOCK_AT
            ? TimeLockMerkleDropH24.NotYetUnlocked.selector
            : block.timestamp >= EXPIRES_AT
                ? TimeLockMerkleDropH24.DropExpired.selector
                : modelClaimed[index]
                    ? TimeLockMerkleDropH24.AlreadyClaimed.selector
                    : TimeLockMerkleDropH24.InvalidProof.selector;
        vm.prank(caller);
        try drop.claim(index, drop.MERKLE_ROOT(), new bytes32[](0)) {
            ++mismatches;
        } catch (bytes memory reason) {
            if (bytes4(reason) != expected) ++mismatches;
        }
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 0, 10 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        if (ok) deposited += amount;
        else ++mismatches;
    }

    function sweepAsOwner() external {
        uint256 balance = address(drop).balance;
        bool expectSuccess = block.timestamp >= EXPIRES_AT;
        vm.prank(OWNER);
        try drop.sweepAfterExpiry(sink) {
            if (!expectSuccess) {
                ++mismatches;
                sweptBeforeExpiry += balance;
            }
            swept += balance;
            ++sweepsMade;
        } catch (bytes memory reason) {
            if (expectSuccess || bytes4(reason) != TimeLockMerkleDropH24.NotYetExpired.selector) ++mismatches;
        }
    }

    function sweepAsStranger(address caller, address payable to) external {
        if (caller == OWNER) return;
        vm.prank(caller);
        try drop.sweepAfterExpiry(to) {
            ++mismatches;
        } catch {}
    }

    function renounceAsStranger(address caller) external {
        vm.prank(caller);
        try drop.renounceOwnership() {
            ++mismatches;
        } catch {}
    }
}

contract TimeLockMerkleDropH24InvariantTest is DropFixture {
    DropHandler internal handler;
    address payable internal sink = payable(makeAddr("invariant-sink"));

    function setUp() public override {
        super.setUp();
        handler = new DropHandler(treeDrop, leaves, sink);
        // Start half a day before unlock so runs cross both edges of the window.
        vm.warp(UNLOCK_AT - 12 hours);
        targetContract(address(handler));
    }

    /// Every call behaved as the specification's model predicted.
    function invariant_BehaviourMatchesModel() public view {
        assertEq(handler.mismatches(), 0);
    }

    /// ETH only ever leaves through the owner's sweep: balance == deposits - sweeps.
    function invariant_EthIsConserved() public view {
        assertEq(address(treeDrop).balance, handler.deposited() - handler.swept());
        assertEq(sink.balance, handler.swept());
    }

    /// Nothing is swept while the window has not expired.
    function invariant_NoSweepBeforeExpiry() public view {
        assertEq(handler.sweptBeforeExpiry(), 0);
        if (block.timestamp < EXPIRES_AT) assertEq(handler.swept(), 0);
    }

    /// A recorded claim is permanent and was made inside the window.
    function invariant_ClaimRecordsArePermanent() public view {
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndexes(i);
            assertTrue(treeDrop.isClaimed(index));
            (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(index);
            assertEq(claimant, handler.modelClaimant(index));
            assertEq(leaf, handler.modelLeaf(index));
            assertEq(claimedAt, handler.modelClaimedAt(index));
            assertGe(claimedAt, UNLOCK_AT);
            assertLt(claimedAt, EXPIRES_AT);
        }
    }

    /// Indexes nobody claimed stay unclaimed.
    function invariant_UnclaimedIndexesStayEmpty() public view {
        for (uint256 slot; slot < 24; ++slot) {
            uint256 index = slot * 97;
            assertEq(treeDrop.isClaimed(index), handler.modelClaimed(index));
            assertFalse(treeDrop.isClaimed(index + 1));
        }
    }

    function invariant_FixedFacts() public view {
        assertEq(treeDrop.owner(), OWNER);
        assertEq(treeDrop.totalSupply(), 0);
        assertEq(treeDrop.isWindowOpen(), block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT);
    }
}
