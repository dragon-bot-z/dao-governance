// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/GovernanceToken.sol";
import "../src/Governor.sol";

contract GovernorTest is Test {
    GovernanceToken token;
    Governor governor;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    uint256 constant INITIAL_SUPPLY = 1_000_000e18;

    // Mock target for proposals
    address payable target;
    uint256 public value;

    function setValue(uint256 _value) external {
        value = _value;
    }

    function setUp() public {
        token = new GovernanceToken(INITIAL_SUPPLY);
        governor = new Governor(address(token));
        target = payable(address(this));

        // Distribute tokens
        token.transfer(alice, 400_000e18);
        token.transfer(bob, 300_000e18);
        token.transfer(carol, 200_000e18);

        // Everyone delegates to themselves
        vm.prank(alice);
        token.delegate(alice);
        vm.prank(bob);
        token.delegate(bob);
        vm.prank(carol);
        token.delegate(carol);

        // Self delegate remaining
        token.delegate(address(this));

        // Move forward so checkpoints are set
        vm.roll(block.number + 1);
    }

    // ============ Token Tests ============

    function test_TokenDelegation() public view {
        assertEq(token.delegates(alice), alice);
        assertEq(token.getVotes(alice), 400_000e18);
    }

    function test_TokenTransferMovesVotingPower() public {
        vm.prank(alice);
        token.transfer(bob, 100_000e18);

        vm.roll(block.number + 1);

        assertEq(token.getVotes(alice), 300_000e18);
        assertEq(token.getVotes(bob), 400_000e18);
    }

    function test_DelegateToAnother() public {
        vm.prank(alice);
        token.delegate(bob);

        vm.roll(block.number + 1);

        assertEq(token.getVotes(alice), 0);
        assertEq(token.getVotes(bob), 700_000e18); // bob's + alice's
    }

    function test_GetPastVotes() public {
        uint256 checkBlock = block.number;
        
        vm.roll(block.number + 10);
        
        // Past votes should still be accessible
        assertEq(token.getPastVotes(alice, checkBlock), 400_000e18);
    }

    // ============ Proposal Creation Tests ============

    function test_CreateProposal() public {
        address[] memory targets = new address[](1);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        
        targets[0] = target;
        values[0] = 0;
        calldatas[0] = abi.encodeWithSelector(this.setValue.selector, 42);

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Set value to 42");

        assertEq(proposalId, 1);
        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Pending));
    }

    function test_RevertProposeBelowThreshold() public {
        address nobody = makeAddr("nobody");
        
        address[] memory targets = new address[](1);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        
        targets[0] = target;

        vm.prank(nobody);
        vm.expectRevert("Below proposal threshold");
        governor.propose(targets, values, calldatas, "Should fail");
    }

    function test_RevertProposeEmptyActions() public {
        address[] memory targets = new address[](0);
        uint256[] memory values = new uint256[](0);
        bytes[] memory calldatas = new bytes[](0);

        vm.prank(alice);
        vm.expectRevert("Empty proposal");
        governor.propose(targets, values, calldatas, "Empty");
    }

    // ============ Voting Tests ============

    function test_CastVote() public {
        uint256 proposalId = _createProposal();

        // Move to active period
        vm.roll(block.number + 2);
        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Active));

        vm.prank(alice);
        governor.castVote(proposalId, 1); // For

        (,,,,uint256 forVotes,,,, ) = governor.getProposal(proposalId);
        assertEq(forVotes, 400_000e18);

        Governor.Receipt memory receipt = governor.getReceipt(proposalId, alice);
        assertTrue(receipt.hasVoted);
        assertEq(receipt.support, 1);
        assertEq(receipt.votes, 400_000e18);
    }

    function test_CastVoteAgainst() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        vm.prank(bob);
        governor.castVote(proposalId, 0); // Against

        (,,,,,uint256 againstVotes,,, ) = governor.getProposal(proposalId);
        assertEq(againstVotes, 300_000e18);
    }

    function test_CastVoteAbstain() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        vm.prank(carol);
        governor.castVote(proposalId, 2); // Abstain

        (,,,,,,uint256 abstainVotes,, ) = governor.getProposal(proposalId);
        assertEq(abstainVotes, 200_000e18);
    }

    function test_RevertDoubleVote() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        vm.startPrank(alice);
        governor.castVote(proposalId, 1);
        
        vm.expectRevert("Already voted");
        governor.castVote(proposalId, 0);
        vm.stopPrank();
    }

    function test_RevertVoteBeforeStart() public {
        uint256 proposalId = _createProposal();
        // Don't move forward - still pending

        vm.prank(alice);
        vm.expectRevert("Voting closed");
        governor.castVote(proposalId, 1);
    }

    function test_RevertVoteAfterEnd() public {
        uint256 proposalId = _createProposal();
        
        // Move past voting period
        vm.roll(block.number + 50500);

        vm.prank(alice);
        vm.expectRevert("Voting closed");
        governor.castVote(proposalId, 1);
    }

    // ============ Proposal State Tests ============

    function test_ProposalSucceeds() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        // Vote for
        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.prank(bob);
        governor.castVote(proposalId, 1);

        // End voting
        vm.roll(block.number + 50500);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Succeeded));
    }

    function test_ProposalDefeatedByVotes() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        // More against than for
        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.prank(bob);
        governor.castVote(proposalId, 0);
        vm.prank(carol);
        governor.castVote(proposalId, 0);

        vm.roll(block.number + 50500);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Defeated));
    }

    function test_ProposalDefeatedByQuorum() public {
        // Create a user with minimal tokens (below quorum threshold)
        address smallHolder = makeAddr("smallHolder");
        vm.prank(alice);
        token.transfer(smallHolder, 10_000e18); // 1% of supply
        vm.prank(smallHolder);
        token.delegate(smallHolder);
        vm.roll(block.number + 1);

        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        // Only smallHolder votes (10k out of 1M = 1%, below 4% quorum)
        vm.prank(smallHolder);
        governor.castVote(proposalId, 1);

        vm.roll(block.number + 50500);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Defeated));
    }

    function test_AbstainCountsTowardQuorum() public {
        uint256 proposalId = _createProposal();
        vm.roll(block.number + 2);

        // 30k for, 20k abstain = 50k total, should meet 4% quorum on 1M supply
        // Need 40k for quorum
        vm.prank(bob);
        governor.castVote(proposalId, 1); // 300k for
        vm.prank(carol);
        governor.castVote(proposalId, 2); // 200k abstain

        vm.roll(block.number + 50500);

        // Should succeed: 300k for, 0 against, 500k total participation > 40k quorum
        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Succeeded));
    }

    // ============ Queue & Execute Tests ============

    function test_QueueProposal() public {
        uint256 proposalId = _passProposal();

        governor.queue(proposalId);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Queued));
    }

    function test_ExecuteProposal() public {
        uint256 proposalId = _passProposal();
        governor.queue(proposalId);

        // Wait for timelock
        vm.warp(block.timestamp + 2 days);

        governor.execute(proposalId);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Executed));
        assertEq(value, 42);
    }

    function test_RevertExecuteBeforeTimelock() public {
        uint256 proposalId = _passProposal();
        governor.queue(proposalId);

        vm.expectRevert("Timelock not passed");
        governor.execute(proposalId);
    }

    function test_ProposalExpires() public {
        uint256 proposalId = _passProposal();
        governor.queue(proposalId);

        // Wait past grace period
        vm.warp(block.timestamp + 2 days + 15 days);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Expired));
    }

    // ============ Cancel Tests ============

    function test_CancelProposal() public {
        uint256 proposalId = _createProposal();

        vm.prank(alice);
        governor.cancel(proposalId);

        assertEq(uint256(governor.state(proposalId)), uint256(Governor.ProposalState.Canceled));
    }

    function test_RevertCancelNotProposer() public {
        uint256 proposalId = _createProposal();

        vm.prank(bob);
        vm.expectRevert("Not proposer");
        governor.cancel(proposalId);
    }

    function test_RevertCancelAfterExecuted() public {
        uint256 proposalId = _passProposal();
        governor.queue(proposalId);
        vm.warp(block.timestamp + 2 days);
        governor.execute(proposalId);

        vm.prank(alice);
        vm.expectRevert("Cannot cancel");
        governor.cancel(proposalId);
    }

    // ============ View Function Tests ============

    function test_GetActions() public {
        uint256 proposalId = _createProposal();

        (address[] memory targets, uint256[] memory values, bytes[] memory calldatas) = 
            governor.getActions(proposalId);

        assertEq(targets.length, 1);
        assertEq(targets[0], target);
        assertEq(values[0], 0);
        assertEq(calldatas[0], abi.encodeWithSelector(this.setValue.selector, 42));
    }

    function test_Quorum() public {
        uint256 proposalId = _createProposal();
        
        // Move past start block so getPastTotalSupply works
        vm.roll(block.number + 2);
        
        // 4% of 1M = 40k
        assertEq(governor.quorum(proposalId), 40_000e18);
    }

    // ============ Multi-Action Proposal Tests ============

    function test_MultiActionProposal() public {
        address[] memory targets = new address[](2);
        uint256[] memory values = new uint256[](2);
        bytes[] memory calldatas = new bytes[](2);
        
        targets[0] = target;
        targets[1] = target;
        values[0] = 0;
        values[1] = 0;
        calldatas[0] = abi.encodeWithSelector(this.setValue.selector, 100);
        calldatas[1] = abi.encodeWithSelector(this.setValue.selector, 200);

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Multi action");

        // Pass and execute
        vm.roll(block.number + 2);
        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.prank(bob);
        governor.castVote(proposalId, 1);

        vm.roll(block.number + 50500);
        governor.queue(proposalId);
        vm.warp(block.timestamp + 2 days);
        governor.execute(proposalId);

        // Last action wins
        assertEq(value, 200);
    }

    function test_ProposalWithETH() public {
        // Fund governor
        vm.deal(address(governor), 1 ether);

        address[] memory targets = new address[](1);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        
        targets[0] = alice;
        values[0] = 0.5 ether;
        calldatas[0] = "";

        vm.prank(alice);
        uint256 proposalId = governor.propose(targets, values, calldatas, "Send ETH");

        // Pass and execute
        vm.roll(block.number + 2);
        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.prank(bob);
        governor.castVote(proposalId, 1);

        vm.roll(block.number + 50500);
        governor.queue(proposalId);
        vm.warp(block.timestamp + 2 days);

        uint256 aliceBefore = alice.balance;
        governor.execute(proposalId);

        assertEq(alice.balance - aliceBefore, 0.5 ether);
    }

    // ============ Helper Functions ============

    function _createProposal() internal returns (uint256) {
        address[] memory targets = new address[](1);
        uint256[] memory values = new uint256[](1);
        bytes[] memory calldatas = new bytes[](1);
        
        targets[0] = target;
        values[0] = 0;
        calldatas[0] = abi.encodeWithSelector(this.setValue.selector, 42);

        vm.prank(alice);
        return governor.propose(targets, values, calldatas, "Test proposal");
    }

    function _passProposal() internal returns (uint256) {
        uint256 proposalId = _createProposal();
        
        vm.roll(block.number + 2);

        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.prank(bob);
        governor.castVote(proposalId, 1);

        vm.roll(block.number + 50500);

        return proposalId;
    }

    receive() external payable {}
}
