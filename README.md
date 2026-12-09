# Streaming payment vault

An offline Foundry example for streams paid in a single, fixed ERC-20. Each stream has its own creator, recipient, deposit, and vesting window. The vault has no admin, external protocol dependencies, or deployment scripts. Use the supplied mock for local testing; this example is not audited for production use.

## Stream lifecycle

| Call | Who can call | Result |
| --- | --- | --- |
| `create(recipient, amount, start, end)` | Any funded account with an allowance | Escrows the full deposit and returns a new active stream ID. Zero deposits, zero or vault recipients, past starts, and `end <= start` revert. |
| `withdraw(id)` | The active stream's recipient | Pays all vested units not yet paid. A zero payout reverts. Paying the full deposit changes the state to `Completed`. |
| `cancel(id)` | The active stream's creator | Pays vested units not yet paid to the recipient and refunds unvested units to the creator in the same transaction. The state becomes `Cancelled`. |

A stream starts vesting after `start`. At or before `start`, nothing has vested; at or after `end`, the full deposit has vested. Between those timestamps, vested units are `floor(deposit × (now − start) / (end − start))`. The floor applies to the cumulative vested total, not each withdrawal, so splitting withdrawals does not lose units. The last withdrawal pays the remainder. Cancellation at the start refunds the entire deposit; cancellation at the end refunds nothing. Reaching the end does not close a stream automatically, and a closed stream cannot be settled twice.

`getStream` reports the terms, status, and cumulative amount paid. `claimable` returns zero for unknown or closed streams. `outstanding` is the sum of unpaid deposits for active streams, including both vested and unvested units. An unsolicited token transfer increases the vault balance but does not create liability or become claimable. The vault has no surplus sweep. The token must implement boolean-returning, exact-value transfers and stable balances; fee-on-transfer, rebasing, and nonstandard tokens are outside the model. A failed transfer reverts the entire operation.

## Verify from a clean checkout

Use Linux x86-64, Bash, Git, Python 3, Foundry [v1.10.1](https://github.com/foundry-rs/foundry/releases/tag/v1.10.1), and Solidity [0.8.30](https://github.com/ethereum/solidity/releases/tag/v0.8.30). Put `forge` and the official Linux `solc` binary on `PATH`, or pass their absolute paths with `FORGE` and `SOLC`. There are no Solidity library dependencies. CI checks the tool archive and compiler digests before running the same command:

```sh
bash scripts/verify.sh
```

The script checks formatting, runs the test suites offline, then runs a negative control in a disposable copy. The control changes only the reported escrow by one token base unit; it does not change any transfers or stream settlement. Verification passes only if the unit check fails with `escrow balance mismatch`, the invariant fails with `aggregate debt disagrees with model`, and the original checkout remains clean. Look for `MUTATION REJECTED` in the output. The modified copy is deleted and is not published.

- `test/StreamVault.t.sol`: unit tests cover access, time boundaries, rounding, independent streams, and transfer rollback. Two fuzz properties use 512 cases each to check split withdrawals and cancellation against cumulative vesting.
- `test/StreamVaultInvariant.t.sol`: a stateful model drives creation, forward time, withdrawal, and cancellation across three actors. It checks the sum of active liabilities against reported escrow and actual vault balance, compares each actor's token balance to the model, and checks total value conservation. The pinned profile runs 128 sequences of 64 actions with unexpected reverts treated as failures.
