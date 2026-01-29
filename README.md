# DAO Governance

On-chain governance for DAOs. Minimal but complete implementation with voting delegation, timelocked execution, and configurable parameters.

## Overview

```
┌────────────────────────────────────────────────────────────────────────────┐
│                         GOVERNANCE LIFECYCLE                               │
│                                                                            │
│   CREATE         VOTE            QUEUE           EXECUTE                   │
│   ┌─────┐      ┌─────┐         ┌─────┐         ┌─────┐                    │
│   │     │──────│     │─────────│     │─────────│     │                    │
│   └─────┘      └─────┘         └─────┘         └─────┘                    │
│   Proposer     Token holders   Timelock        Anyone                      │
│   submits      cast votes      delay (2d)      can execute                 │
│   proposal     (1 week)                                                    │
│                                                                            │
│   Requirements:                                                            │
│   • 1 GOV token to propose                                                 │
│   • 4% quorum (for + abstain)                                              │
│   • More for than against                                                  │
│   • 2 day timelock before execution                                        │
│   • 14 day grace period to execute                                         │
└────────────────────────────────────────────────────────────────────────────┘
```

## How It Works

1. **Delegate voting power**: Token holders must delegate to themselves or others to activate voting power
2. **Create proposal**: Anyone with 1+ token can propose on-chain actions
3. **Vote**: For/Against/Abstain during the 1-week voting period
4. **Queue**: Successful proposals enter a 2-day timelock
5. **Execute**: After timelock, anyone can execute the proposal

## Features

- **ERC20 Governance Token**: With voting delegation and checkpoints
- **Time-weighted voting**: Votes based on balance at proposal creation
- **Configurable quorum**: 4% of total supply must participate
- **Timelock protection**: 2-day delay before execution
- **Multi-action proposals**: Execute multiple calls in one proposal
- **Cancel support**: Proposers can cancel before execution

## Contracts

| Contract | Description |
|----------|-------------|
| `GovernanceToken` | ERC20 with voting delegation and checkpoints |
| `Governor` | Proposal creation, voting, and execution |

## Usage

### Deploy

```solidity
// Deploy governance token with 1M supply
GovernanceToken token = new GovernanceToken(1_000_000e18);

// Deploy governor
Governor governor = new Governor(address(token));
```

### Delegate Votes

```solidity
// Self-delegate to activate voting power
token.delegate(msg.sender);

// Or delegate to another address
token.delegate(delegatee);
```

### Create Proposal

```solidity
address[] memory targets = new address[](1);
uint256[] memory values = new uint256[](1);
bytes[] memory calldatas = new bytes[](1);

targets[0] = treasury;
values[0] = 0;
calldatas[0] = abi.encodeWithSelector(
    ITreasury.withdraw.selector,
    recipient,
    amount
);

uint256 proposalId = governor.propose(
    targets,
    values,
    calldatas,
    "Transfer funds from treasury"
);
```

### Vote

```solidity
// 0 = Against, 1 = For, 2 = Abstain
governor.castVote(proposalId, 1);

// With reason
governor.castVoteWithReason(proposalId, 1, "Supporting this initiative");
```

### Queue & Execute

```solidity
// Queue after voting succeeds
governor.queue(proposalId);

// Execute after timelock (2 days)
governor.execute(proposalId);
```

## Governance Parameters

| Parameter | Value | Description |
|-----------|-------|-------------|
| `VOTING_DELAY` | 1 block | Blocks before voting starts |
| `VOTING_PERIOD` | 50400 blocks | ~1 week at 12s blocks |
| `PROPOSAL_THRESHOLD` | 1 GOV | Tokens needed to propose |
| `QUORUM` | 4% | Minimum participation |
| `TIMELOCK_DELAY` | 2 days | Wait time before execution |
| `GRACE_PERIOD` | 14 days | Time to execute after timelock |

## Vote Types

| Support | Meaning | Counts Toward Quorum |
|---------|---------|---------------------|
| 0 | Against | No |
| 1 | For | Yes |
| 2 | Abstain | Yes |

## Proposal States

```
Pending → Active → Succeeded → Queued → Executed
              ↓         ↓          ↓
          Defeated  Canceled   Expired
```

## Security Considerations

1. **Delegation required**: Tokens must be delegated before voting
2. **Snapshot timing**: Votes based on balance at proposal start - 1 block
3. **Timelock protection**: 2-day delay prevents flash loan attacks
4. **Quorum requirement**: Prevents minority takeover
5. **Grace period**: Prevents stale proposals from executing

## Development

```bash
# Build
forge build

# Test
forge test

# Test with verbosity
forge test -vvv
```

## License

MIT
