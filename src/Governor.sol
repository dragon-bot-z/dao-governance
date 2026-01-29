// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./GovernanceToken.sol";

/**
 * @title Governor
 * @notice On-chain governance for DAOs
 * @dev Proposal lifecycle: Created → Active → Succeeded/Defeated → Queued → Executed
 */
contract Governor {
    // ============ Types ============

    enum ProposalState {
        Pending,    // Before voting starts
        Active,     // Voting in progress
        Canceled,   // Canceled by proposer
        Defeated,   // Quorum not met or more against
        Succeeded,  // Quorum met and more for
        Queued,     // In timelock waiting period
        Expired,    // Queued but not executed in time
        Executed    // Completed
    }

    struct Proposal {
        uint256 id;
        address proposer;
        uint256 eta;                    // Execution time (0 if not queued)
        address[] targets;
        uint256[] values;
        bytes[] calldatas;
        uint256 startBlock;
        uint256 endBlock;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        bool canceled;
        bool executed;
    }

    struct Receipt {
        bool hasVoted;
        uint8 support;      // 0 = Against, 1 = For, 2 = Abstain
        uint256 votes;
    }

    // ============ State ============

    GovernanceToken public immutable token;
    
    uint256 public constant VOTING_DELAY = 1;           // 1 block before voting starts
    uint256 public constant VOTING_PERIOD = 50400;      // ~1 week at 12s blocks
    uint256 public constant PROPOSAL_THRESHOLD = 1e18;  // 1 token to propose
    uint256 public constant QUORUM = 4;                 // 4% of supply
    uint256 public constant TIMELOCK_DELAY = 2 days;
    uint256 public constant GRACE_PERIOD = 14 days;

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => Receipt)) public receipts;

    // ============ Events ============

    event ProposalCreated(
        uint256 id,
        address proposer,
        address[] targets,
        uint256[] values,
        string[] signatures,
        bytes[] calldatas,
        uint256 startBlock,
        uint256 endBlock,
        string description
    );
    event VoteCast(address indexed voter, uint256 proposalId, uint8 support, uint256 votes, string reason);
    event ProposalCanceled(uint256 id);
    event ProposalQueued(uint256 id, uint256 eta);
    event ProposalExecuted(uint256 id);

    // ============ Constructor ============

    constructor(address _token) {
        token = GovernanceToken(_token);
    }

    // ============ Proposal Functions ============

    /**
     * @notice Create a new proposal
     * @param targets Addresses to call
     * @param values ETH values for each call
     * @param calldatas Calldata for each call
     * @param description Human-readable description
     * @return proposalId The ID of the new proposal
     */
    function propose(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        string memory description
    ) external returns (uint256) {
        require(
            token.getPastVotes(msg.sender, block.number - 1) >= PROPOSAL_THRESHOLD,
            "Below proposal threshold"
        );
        require(targets.length == values.length, "Length mismatch");
        require(targets.length == calldatas.length, "Length mismatch");
        require(targets.length > 0, "Empty proposal");

        uint256 proposalId = ++proposalCount;
        Proposal storage proposal = proposals[proposalId];
        
        proposal.id = proposalId;
        proposal.proposer = msg.sender;
        proposal.targets = targets;
        proposal.values = values;
        proposal.calldatas = calldatas;
        proposal.startBlock = block.number + VOTING_DELAY;
        proposal.endBlock = proposal.startBlock + VOTING_PERIOD;

        emit ProposalCreated(
            proposalId,
            msg.sender,
            targets,
            values,
            new string[](targets.length),
            calldatas,
            proposal.startBlock,
            proposal.endBlock,
            description
        );

        return proposalId;
    }

    /**
     * @notice Cast a vote on a proposal
     * @param proposalId ID of the proposal
     * @param support 0 = Against, 1 = For, 2 = Abstain
     */
    function castVote(uint256 proposalId, uint8 support) external returns (uint256) {
        return _castVote(msg.sender, proposalId, support, "");
    }

    /**
     * @notice Cast a vote with reason
     */
    function castVoteWithReason(
        uint256 proposalId,
        uint8 support,
        string calldata reason
    ) external returns (uint256) {
        return _castVote(msg.sender, proposalId, support, reason);
    }

    /**
     * @notice Queue a successful proposal for execution
     * @param proposalId ID of the proposal
     */
    function queue(uint256 proposalId) external {
        require(state(proposalId) == ProposalState.Succeeded, "Not succeeded");
        
        Proposal storage proposal = proposals[proposalId];
        uint256 eta = block.timestamp + TIMELOCK_DELAY;
        proposal.eta = eta;

        emit ProposalQueued(proposalId, eta);
    }

    /**
     * @notice Execute a queued proposal
     * @param proposalId ID of the proposal
     */
    function execute(uint256 proposalId) external payable {
        require(state(proposalId) == ProposalState.Queued, "Not queued");
        
        Proposal storage proposal = proposals[proposalId];
        require(block.timestamp >= proposal.eta, "Timelock not passed");
        
        proposal.executed = true;

        for (uint256 i = 0; i < proposal.targets.length; i++) {
            (bool success, ) = proposal.targets[i].call{value: proposal.values[i]}(
                proposal.calldatas[i]
            );
            require(success, "Execution failed");
        }

        emit ProposalExecuted(proposalId);
    }

    /**
     * @notice Cancel a proposal (only proposer, before execution)
     * @param proposalId ID of the proposal
     */
    function cancel(uint256 proposalId) external {
        ProposalState currentState = state(proposalId);
        require(
            currentState != ProposalState.Executed &&
            currentState != ProposalState.Canceled,
            "Cannot cancel"
        );
        
        Proposal storage proposal = proposals[proposalId];
        require(msg.sender == proposal.proposer, "Not proposer");

        proposal.canceled = true;
        emit ProposalCanceled(proposalId);
    }

    // ============ View Functions ============

    /**
     * @notice Get the current state of a proposal
     */
    function state(uint256 proposalId) public view returns (ProposalState) {
        Proposal storage proposal = proposals[proposalId];
        require(proposal.startBlock > 0, "Proposal doesn't exist");

        if (proposal.canceled) {
            return ProposalState.Canceled;
        }
        if (proposal.executed) {
            return ProposalState.Executed;
        }
        if (block.number < proposal.startBlock) {
            return ProposalState.Pending;
        }
        if (block.number <= proposal.endBlock) {
            return ProposalState.Active;
        }

        // Voting ended - check if succeeded
        if (_quorumReached(proposalId) && _voteSucceeded(proposalId)) {
            if (proposal.eta == 0) {
                return ProposalState.Succeeded;
            }
            if (block.timestamp >= proposal.eta + GRACE_PERIOD) {
                return ProposalState.Expired;
            }
            return ProposalState.Queued;
        }

        return ProposalState.Defeated;
    }

    /**
     * @notice Get proposal details
     */
    function getProposal(uint256 proposalId) external view returns (
        address proposer,
        uint256 eta,
        uint256 startBlock,
        uint256 endBlock,
        uint256 forVotes,
        uint256 againstVotes,
        uint256 abstainVotes,
        bool canceled,
        bool executed
    ) {
        Proposal storage p = proposals[proposalId];
        return (
            p.proposer,
            p.eta,
            p.startBlock,
            p.endBlock,
            p.forVotes,
            p.againstVotes,
            p.abstainVotes,
            p.canceled,
            p.executed
        );
    }

    /**
     * @notice Get a voter's receipt for a proposal
     */
    function getReceipt(uint256 proposalId, address voter) external view returns (Receipt memory) {
        return receipts[proposalId][voter];
    }

    /**
     * @notice Get the actions of a proposal
     */
    function getActions(uint256 proposalId) external view returns (
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas
    ) {
        Proposal storage p = proposals[proposalId];
        return (p.targets, p.values, p.calldatas);
    }

    /**
     * @notice Calculate quorum for a proposal (based on total supply at start)
     */
    function quorum(uint256 proposalId) public view returns (uint256) {
        Proposal storage proposal = proposals[proposalId];
        uint256 snapshotBlock = proposal.startBlock - 1;
        return (token.getPastTotalSupply(snapshotBlock) * QUORUM) / 100;
    }

    // ============ Internal Functions ============

    function _castVote(
        address voter,
        uint256 proposalId,
        uint8 support,
        string memory reason
    ) internal returns (uint256) {
        require(state(proposalId) == ProposalState.Active, "Voting closed");
        require(support <= 2, "Invalid vote type");

        Proposal storage proposal = proposals[proposalId];
        Receipt storage receipt = receipts[proposalId][voter];
        
        require(!receipt.hasVoted, "Already voted");

        uint256 votes = token.getPastVotes(voter, proposal.startBlock - 1);
        
        if (support == 0) {
            proposal.againstVotes += votes;
        } else if (support == 1) {
            proposal.forVotes += votes;
        } else {
            proposal.abstainVotes += votes;
        }

        receipt.hasVoted = true;
        receipt.support = support;
        receipt.votes = votes;

        emit VoteCast(voter, proposalId, support, votes, reason);

        return votes;
    }

    function _quorumReached(uint256 proposalId) internal view returns (bool) {
        Proposal storage proposal = proposals[proposalId];
        return (proposal.forVotes + proposal.abstainVotes) >= quorum(proposalId);
    }

    function _voteSucceeded(uint256 proposalId) internal view returns (bool) {
        Proposal storage proposal = proposals[proposalId];
        return proposal.forVotes > proposal.againstVotes;
    }

    // Allow receiving ETH for proposals
    receive() external payable {}
}
