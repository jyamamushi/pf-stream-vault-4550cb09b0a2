// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// @notice Escrows one fixed, exact-transfer ERC20 for linear streams.
contract StreamVault {
    enum Status {
        Missing,
        Active,
        Completed,
        Cancelled
    }

    struct Stream {
        address creator;
        address recipient;
        uint128 deposit;
        uint128 withdrawn; // All tokens paid to the recipient, including a cancellation payout.
        uint64 start;
        uint64 end;
        Status status;
    }

    error InvalidToken();
    error InvalidStream();
    error NotActive();
    error Unauthorized();
    error NothingVested();
    error TransferMismatch();
    error ReentrantCall();

    event Created(
        uint256 indexed id, address indexed creator, address indexed recipient, uint128 amount, uint64 start, uint64 end
    );
    event Withdrawn(uint256 indexed id, uint256 amount);
    event Cancelled(uint256 indexed id, uint256 payout, uint256 refund);

    IERC20 public immutable token;
    uint256 public streamCount;
    mapping(uint256 id => Stream) private streams;
    uint256 private escrow;
    bool private entered;

    constructor(IERC20 token_) {
        if (address(token_).code.length == 0) revert InvalidToken();
        token = token_;
    }

    modifier nonReentrant() {
        if (entered) revert ReentrantCall();
        entered = true;
        _;
        entered = false;
    }

    function getStream(uint256 id) external view returns (Stream memory) {
        return streams[id];
    }

    /// @notice Total still owed across all active streams, excluding unsolicited token transfers.
    function outstanding() external view returns (uint256) {
        return escrow;
    }

    function claimable(uint256 id) external view returns (uint256) {
        Stream storage s = streams[id];
        return s.status == Status.Active ? _vested(s) - s.withdrawn : 0;
    }

    function create(address recipient, uint128 amount, uint64 start, uint64 end)
        external
        nonReentrant
        returns (uint256 id)
    {
        if (
            recipient == address(0) || recipient == address(this) || amount == 0 || start < block.timestamp
                || end <= start
        ) {
            revert InvalidStream();
        }
        uint256 beforeBalance = token.balanceOf(address(this));
        if (
            !token.transferFrom(msg.sender, address(this), amount)
                || token.balanceOf(address(this)) != beforeBalance + amount
        ) {
            revert TransferMismatch();
        }
        id = ++streamCount;
        streams[id] = Stream(msg.sender, recipient, amount, 0, start, end, Status.Active);
        escrow += amount;
        emit Created(id, msg.sender, recipient, amount, start, end);
    }

    /// @notice Recipient collects all vested units not already paid. Zero withdrawals revert.
    function withdraw(uint256 id) external nonReentrant returns (uint256 amount) {
        Stream storage s = streams[id];
        if (s.status != Status.Active) revert NotActive();
        if (msg.sender != s.recipient) revert Unauthorized();
        uint256 vested = _vested(s);
        amount = vested - s.withdrawn;
        if (amount == 0) revert NothingVested();

        s.withdrawn = uint128(vested);
        if (vested == s.deposit) s.status = Status.Completed;
        escrow -= amount;
        _pay(s.recipient, amount);
        emit Withdrawn(id, amount);
    }

    /// @notice Creator settles an active stream by paying unpaid vested units and refunding the rest.
    function cancel(uint256 id) external nonReentrant returns (uint256 payout, uint256 refund) {
        Stream storage s = streams[id];
        if (s.status != Status.Active) revert NotActive();
        if (msg.sender != s.creator) revert Unauthorized();
        uint256 vested = _vested(s);
        payout = vested - s.withdrawn;
        refund = s.deposit - vested;

        escrow -= payout + refund;
        s.withdrawn = uint128(vested);
        s.status = Status.Cancelled;
        if (payout != 0) _pay(s.recipient, payout);
        if (refund != 0) _pay(s.creator, refund);
        emit Cancelled(id, payout, refund);
    }

    function _vested(Stream storage s) private view returns (uint256) {
        if (block.timestamp <= s.start) return 0;
        if (block.timestamp >= s.end) return s.deposit;
        // A 128-bit deposit times a 64-bit elapsed interval fits in uint256.
        return uint256(s.deposit) * (block.timestamp - s.start) / (s.end - s.start);
    }

    function _pay(address to, uint256 amount) private {
        uint256 vaultBefore = token.balanceOf(address(this));
        uint256 recipientBefore = token.balanceOf(to);
        if (
            !token.transfer(to, amount) || token.balanceOf(address(this)) != vaultBefore - amount
                || token.balanceOf(to) != recipientBefore + amount
        ) revert TransferMismatch();
    }
}
