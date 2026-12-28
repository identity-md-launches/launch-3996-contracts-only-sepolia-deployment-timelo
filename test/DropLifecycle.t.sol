// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev Exercise a contract payout that needs storage writes and sends one wei back during the sweep.
contract ReturningRecipient {
    uint256 public received;

    receive() external payable {
        received += msg.value;
        (bool ok,) = msg.sender.call{value: 1 wei}("");
        require(ok, "return payment failed");
    }
}

contract DropLifecycleTest is DropFixture, WalletGas {
    function setUp() public override {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);
        super.setUp();
    }

    /// @dev Spread the fixture's leaves over any index, so neighbouring slots hold different leaves.
    function _leafFor(uint256 index) private view returns (bytes32 leaf, bytes32[] memory proof) {
        uint256 position = index % LEAF_COUNT;
        return (leaves[position], _proof(position));
    }

    function _assertRecord(uint256 index, address who, uint256 at) private view {
        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(index);
        assertEq(treeDrop.isClaimed(index), at != 0);
        assertEq(claimant, who);
        assertEq(leaf, at == 0 ? bytes32(0) : leaves[index % LEAF_COUNT]);
        assertEq(claimedAt, at);
    }

    function _recordClaim(uint256 index, address who, uint64 at) private {
        (bytes32 leaf, bytes32[] memory proof) = _leafFor(index);
        vm.recordLogs();
        vm.prank(who, OWNER);
        treeDrop.claim(index, leaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(treeDrop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(24)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(who))));
        assertEq(logs[0].data, abi.encode(leaf, at));
        _assertRecord(index, who, at);
    }

    /// @dev The root is public, so it must not work as a leaf, with no path or with a made-up one.
    function _assertRootIsNotClaimable(TimeLockMerkleDropH24 target, uint256 index) private {
        bytes32 root = target.MERKLE_ROOT();
        bytes32[] memory extra = new bytes32[](1);
        extra[0] = root;
        assertFalse(target.verifyLeaf(root, extra));
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        target.claim(index, root, extra);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        target.claim(index, root, _noProof());
        assertFalse(target.isClaimed(index));
    }

    function test_FundedDropAcrossBothWindowEdges() public {
        (bytes32 leaf, bytes32[] memory proof) = _leafFor(255);
        payable(address(treeDrop)).transfer(1 ether);
        assertEq(treeDrop.symbol(), "TLMD24");
        assertEq(treeDrop.EXPIRES_AT() - treeDrop.UNLOCK_AT(), 86_400);
        assertFalse(treeDrop.isWindowOpen());
        assertTrue(treeDrop.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH24.NotYetUnlocked.selector);
        treeDrop.claim(255, leaf, proof);
        _assertRecord(255, address(0), 0);

        vm.warp(UNLOCK_AT);
        assertTrue(treeDrop.isWindowOpen());
        _assertRootIsNotClaimable(drop, 255);
        _assertRootIsNotClaimable(treeDrop, 255);
        _assertRecord(255, address(0), 0);
        _recordClaim(255, alice, uint64(UNLOCK_AT));

        vm.warp(EXPIRES_AT - 1);
        assertTrue(treeDrop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(255, bytes32(0), _noProof());
        _recordClaim(256, bob, uint64(EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH24.NotYetExpired.selector);
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(payable(alice));
        assertEq(address(treeDrop).balance, 1 ether);

        vm.warp(EXPIRES_AT);
        assertFalse(treeDrop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(255, bytes32(0), _noProof());
        (leaf, proof) = _leafFor(257);
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        treeDrop.claim(257, leaf, proof);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        vm.prank(bob, OWNER);
        treeDrop.sweepAfterExpiry(payable(bob));
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(payable(alice));

        assertEq(alice.balance, 1 ether);
        assertEq(bob.balance, 0);
        assertEq(address(treeDrop).balance, 0);
        assertEq(treeDrop.totalSupply(), 0);
        _assertRecord(255, alice, UNLOCK_AT);
        _assertRecord(256, bob, EXPIRES_AT - 1);
        _assertRecord(257, address(0), 0);
    }

    function _expectUnsupported(bytes memory data) private {
        vm.prank(OWNER);
        (bool ok,) = address(treeDrop).call(data);
        assertFalse(ok, "unexpected privileged entry point");
    }

    function test_OwnerCannotUseStandardPauseMintOrUpgradeCalls() public {
        vm.warp(UNLOCK_AT);
        _expectUnsupported(abi.encodeWithSignature("pause()"));
        _expectUnsupported(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        _expectUnsupported(abi.encodeWithSignature("upgradeTo(address)", address(drop)));
        _expectUnsupported(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(drop), bytes("")));
        assertEq(treeDrop.totalSupply(), 0);
        assertEq(treeDrop.MERKLE_ROOT(), treeRoot);
        assertTrue(treeDrop.isWindowOpen());
        _recordClaim(0, alice, uint64(UNLOCK_AT));
    }

    function test_PrefundedCreate2AtExpiry() public {
        bytes32 salt = keccak256("Hour 24 deployment test");
        address predicted =
            vm.computeCreate2Address(salt, keccak256(type(TimeLockMerkleDropH24).creationCode), address(this));
        payable(predicted).transfer(1 wei);
        vm.warp(EXPIRES_AT);
        TimeLockMerkleDropH24 late = new TimeLockMerkleDropH24{salt: salt}();
        assertEq(address(late), predicted);
        assertEq(late.owner(), OWNER);
        assertEq(late.MERKLE_ROOT(), PRODUCTION_ROOT);
        assertFalse(late.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        late.claim(0, PRODUCTION_ROOT, _noProof());
        vm.prank(OWNER);
        late.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
        assertEq(predicted.balance, 0);
    }

    /// Only the record timestamp is uint64. A later clock with the same low bits must stay expired.
    function testFuzz_DeploymentAndTimeGatesUseFullTimestamp(uint192 high, uint64 low) public {
        uint256 timestamp =
            (bound(uint256(high), 1, type(uint192).max) << 64) | bound(uint256(low), UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(timestamp);
        TimeLockMerkleDropH24 late = new TimeLockMerkleDropH24();
        assertFalse(late.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH24.DropExpired.selector);
        late.claim(0, PRODUCTION_ROOT, _noProof());
        payable(address(late)).transfer(1 wei);
        vm.prank(OWNER);
        late.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
    }

    /// Two indices differing by just one bit exercise both in-word offsets and high word bits.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_OneBitApartIndicesRetainDistinctRecords(uint256 index, uint8 bit, uint256 timeSeed) public {
        uint256 other = index ^ (uint256(1) << bit);
        uint256 when = bound(timeSeed, UNLOCK_AT, EXPIRES_AT - 2);
        (bytes32 leaf, bytes32[] memory proof) = _leafFor(index);
        (bytes32 otherLeaf, bytes32[] memory otherProof) = _leafFor(other);
        vm.warp(when);
        vm.prank(alice);
        treeDrop.claim(index, leaf, proof);
        _assertRecord(other, address(0), 0);

        vm.warp(when + 1);
        vm.prank(bob);
        treeDrop.claim(other, otherLeaf, otherProof);
        vm.expectRevert(TimeLockMerkleDropH24.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(index, leaf, proof);
        _assertRecord(index, alice, when);
        _assertRecord(other, bob, when + 1);
    }

    function testFuzz_OneBadSiblingLeavesSlotAvailable(uint8 position, uint8 depth, uint8 bit) public {
        uint256 index = bound(uint256(position), 0, LEAF_COUNT - 1);
        bytes32 leaf = leaves[index];
        bytes32[] memory proof = _proof(index);
        uint256 level = bound(uint256(depth), 0, proof.length - 1);
        bytes32 original = proof[level];
        proof[level] ^= bytes32(uint256(1) << bit);

        vm.warp(UNLOCK_AT);
        assertFalse(treeDrop.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH24.InvalidProof.selector);
        vm.prank(alice);
        treeDrop.claim(index, leaf, proof);
        assertFalse(treeDrop.isClaimed(index));
        (address who, bytes32 stored, uint64 at) = treeDrop.claimRecord(index);
        assertEq(who, address(0));
        assertEq(stored, bytes32(0));
        assertEq(at, 0);

        proof[level] = original;
        assertTrue(treeDrop.verifyLeaf(leaf, proof));
        vm.prank(bob);
        treeDrop.claim(index, leaf, proof);
        (who, stored, at) = treeDrop.claimRecord(index);
        assertEq(who, bob);
        assertEq(stored, leaf);
        assertEq(at, UNLOCK_AT);
    }

    function test_WalletGasForReceiveAndClaim() public {
        vm.deal(alice, 1 ether);
        assertSameAtWalletGas(alice, address(drop), 1 ether, "");
        vm.warp(UNLOCK_AT);
        assertSameAtWalletGas(alice, address(treeDrop), abi.encodeCall(treeDrop.claim, (1, leaves[1], _proof(1))));
    }

    function test_WalletGasForSweepWithReturnPayment() public {
        ReturningRecipient recipient = new ReturningRecipient();
        payable(address(drop)).transfer(1 ether);
        vm.warp(EXPIRES_AT);
        address payable to = payable(address(recipient));
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (to)));

        // The helper restores its snapshot. Check the actual transfers and both events as well.
        vm.expectEmit(address(drop));
        emit SweptAfterExpiry(to, 1 ether);
        vm.expectEmit(address(drop));
        emit NativeReceived(to, 1 wei);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(to);
        assertEq(recipient.received(), 1 ether);
        assertEq(to.balance, 1 ether - 1 wei);
        assertEq(address(drop).balance, 1 wei);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
        assertEq(address(drop).balance, 0);
    }
}
