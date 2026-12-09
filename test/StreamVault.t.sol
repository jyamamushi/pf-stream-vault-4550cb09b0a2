// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20, StreamVault} from "../src/StreamVault.sol";
import {Harness} from "./Harness.sol";
import {MockERC20} from "./MockERC20.sol";

contract StreamVaultTest is Harness {
    uint64 internal constant NOW = 100;
    address internal constant CREATOR = address(0x1001);
    address internal constant RECIPIENT = address(0x1002);
    address internal constant OTHER = address(0x1003);
    uint256 internal constant SUPPLY = type(uint128).max;
    MockERC20 internal token;
    StreamVault internal vault;

    function setUp() external {
        vm.warp(NOW);
        token = new MockERC20();
        vault = new StreamVault(token);
        token.mint(CREATOR, SUPPLY);
        vm.prank(CREATOR);
        token.approve(address(vault), SUPPLY);
    }

    function testEscrowMatchesObservedBalance() external {
        create(RECIPIENT, 41, NOW, NOW + 10);
        eq(vault.outstanding(), token.balanceOf(address(vault)), "escrow balance mismatch");
    }

    function testFundingAndRepeatedWithdrawalsRespectBoundaries() external {
        uint256 id = create(RECIPIENT, 13, NOW + 3, NOW + 8);
        StreamVault.Stream memory s = vault.getStream(id);
        require(
            s.creator == CREATOR && s.recipient == RECIPIENT && s.deposit == 13 && s.start == NOW + 3
                && s.end == NOW + 8 && s.withdrawn == 0,
            "stream terms"
        );
        eq(token.balanceOf(CREATOR), SUPPLY - 13, "creator funding");
        eq(vault.claimable(id), 0, "before start");
        vm.warp(NOW + 3);
        vm.expectRevert(StreamVault.NothingVested.selector);
        vm.prank(RECIPIENT);
        vault.withdraw(id);
        vm.warp(NOW + 4);
        eq(vault.claimable(id), 2, "floor 13/5");
        eq(withdraw(id, RECIPIENT), 2, "first withdrawal");
        vm.expectRevert(StreamVault.NothingVested.selector);
        vm.prank(RECIPIENT);
        vault.withdraw(id);
        vm.warp(NOW + 7);
        eq(withdraw(id, RECIPIENT), 8, "cumulative floor less paid");
        vm.warp(NOW + 8);
        eq(withdraw(id, RECIPIENT), 3, "end pays residual");
        vm.warp(NOW + 9);
        eq(vault.claimable(id), 0, "closed quote");
        eq(token.balanceOf(RECIPIENT), 13, "entire deposit paid");
        eq(vault.outstanding(), 0, "no residual debt");
        eq(uint256(vault.getStream(id).status), uint256(StreamVault.Status.Completed), "completed state");
        vm.expectRevert(StreamVault.NotActive.selector);
        vm.prank(CREATOR);
        vault.cancel(id);
        vm.expectRevert(StreamVault.NotActive.selector);
        vm.prank(RECIPIENT);
        vault.withdraw(id);
    }

    function testCancelBeforeAndAtStartReturnsFullDeposit() external {
        uint256 early = create(RECIPIENT, 15, NOW + 1, NOW + 7);
        uint256 atStart = create(RECIPIENT, 21, NOW + 1, NOW + 7);
        assertCancel(early, 0, 15);
        vm.warp(NOW + 1);
        assertCancel(atStart, 0, 21);
        eq(token.balanceOf(CREATOR), SUPPLY, "both funded amounts returned");
        eq(token.balanceOf(RECIPIENT), 0, "nothing paid");
    }

    function testCancelMidStreamAfterPriorWithdrawalAndKeepOtherStreamIndependent() external {
        uint256 a = create(RECIPIENT, 101, NOW, NOW + 10);
        uint256 b = create(OTHER, 60, NOW + 3, NOW + 7);
        vm.warp(NOW + 2);
        eq(withdraw(a, RECIPIENT), 20, "initial rounded withdrawal");
        vm.warp(NOW + 5);
        assertCancel(a, 30, 51);
        eq(vault.getStream(a).withdrawn, 50, "cancel keeps total paid");
        eq(vault.claimable(a), 0, "cancel closes quote");
        eq(token.balanceOf(RECIPIENT), 50, "cancel does not double pay");
        eq(token.balanceOf(CREATOR), SUPPLY - 50 - 60, "unvested refund only");
        eq(vault.outstanding(), 60, "other stream still funded");
        eq(withdraw(b, OTHER), 30, "other stream vests independently");
        vm.expectRevert(StreamVault.NotActive.selector);
        vm.prank(CREATOR);
        vault.cancel(a);
        vm.expectRevert(StreamVault.NotActive.selector);
        vm.prank(RECIPIENT);
        vault.withdraw(a);
    }

    function testCancelAtAndAfterEndPaysAllWithoutRefund() external {
        uint256 atEnd = create(RECIPIENT, 7, NOW, NOW + 3);
        uint256 late = create(OTHER, 9, NOW, NOW + 3);
        vm.warp(NOW + 3);
        assertCancel(atEnd, 7, 0);
        vm.warp(NOW + 4);
        assertCancel(late, 9, 0);
        eq(token.balanceOf(RECIPIENT), 7, "paid at end");
        eq(token.balanceOf(OTHER), 9, "paid after end");
    }

    function testInvalidCallsAndUnauthorizedActors() external {
        vm.expectRevert(StreamVault.InvalidToken.selector);
        new StreamVault(IERC20(address(0)));
        invalidCreate(address(0), 1, NOW, NOW + 1);
        invalidCreate(address(vault), 1, NOW, NOW + 1);
        invalidCreate(RECIPIENT, 0, NOW, NOW + 1);
        invalidCreate(RECIPIENT, 1, NOW - 1, NOW + 1);
        invalidCreate(RECIPIENT, 1, NOW, NOW);
        invalidCreate(RECIPIENT, 1, NOW + 1, NOW);
        eq(vault.streamCount(), 0, "invalid calls cannot allocate streams");
        uint256 id = create(RECIPIENT, 10, NOW, NOW + 3);
        vm.warp(NOW + 2);
        vm.expectRevert(StreamVault.Unauthorized.selector);
        vm.prank(CREATOR);
        vault.withdraw(id);
        vm.expectRevert(StreamVault.Unauthorized.selector);
        vm.prank(RECIPIENT);
        vault.cancel(id);
        vm.expectRevert(StreamVault.NotActive.selector);
        vault.withdraw(id + 1);
        vm.expectRevert(StreamVault.NotActive.selector);
        vault.cancel(0);
        eq(vault.outstanding(), 10, "invalid calls preserve escrow");
        eq(vault.claimable(id + 1), 0, "unknown quote is zero");
    }

    function testTransferFailureAndShortTransferRollBackAccounting() external {
        token.setTransferMode(true, false);
        vm.expectRevert(StreamVault.TransferMismatch.selector);
        create(RECIPIENT, 10, NOW, NOW + 4);
        token.setTransferMode(false, true);
        vm.expectRevert(StreamVault.TransferMismatch.selector);
        create(RECIPIENT, 10, NOW, NOW + 4);
        eq(vault.streamCount(), 0, "failed funding allocated id");
        eq(token.balanceOf(CREATOR), SUPPLY, "failed funding moved value");
        token.setTransferMode(false, false);
        uint256 id = create(RECIPIENT, 10, NOW, NOW + 4);
        vm.warp(NOW + 2);
        token.setTransferMode(false, true);
        vm.expectRevert(StreamVault.TransferMismatch.selector);
        vm.prank(CREATOR);
        vault.cancel(id);
        eq(vault.outstanding(), 10, "failed settlement changed debt");
        eq(vault.claimable(id), 5, "failed settlement changed quote");
        eq(token.balanceOf(RECIPIENT), 0, "failed settlement moved value");
        token.setTransferMode(false, false);
        assertCancel(id, 5, 5);
    }

    function testSurplusIsNotCountedAsLiability() external {
        uint256 id = create(RECIPIENT, 17, NOW, NOW + 1);
        vm.prank(CREATOR);
        token.transfer(address(vault), 4);
        eq(vault.outstanding(), 17, "surplus is not a stream");
        vm.warp(NOW + 1);
        eq(withdraw(id, RECIPIENT), 17, "recipient gets deposit only");
        eq(vault.outstanding(), 0, "no remaining debt");
        eq(token.balanceOf(address(vault)), 4, "surplus remains separate");
    }

    function testFuzz_SplitWithdrawalsPreserveRounding(uint128 amount, uint32 durationSeed, uint32 t1, uint32 t2)
        external
    {
        if (amount == 0) amount = 1;
        uint64 duration = uint64(durationSeed) + 1;
        uint64 first = uint64(t1) % duration;
        uint64 second = first + uint64(t2) % (duration - first);
        uint256 id = create(RECIPIENT, amount, NOW, NOW + duration);
        vm.warp(NOW + first);
        uint256 firstVested = uint256(amount) * first / duration;
        eq(vault.claimable(id), firstVested, "first quote");
        if (firstVested != 0) eq(withdraw(id, RECIPIENT), firstVested, "first vested amount");
        vm.warp(NOW + second);
        uint256 secondVested = uint256(amount) * second / duration;
        uint256 delta = secondVested - firstVested;
        eq(vault.claimable(id), delta, "second quote");
        if (delta != 0) eq(withdraw(id, RECIPIENT), delta, "second delta");
        vm.warp(NOW + duration);
        eq(withdraw(id, RECIPIENT), amount - secondVested, "final residual");
        eq(token.balanceOf(RECIPIENT), amount, "split withdrawals equal deposit");
        eq(vault.outstanding(), 0, "settled liability");
    }

    function testFuzz_CancellationConservesFullDeposit(uint128 amount, uint32 durationSeed, uint32 offset, uint32 pre)
        external
    {
        if (amount == 0) amount = 1;
        uint64 duration = uint64(durationSeed) + 1;
        uint64 cancelAt = uint64(offset) % (duration + 2);
        uint64 first = uint64(pre) % (cancelAt + 1);
        if (first >= duration) first = duration - 1;
        uint256 id = create(RECIPIENT, amount, NOW + 1, NOW + 1 + duration);
        vm.warp(NOW + 1 + first);
        uint256 paid = uint256(amount) * first / duration;
        if (paid != 0) eq(withdraw(id, RECIPIENT), paid, "pre-cancel withdrawal");
        vm.warp(NOW + 1 + cancelAt);
        uint256 vested = cancelAt >= duration ? amount : uint256(amount) * cancelAt / duration;
        assertCancel(id, vested - paid, amount - vested);
        eq(token.balanceOf(RECIPIENT), vested, "all vested funds to recipient");
        eq(token.balanceOf(CREATOR), SUPPLY - vested, "all unvested funds to creator");
        eq(token.balanceOf(address(vault)), 0, "nothing left behind");
        eq(vault.outstanding(), 0, "nothing still owed");
    }

    function invalidCreate(address recipient, uint128 amount, uint64 start, uint64 end) internal {
        vm.expectRevert(StreamVault.InvalidStream.selector);
        create(recipient, amount, start, end);
    }

    function create(address recipient, uint128 amount, uint64 start, uint64 end) internal returns (uint256) {
        vm.prank(CREATOR);
        return vault.create(recipient, amount, start, end);
    }

    function withdraw(uint256 id, address recipient) internal returns (uint256) {
        vm.prank(recipient);
        return vault.withdraw(id);
    }

    function assertCancel(uint256 id, uint256 expectedPayout, uint256 expectedRefund) internal {
        vm.prank(CREATOR);
        (uint256 payout, uint256 refund) = vault.cancel(id);
        eq(payout, expectedPayout, "cancel payout");
        eq(refund, expectedRefund, "cancel refund");
        eq(uint256(vault.getStream(id).status), uint256(StreamVault.Status.Cancelled), "cancelled state");
    }
}
