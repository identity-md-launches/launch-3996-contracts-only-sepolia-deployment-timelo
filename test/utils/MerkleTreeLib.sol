// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Test-only Merkle tree builder using the sorted-pair hashing OpenZeppelin's MerkleProof
/// verifies. A node without a sibling is promoted unchanged to the next layer.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function nextLayer(bytes32[] memory layer) internal pure returns (bytes32[] memory up) {
        uint256 n = layer.length;
        up = new bytes32[]((n + 1) / 2);
        for (uint256 i; i < n; i += 2) {
            up[i / 2] = i + 1 < n ? hashPair(layer[i], layer[i + 1]) : layer[i];
        }
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "no leaves");
        bytes32[] memory layer = leaves;
        while (layer.length > 1) {
            layer = nextLayer(layer);
        }
        return layer[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory out) {
        require(position < leaves.length, "no such leaf");
        bytes32[] memory scratch = new bytes32[](256);
        uint256 count;
        bytes32[] memory layer = leaves;
        while (layer.length > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < layer.length) scratch[count++] = layer[sibling];
            layer = nextLayer(layer);
            position /= 2;
        }
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = scratch[i];
        }
    }
}
