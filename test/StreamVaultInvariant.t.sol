// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {StreamVault} from "../src/StreamVault.sol";
import {Harness} from "./Harness.sol";
import {MockERC20} from "./MockERC20.sol";

contract StreamHandler is Harness {
    uint256 public constant START_BALANCE = 1_000_000;

    struct ModelStream {
        uint128 funded;
        uint128 paid;
        uint64 start;
        uint64 end;
        uint8 creator;
        uint8 recipient;
        bool closed;
    }

    StreamVault internal immutable vault;
    ModelStream[] internal model;
    uint256[3] public modelBalance = [START_BALANCE, START_BALANCE, START_BALANCE];

    constructor(MockERC20 token, StreamVault vault_) {
        vault = vault_;
        for (uint8 i; i < 3; ++i) {
            token.mint(actor(i), START_BALANCE);
            vm.prank(actor(i));
            token.approve(address(vault), type(uint256).max);
        }
    }

    function actor(uint256 i) public pure returns (address) {
        return address(uint160(0x2000 + i));
    }

    function create(uint8 from, uint8 to, uint96 funding, uint16 delay, uint16 duration) external {
        from %= 3;
        to %= 3; // Allows a creator to also be its own recipient.
        uint256 available = modelBalance[from];
        if (available == 0) return;
        uint128 amount = uint128(uint256(funding) % (available < 1000 ? available : 1000) + 1);
        uint64 start = uint64(block.timestamp) + delay % 20;
        uint64 end = start + duration % 50 + 1;
        vm.prank(actor(from));
        uint256 id = vault.create(actor(to), amount, start, end);
        model.push(ModelStream(amount, 0, start, end, from, to, false));
        eq(id, model.length, "stream identifier");
        modelBalance[from] -= amount;
    }

    function warp(uint16 secondsForward) external {
        vm.warp(block.timestamp + secondsForward % 25);
    }

    function withdraw(uint256 seed) external {
        if (model.length == 0) return;
        uint256 index = seed % model.length;
        ModelStream storage s = model[index];
        if (s.closed) return;
        uint128 vested = modelVested(s);
        uint128 delta = vested - s.paid;
        if (delta == 0) return;
        vm.prank(actor(s.recipient));
        eq(vault.withdraw(index + 1), delta, "withdrawal disagrees with model");
        modelBalance[s.recipient] += delta;
        s.paid = vested;
        s.closed = vested == s.funded;
    }

    function cancel(uint256 seed) external {
        if (model.length == 0) return;
        uint256 index = seed % model.length;
        ModelStream storage s = model[index];
        if (s.closed) return;
        uint128 vested = modelVested(s);
        uint128 delta = vested - s.paid;
        uint128 remainder = s.funded - vested;
        vm.prank(actor(s.creator));
        (uint256 payout, uint256 refund) = vault.cancel(index + 1);
        eq(payout, delta, "cancel payout disagrees with model");
        eq(refund, remainder, "cancel refund disagrees with model");
        modelBalance[s.recipient] += delta;
        modelBalance[s.creator] += remainder;
        s.paid = vested;
        s.closed = true;
    }

    function modelLiability() external view returns (uint256 total) {
        eq(vault.streamCount(), model.length, "stream count");
        for (uint256 i; i < model.length; ++i) {
            ModelStream storage s = model[i];
            uint128 owed = s.closed ? 0 : s.funded - s.paid;
            total += owed;
            eq(vault.claimable(i + 1), s.closed ? 0 : modelVested(s) - s.paid, "stream quote disagrees with model");
        }
    }

    function modelVested(ModelStream storage s) private view returns (uint128) {
        uint256 time = block.timestamp;
        if (time < s.start) time = s.start;
        if (time > s.end) time = s.end;
        return uint128(uint256(s.funded) * (time - s.start) / (s.end - s.start));
    }
}

contract StreamVaultInvariantTest is Harness {
    MockERC20 internal token;
    StreamVault internal vault;
    StreamHandler internal handler;

    function setUp() external {
        vm.warp(100);
        token = new MockERC20();
        vault = new StreamVault(token);
        handler = new StreamHandler(token, vault);
    }

    // Foundry discovers this hook. Only the four stateful actions on the handler are fuzz targets.
    function targetContracts() external view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    function invariant_SolventAndMatchesIndependentLiability() external view {
        uint256 modeled = handler.modelLiability();
        eq(vault.outstanding(), modeled, "aggregate debt disagrees with model");
        // No donations in this handler: equality is strictly stronger than solvency.
        eq(token.balanceOf(address(vault)), modeled, "vault balance disagrees with model");
    }

    function invariant_ValueConservedAndPaidToCorrectActors() external view {
        uint256 observed = token.balanceOf(address(vault));
        for (uint256 i; i < 3; ++i) {
            uint256 actual = token.balanceOf(handler.actor(i));
            eq(actual, handler.modelBalance(i), "actor balance disagrees with model");
            observed += actual;
        }
        eq(observed, 3 * handler.START_BALANCE(), "tokens lost or created");
        eq(observed, token.totalSupply(), "all supply stays with known holders");
    }
}
