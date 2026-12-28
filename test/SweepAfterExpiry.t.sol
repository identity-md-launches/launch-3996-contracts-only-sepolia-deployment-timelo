// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";
import {DropFixture} from "./utils/DropFixture.sol";

contract RejectingRecipient {
    receive() external payable {
        revert("no thanks");
    }
}

/// @notice An owner contract that tries to sweep a second time from inside the ETH transfer.
contract ReenteringOwner {
    TimeLockMerkleDropH24 public immutable drop;
    bool public swallow;
    uint256 public attempts;
    bytes public lastReentryError;

    constructor(TimeLockMerkleDropH24 drop_) {
        drop = drop_;
    }

    function accept() external {
        drop.acceptOwnership();
    }

    function sweep(bool swallow_) external {
        swallow = swallow_;
        drop.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        ++attempts;
        if (swallow) {
            try drop.sweepAfterExpiry(payable(address(this))) {}
            catch (bytes memory reason) {
                lastReentryError = reason;
            }
        } else {
            drop.sweepAfterExpiry(payable(address(this)));
        }
    }
}

contract SweepAfterExpiryTest is DropFixture {
    address payable internal sink = payable(makeAddr("sink"));

    function _fund(uint256 amount) internal {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok);
    }

    // ---------------------------------------------------------------------------------------------
    // Receiving ETH
    // ---------------------------------------------------------------------------------------------

    function test_ReceiveAcceptsEthAndEmits() public {
        vm.deal(alice, 3 ether);
        vm.expectEmit(true, true, true, true, address(drop));
        emit NativeReceived(alice, 2 ether);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 2 ether}("");
        assertTrue(ok);
        assertEq(address(drop).balance, 2 ether);
    }

    /// `transfer` forwards only 2300 gas; the receive hook must fit in it.
    function test_ReceiveWorksWithTransferStipend() public {
        vm.deal(address(this), 1 ether);
        payable(address(drop)).transfer(1 ether);
        assertEq(address(drop).balance, 1 ether);
    }

    function test_EthWithUnknownCalldataIsRefused() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(drop).call{value: 1 ether}(hex"deadbeef");
        assertFalse(ok);
        (ok,) = address(drop).call(hex"deadbeef");
        assertFalse(ok);
        assertEq(address(drop).balance, 0);
    }

    function test_ViewsAndSweepAreNotPayable() public {
        vm.deal(OWNER, 1 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{value: 1 wei}(abi.encodeCall(TimeLockMerkleDropH24.sweepAfterExpiry, (sink)));
        assertFalse(ok);
    }

    // ---------------------------------------------------------------------------------------------
    // Time gate
    // ---------------------------------------------------------------------------------------------

    function test_SweepRevertsOneSecondBeforeExpiry() public {
        _fund(5 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH24.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(address(drop).balance, 5 ether);
        assertEq(sink.balance, 0);
    }

    function test_SweepRevertsBeforeUnlockAndInsideWindow() public {
        _fund(5 ether);
        uint256[4] memory moments = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, UNLOCK_AT + 12 hours];
        for (uint256 i; i < moments.length; ++i) {
            vm.warp(moments[i]);
            vm.expectRevert(TimeLockMerkleDropH24.NotYetExpired.selector);
            vm.prank(OWNER);
            drop.sweepAfterExpiry(sink);
        }
        assertEq(address(drop).balance, 5 ether);
    }

    function test_SweepSucceedsExactlyAtExpiry() public {
        _fund(5 ether);
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit SweptAfterExpiry(sink, 5 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(address(drop).balance, 0);
        assertEq(sink.balance, 5 ether);
    }

    function testFuzz_SweepRevertsBeforeExpiry(uint256 timestamp, uint96 amount) public {
        _fund(amount);
        vm.warp(bound(timestamp, 0, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH24.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(address(drop).balance, amount);
    }

    function testFuzz_SweepMovesWholeBalanceAfterExpiry(uint256 timestamp, uint96 amount, uint96 sinkHad) public {
        _fund(amount);
        vm.deal(sink, sinkHad);
        vm.warp(bound(timestamp, EXPIRES_AT, type(uint256).max));
        vm.expectEmit(true, true, true, true, address(drop));
        emit SweptAfterExpiry(sink, amount);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(address(drop).balance, 0);
        assertEq(sink.balance, uint256(sinkHad) + amount);
    }

    // ---------------------------------------------------------------------------------------------
    // Owner gate
    // ---------------------------------------------------------------------------------------------

    function test_SweepRevertsForNonOwnerAfterExpiry() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vm.prank(alice);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 ether);
    }

    /// The deployer has no rights: the owner is the launch owner, not `msg.sender` of the constructor.
    function test_SweepRevertsForDeployer() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        drop.sweepAfterExpiry(sink);
    }

    function testFuzz_SweepRevertsForNonOwnerAtAnyTime(address caller, uint256 timestamp, address payable to) public {
        vm.assume(caller != OWNER);
        _fund(1 ether);
        vm.warp(timestamp);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
        vm.prank(caller);
        drop.sweepAfterExpiry(to);
        assertEq(address(drop).balance, 1 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Recipient handling
    // ---------------------------------------------------------------------------------------------

    function test_SweepRevertsForZeroRecipient() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
    }

    function test_SweepRevertsForSelfRecipient() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.InvalidRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(drop)));
    }

    function test_SweepRevertsWhenRecipientRefuses() public {
        _fund(1 ether);
        RejectingRecipient rejecting = new RejectingRecipient();
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(drop).balance, 1 ether);

        // A refusing recipient blocks nothing: the owner sweeps to another address.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(sink.balance, 1 ether);
    }

    function test_SweepWithZeroBalanceIsANoOp() public {
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit SweptAfterExpiry(sink, 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(sink.balance, 0);
    }

    function test_EthArrivingAfterExpiryCanBeSweptAgain() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT + 1 days);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);

        _fund(2 ether);
        vm.warp(EXPIRES_AT + 400 days);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);
        assertEq(sink.balance, 3 ether);
        assertEq(address(drop).balance, 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Reentrancy
    // ---------------------------------------------------------------------------------------------

    function _installReenteringOwner() internal returns (ReenteringOwner attacker) {
        attacker = new ReenteringOwner(drop);
        vm.prank(OWNER);
        drop.transferOwnership(address(attacker));
        attacker.accept();
        assertEq(drop.owner(), address(attacker));
    }

    function test_ReentrantSweepIsBlockedAndPaysOnce() public {
        _fund(4 ether);
        ReenteringOwner attacker = _installReenteringOwner();
        vm.warp(EXPIRES_AT);
        attacker.sweep(true);

        assertEq(attacker.attempts(), 1);
        assertEq(
            attacker.lastReentryError(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
        );
        assertEq(address(attacker).balance, 4 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_ReentrantSweepThatBubblesFailsWholeSweep() public {
        _fund(4 ether);
        ReenteringOwner attacker = _installReenteringOwner();
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH24.SweepFailed.selector);
        attacker.sweep(false);
        assertEq(address(drop).balance, 4 ether);
        assertEq(address(attacker).balance, 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Sweep and claims are independent
    // ---------------------------------------------------------------------------------------------

    function test_SweepDoesNotTouchClaimRecords() public {
        vm.deal(address(treeDrop), 1 ether);
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(2, leaves[2], _proof(2));

        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(sink);

        assertEq(sink.balance, 1 ether);
        assertTrue(treeDrop.isClaimed(2));
        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(2);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[2]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // Ownership
    // ---------------------------------------------------------------------------------------------

    function test_OwnershipHandoverIsTwoStep() public {
        vm.prank(OWNER);
        drop.transferOwnership(alice);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.pendingOwner(), alice);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        vm.prank(bob);
        drop.acceptOwnership();

        vm.prank(alice);
        drop.acceptOwnership();
        assertEq(drop.owner(), alice);
        assertEq(drop.pendingOwner(), address(0));

        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OWNER));
        vm.prank(OWNER);
        drop.sweepAfterExpiry(sink);

        vm.prank(alice);
        drop.sweepAfterExpiry(sink);
        assertEq(sink.balance, 1 ether);
    }

    function test_TransferOwnershipRevertsForNonOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vm.prank(alice);
        drop.transferOwnership(alice);
    }

    function test_RenounceOwnershipIsDisabled() public {
        vm.expectRevert(TimeLockMerkleDropH24.RenounceDisabled.selector);
        vm.prank(OWNER);
        drop.renounceOwnership();
        assertEq(drop.owner(), OWNER);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vm.prank(alice);
        drop.renounceOwnership();
    }
}
