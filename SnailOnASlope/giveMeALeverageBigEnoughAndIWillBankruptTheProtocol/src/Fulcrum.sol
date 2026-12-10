// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/access/Ownable.sol";
import {FarmVault} from "./FarmVault.sol";
import {CreditPool} from "./CreditPool.sol";

// Leveraged desk, you add money, borrow more and all is sent to vault
// Rules:
// 1. No position can have more leverage than maxLeverage (5x)
// 2. Liquidations happen when equity is below minCollateralPct of the collateral it would need at max leverage
// 3. New positions should not be liquidatable from the start
contract Fulcrum is Ownable {
    using SafeERC20 for IERC20;

    struct Position {
        address owner;
        uint256 shares; // FarmVault shares
        uint256 initCollateral; // user money + borrowed money
        uint256 debt; // what is oweed to pool
    }

    IERC20 public immutable asset;
    FarmVault public immutable vault;
    CreditPool public immutable pool;

    // 5x in e18 = 5e18 default
    uint256 public maxLeverage;
    // Default 10% in e18 = 0.1e18
    uint256 public minCollateralPct;
    uint256 public minBorrow;
    uint256 public maxBorrowPerPosition;
    uint256 public maxTotalBorrowed;
    uint256 public totalBorrowed;

    uint256 public nextId = 1;
    mapping(uint256 => Position) public positions;

    constructor(
        IERC20 _asset,
        FarmVault _vault,
        CreditPool _pool,
        uint256 _maxLeverage,
        uint256 _minCollateralPct,
        uint256 _minBorrow,
        uint256 _maxBorrowPerPosition,
        uint256 _maxTotalBorrowed
    ) Ownable(msg.sender) {
        asset = _asset;
        vault = _vault;
        pool = _pool;
        maxLeverage = _maxLeverage;
        minCollateralPct = _minCollateralPct;
        minBorrow = _minBorrow;
        maxBorrowPerPosition = _maxBorrowPerPosition;
        maxTotalBorrowed = _maxTotalBorrowed;

        _asset.forceApprove(address(_vault), type(uint256).max);
        _asset.forceApprove(address(_pool), type(uint256).max);
    }

    /// @param userFund User supplied money
    /// @param borrowAmount Money borrowed on top
    function openPosition(uint256 userFund, uint256 borrowAmount) external returns (uint256 id) {
        asset.safeTransferFrom(msg.sender, address(this), userFund);
        pool.borrow(borrowAmount);

        uint256 shares = vault.deposit(userFund + borrowAmount, address(this));

        Position memory p;
        p.owner = msg.sender;
        p.shares = shares;
        p.initCollateral = vault.convertToAssets(shares); // value of the whole deposit
        p.debt = borrowAmount;

        totalBorrowed += borrowAmount;
        _checkLimits(p);

        id = nextId++;
        positions[id] = p;

        // Rule 3
        require(!isLiquidatable(id), "No liquidatable new positions");
    }

    function closePosition(uint256 id) external {
        Position memory p = positions[id];
        require(p.owner == msg.sender, "not owner");

        uint256 proceeds = vault.redeem(p.shares, address(this), address(this));
        require(proceeds >= p.debt, "wait for liquidation");

        pool.repay(p.debt, p.debt);
        totalBorrowed -= p.debt;
        delete positions[id];

        asset.safeTransfer(msg.sender, proceeds - p.debt);
    }

    function liquidate(uint256 id) external {
        require(isLiquidatable(id), "isn't liquidatable");
        Position memory p = positions[id];

        uint256 proceeds = vault.redeem(p.shares, address(this), address(this));
        uint256 repayment = proceeds < p.debt ? proceeds : p.debt;

        pool.repay(p.debt, repayment); // repayment < debt => bad debt, paid by lenders
        totalBorrowed -= p.debt;
        delete positions[id];

        if (proceeds > repayment) asset.safeTransfer(msg.sender, proceeds - repayment);
    }

    function isLiquidatable(uint256 id) public view returns (bool) {
        Position memory p = positions[id];

        uint256 value = vault.convertToAssets(p.shares);
        uint256 owed = p.debt;

        // maxLeverage = 5x  => base = debt / 4
        uint256 base = (owed * 1e18) / (maxLeverage - 1e18);
        base = base < p.initCollateral ? base : p.initCollateral;

        if (owed > value) return true;
        return value - owed < (minCollateralPct * base) / 1e18;
    }

    function leverageOf(uint256 collateral, uint256 debt)
     public pure virtual returns (uint256) {
        // leverage = (collateral + debt) / collateral
        return ((collateral + debt) * 1e18) / collateral;
    }

    function _checkLimits(Position memory p) internal view {
        //Always less than 2
        uint256 leverage = leverageOf(p.initCollateral, p.debt);

        require(p.debt >= minBorrow, "position must be at least minBorrow");
        require(leverage <= maxLeverage, "too high x leverage");
        require(p.debt <= maxBorrowPerPosition, "too high borrow for one position");
        require(totalBorrowed <= maxTotalBorrowed, "exceeded borrow limit");
    }
}
