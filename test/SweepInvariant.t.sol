// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";
import {DropFixture} from "./utils/DropFixture.sol";

/// @dev The three actors can be owners, nominees and payout recipients. Only the handler funds
/// the vault, so each actor's balance can be checked against their cumulative authorized payouts.
contract SweepHandler is Test {
    TimeLockMerkleDropH24 private immutable drop;
    uint256 private immutable expiry;
    address[3] private actors;

    address public current;
    address public pending;
    uint256 public deposited;
    uint256 public held;
    mapping(address => uint256) public payouts;

    constructor(TimeLockMerkleDropH24 vault, uint256 expiresAt, address[3] memory participants) {
        drop = vault;
        expiry = expiresAt;
        actors = participants;
        current = actors[0];
    }

    function advance(uint256 secondsSeed) external {
        // Stop at the last open second and at expiry even when the sampled step would skip them.
        uint256 next = block.timestamp + bound(secondsSeed, 1, 1 days);
        if (block.timestamp < expiry - 1 && next >= expiry) next = expiry - 1;
        else if (block.timestamp == expiry - 1) next = expiry;
        vm.warp(next);
    }

    function deposit(uint96 amount) external {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok, "deposit refused");
        deposited += amount;
        held += amount;
    }

    function _expectUnauthorized(address caller) private {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
    }

    function nominate(bool asOwner, uint8 callerSeed, uint8 nomineeSeed) external {
        address caller = asOwner ? current : actors[callerSeed % 3];
        // Ownable2Step allows replacing a nomination or cancelling it with the zero address.
        uint256 slot = nomineeSeed % 4;
        address nominee = slot == 3 ? address(0) : actors[slot];
        if (caller != current) _expectUnauthorized(caller);
        vm.prank(caller);
        drop.transferOwnership(nominee);
        if (caller == current) pending = nominee;
    }

    function accept(bool asNominee, uint8 callerSeed) external {
        address caller = asNominee && pending != address(0) ? pending : actors[callerSeed % 3];
        if (caller != pending) _expectUnauthorized(caller);
        vm.prank(caller);
        drop.acceptOwnership();
        if (caller == pending) {
            current = caller;
            pending = address(0);
        }
    }

    function renounce() external {
        vm.expectRevert(TimeLockMerkleDropH24.RenounceDisabled.selector);
        vm.prank(current);
        drop.renounceOwnership();
    }

    function sweep(bool asOwner, uint8 callerSeed, uint8 recipientSeed) external {
        address caller = asOwner ? current : actors[callerSeed % 3];
        // This handler has no receive function, so it also serves as a refusing recipient.
        uint256 slot = recipientSeed % 4;
        address payable to = payable(slot == 3 ? address(this) : actors[slot]);
        bool shouldPay;
        if (caller != current) _expectUnauthorized(caller);
        else if (block.timestamp < expiry) vm.expectRevert(TimeLockMerkleDropH24.NotYetExpired.selector);
        else if (to == address(this)) vm.expectRevert(TimeLockMerkleDropH24.SweepFailed.selector);
        else shouldPay = true;

        vm.prank(caller);
        drop.sweepAfterExpiry(to);
        if (shouldPay) {
            payouts[to] += held;
            held = 0;
        }
    }
}

/// @dev Exercise changing sweep authority while a real claim, proven on the fixture tree, is on record.
/// forge-config: default.invariant.runs = 128
contract SweepInvariantTest is DropFixture {
    SweepHandler private handler;

    function setUp() public override {
        super.setUp();
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        treeDrop.claim(type(uint256).max, leaves[0], _proof(0));
        handler = new SweepHandler(treeDrop, EXPIRES_AT, [OWNER, alice, bob]);
        handler.deposit(1 wei);
        targetContract(address(handler));
    }

    function invariant_OnlyAcceptedTransfersChangeSweepAuthority() public view {
        assertEq(treeDrop.owner(), handler.current());
        assertEq(treeDrop.pendingOwner(), handler.pending());
        assertEq(treeDrop.LAUNCH_OWNER(), OWNER);
    }

    function invariant_EveryWeiIsHeldOrPaidToTheChosenRecipient() public view {
        assertEq(OWNER.balance, handler.payouts(OWNER));
        assertEq(alice.balance, handler.payouts(alice));
        assertEq(bob.balance, handler.payouts(bob));
        assertEq(address(treeDrop).balance, handler.held());
        assertEq(address(treeDrop).balance + OWNER.balance + alice.balance + bob.balance, handler.deposited());
        if (block.timestamp < EXPIRES_AT) assertEq(address(treeDrop).balance, handler.deposited());
    }

    function invariant_HandoversAndSweepsPreserveClaims() public view {
        assertEq(treeDrop.totalSupply(), 0);
        assertEq(treeDrop.MERKLE_ROOT(), treeRoot);
        assertTrue(treeDrop.isClaimed(type(uint256).max));
        (address claimant, bytes32 leaf, uint64 at) = treeDrop.claimRecord(type(uint256).max);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[0]);
        assertEq(at, UNLOCK_AT);
    }

    /// Even after cancellations, rejected payments or previous sweeps, the current owner can
    /// recover the entire remaining balance, including a new deposit after expiry.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        handler.deposit(1 wei);
        uint256 expected = bob.balance + handler.held();
        vm.prank(handler.current());
        treeDrop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, expected);
        assertEq(address(treeDrop).balance, 0);
    }
}
