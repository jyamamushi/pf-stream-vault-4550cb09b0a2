// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface Vm {
    function warp(uint256 time) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectRevert(bytes calldata data) external;
}

abstract contract Harness {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function eq(uint256 got, uint256 expected, string memory message) internal pure {
        require(got == expected, message);
    }
}
