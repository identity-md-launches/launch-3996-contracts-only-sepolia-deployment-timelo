// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @title TimeLockMerkleDropH24
/// @notice Hour 24 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 24 - Full Circle (360 degrees): The Mirror Box Unmasks on the Other Side".
///
/// A non-token, time-locked Merkle claim vault. During one fixed 24-hour window anyone holding a
/// leaf and proof for `MERKLE_ROOT` can record a claim against an index. A claim records who
/// claimed, with which leaf and when; it mints nothing and pays nothing. The contract has no
/// protocol token, no fees, no pause switch and no upgrade path, and every parameter is a
/// compile-time constant, so the constructor takes no arguments and never reads the clock.
///
/// The only privileged action is `sweepAfterExpiry`, which lets the owner move any native ETH the
/// contract happens to hold once the window has closed.
/// @dev Trust assumptions and known limits of the design are in the README ("Security notes").
contract TimeLockMerkleDropH24 is Ownable2Step, ReentrancyGuard {
    // ---------------------------------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------------------------------

    /// @notice Which hour of the 24-hour series this drop is.
    uint8 public constant DROP_HOUR = 24;

    /// @notice First second at which claims are accepted: 2026-12-31T17:00:00Z.
    uint256 public constant UNLOCK_AT = 1_798_736_400;

    /// @notice First second at which claims are refused again and the sweep opens: 2027-01-01T17:00:00Z.
    /// @dev Exactly `UNLOCK_AT + 86_400`; the window is the half-open interval [UNLOCK_AT, EXPIRES_AT).
    uint256 public constant EXPIRES_AT = 1_798_822_800;

    /// @notice Root of the Merkle tree of claimable leaves.
    bytes32 public constant MERKLE_ROOT = 0xacfc730ed38a49899b4c65f3738ba955af3ca5774fa7c82504f51638c90220dc;

    /// @notice Owner installed by the constructor: the launch owner, never the deployer.
    /// @dev The contract is deployed through a factory, so `msg.sender` at construction is not the
    /// owner. Ownership can afterwards be handed over in two steps (`transferOwnership`, then
    /// `acceptOwnership` by the new owner).
    address public constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    string private constant NAME = "TimeLockMerkleDropH24";
    string private constant SYMBOL = "TLMD24";

    // ---------------------------------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------------------------------

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed claim flags: bit `index % 256` of word `index / 256`.
    mapping(uint256 wordIndex => uint256 bits) private _claimedBitMap;

    mapping(uint256 index => ClaimRecord record) private _records;

    // ---------------------------------------------------------------------------------------------
    // Events and errors
    // ---------------------------------------------------------------------------------------------

    /// @notice A claim was recorded for `index`.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Native ETH was sent to the contract.
    event NativeReceived(address indexed from, uint256 amount);

    /// @notice The owner swept the contract's native ETH balance after expiry.
    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @notice `block.timestamp < UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `block.timestamp >= EXPIRES_AT`.
    error DropExpired();
    /// @notice The index already has a recorded claim.
    error AlreadyClaimed();
    /// @notice The leaf and proof do not resolve to `MERKLE_ROOT`, or the proof is empty.
    error InvalidProof();
    /// @notice The sweep was called while `block.timestamp < EXPIRES_AT`.
    error NotYetExpired();
    /// @notice The sweep recipient is the zero address or this contract.
    error InvalidRecipient();
    /// @notice The sweep recipient refused the ETH.
    error SweepFailed();
    /// @notice Ownership cannot be renounced: it would strand any ETH held here.
    error RenounceDisabled();

    // ---------------------------------------------------------------------------------------------
    // Construction
    // ---------------------------------------------------------------------------------------------

    /// @dev No arguments, no clock reads, no external calls, not payable.
    constructor() Ownable(LAUNCH_OWNER) {}

    /// @notice Accepts optional native ETH. Claims never pay it out; only the post-expiry sweep moves it.
    receive() external payable {
        emit NativeReceived(msg.sender, msg.value);
    }

    // ---------------------------------------------------------------------------------------------
    // Claiming
    // ---------------------------------------------------------------------------------------------

    /// @notice Record a claim for `index` with a leaf proven against `MERKLE_ROOT`.
    /// @dev Checks run in this order: unlock time, expiry, duplicate index, proof. The caller is
    /// recorded as the claimant. The leaf is taken as given and is not bound on chain to `index` or
    /// to the caller; see the README for what that means for whoever reads the records.
    /// A proof must have at least one element, so `MERKLE_ROOT` itself is never accepted as a leaf
    /// and the tree behind the root must have two or more leaves.
    /// @param index Claim slot to mark; each index can be claimed once.
    /// @param leaf Leaf hash to prove.
    /// @param proof Sibling hashes from the leaf up to the root (sorted-pair hashing); never empty.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        // An empty proof would make `verify` the comparison `leaf == MERKLE_ROOT`, and the root is a
        // public constant: without this check anyone could take any index knowing nothing of the tree.
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // Inside the window the timestamp is below EXPIRES_AT, so it always fits in 64 bits.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitMap[index >> 8] |= (uint256(1) << (index & 0xff));
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    // ---------------------------------------------------------------------------------------------
    // Owner: post-expiry sweep
    // ---------------------------------------------------------------------------------------------

    /// @notice Send the contract's whole native ETH balance to `to`. Owner only, and only once
    /// `block.timestamp >= EXPIRES_AT`. Can be called again if more ETH arrives later.
    /// @param to Recipient of the balance; not the zero address and not this contract.
    function sweepAfterExpiry(address payable to) external nonReentrant onlyOwner {
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        emit SweptAfterExpiry(to, amount);

        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
    }

    /// @notice Disabled. With no owner, ETH held by the contract could never be swept.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    /// @notice Contract label; this is not a token.
    function name() external pure returns (string memory) {
        return NAME;
    }

    /// @notice Short label; this is not a token.
    function symbol() external pure returns (string memory) {
        return SYMBOL;
    }

    /// @notice Always zero: the contract issues no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice True while claims are accepted: `UNLOCK_AT <= block.timestamp < EXPIRES_AT`.
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has a recorded claim.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitMap[index >> 8] & (uint256(1) << (index & 0xff)) != 0;
    }

    /// @notice The claim recorded for `index`; all zero if it has not been claimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `leaf` and `proof` resolve to `MERKLE_ROOT`. Independent of time and of claims.
    /// @dev Plain `MerkleProof.verify`: it is true for `MERKLE_ROOT` with an empty proof, an input
    /// `claim` refuses. A true result with a non-empty proof is what `claim` accepts.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
