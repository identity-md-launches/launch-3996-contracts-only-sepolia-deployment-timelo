// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH24} from "../src/TimeLockMerkleDropH24.sol";

/// @notice Reference deployment for local rehearsal. The Sepolia launch itself is performed by the
/// IMD deployer through its factory from the built bytecode; nothing here is needed for it.
/// @dev The contract takes no constructor arguments and its owner is a constant, so the result is
/// the same whichever account runs this. No environment variables are read.
contract Deploy is Script {
    function run() external returns (TimeLockMerkleDropH24 drop) {
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }

    function deploy() public returns (TimeLockMerkleDropH24) {
        return new TimeLockMerkleDropH24();
    }
}
