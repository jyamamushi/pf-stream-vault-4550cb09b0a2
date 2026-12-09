// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "../src/StreamVault.sol";

/// @dev Test-only token. Minting and rejection switches are intentionally unrestricted.
contract MockERC20 is IERC20 {
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;
    bool public rejectTransfers;
    bool public shortTransfers;

    function setTransferMode(bool reject, bool short) external {
        rejectTransfers = reject;
        shortTransfers = short;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _transfer(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        return _transfer(from, to, amount);
    }

    function _transfer(address from, address to, uint256 amount) private returns (bool) {
        if (rejectTransfers) return false;
        uint256 moved = shortTransfers && amount != 0 ? amount - 1 : amount;
        balanceOf[from] -= moved;
        balanceOf[to] += moved;
        return true;
    }
}
