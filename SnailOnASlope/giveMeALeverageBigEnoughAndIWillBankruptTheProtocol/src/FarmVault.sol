// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC4626} from "@openzeppelin/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";

contract FarmVault is ERC4626 {
    constructor(IERC20 asset_) ERC4626(asset_) ERC20("Farm Vault Share", "fvSHARE") {}
}
