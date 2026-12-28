# Vendored dependencies

Both libraries are committed as ordinary files (no git submodules) so the project builds with no network.
The files are byte-for-byte copies of the upstream release tags below; nothing was edited.

| Library | Release | Upstream commit | What is vendored |
| --- | --- | --- | --- |
| forge-std (test/script only, never deployed) | v1.11.0 | `8e40513d678f392f398620b3ef2b418648b33e89` | `src/`, licences, `package.json` |
| OpenZeppelin Contracts | v5.0.2 | `dbb6104ce834628e473d2173bbc9d47f81a9eec3` | only the five files the contract imports (below), `LICENSE`, `package.json` |

OpenZeppelin files, at their upstream paths under `lib/openzeppelin-contracts/contracts/`:

- `access/Ownable.sol`
- `access/Ownable2Step.sol`
- `utils/Context.sol`
- `utils/ReentrancyGuard.sol`
- `utils/cryptography/MerkleProof.sol`

To check a file against upstream, compare it with the same path at the tag, for example
`https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.0.2/contracts/utils/cryptography/MerkleProof.sol`.
