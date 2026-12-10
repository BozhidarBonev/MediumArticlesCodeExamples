// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC4626} from "@openzeppelin/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/access/Ownable.sol";

//Where lenders park money
contract CreditPool is ERC4626, Ownable {
    using SafeERC20 for IERC20;

    address public fulcrum;
    uint256 public totalBorrowed;
    uint256 public badDebt; // cumulative for test

    constructor(IERC20 asset_) ERC4626(asset_) ERC20("Credit Pool Share", "cpSHARE") Ownable(msg.sender) {}

    function totalAssets() public view override returns (uint256) {
        return IERC20(asset()).balanceOf(address(this)) + totalBorrowed;
    }

    // Can only be set once
    function setFulcrum(address _fulcrum) external onlyOwner {
        require(fulcrum == address(0), "already set");
        fulcrum = _fulcrum;
    }

    function borrow(uint256 amount) external {
        require(msg.sender == fulcrum, "only fulcrum");
        totalBorrowed += amount;
        IERC20(asset()).safeTransfer(msg.sender, amount);
    }

    function repay(uint256 principal, uint256 paid) external {
        require(msg.sender == fulcrum, "only fulcrum");
        totalBorrowed -= principal;
        if (paid < principal) badDebt += principal - paid;
        IERC20(asset()).safeTransferFrom(msg.sender, address(this), paid);
    }
}
