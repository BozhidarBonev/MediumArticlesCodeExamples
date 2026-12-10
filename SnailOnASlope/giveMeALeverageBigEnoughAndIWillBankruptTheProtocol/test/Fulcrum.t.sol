// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {MockUSD} from "../src/MockUSD.sol";
import {FarmVault} from "../src/FarmVault.sol";
import {CreditPool} from "../src/CreditPool.sol";
import {Fulcrum} from "../src/Fulcrum.sol";

abstract contract FulcrumBase is Test {
    uint256 constant E = 1e18;

    MockUSD usd;
    FarmVault vault;
    CreditPool pool;
    Fulcrum desk;

    address lender = makeAddr("lender");
    address alice = makeAddr("alice");
    address mallory = makeAddr("mallory");
    address constant DEAD = address(0xdead);

    function _deployDesk() internal virtual returns (Fulcrum);

    function setUp() public {
        usd = new MockUSD();
        vault = new FarmVault(usd);
        pool = new CreditPool(usd);
        desk = _deployDesk();
        pool.setFulcrum(address(desk));

        // Lenders put 10M into the pool
        usd.mint(lender, 10_000_000 * E);
        vm.startPrank(lender);
        usd.approve(address(pool), type(uint256).max);
        pool.deposit(10_000_000 * E, lender);
        vm.stopPrank();
    }


    function _open(address who, uint256 userFund, uint256 borrowAmount) internal returns (uint256 id) {
        usd.mint(who, userFund);
        vm.startPrank(who);
        usd.approve(address(desk), userFund);
        id = desk.openPosition(userFund, borrowAmount);
        vm.stopPrank();
    }

    function _shock(uint256 ppm) internal {
        uint256 loss = vault.totalAssets() * ppm / 1_000_000;
        vm.prank(address(vault));
        usd.transfer(DEAD, loss);
    }

    function _trueLeverage(uint256 userFund, uint256 borrowAmount) internal pure returns (uint256) {
        return (userFund + borrowAmount) * E / userFund;
    }
}


contract FulcrumVulnerableTest is FulcrumBase {
    function _deployDesk() internal override returns (Fulcrum) {
        // maxLeverage 5x, minCollateralPct 10%, minBorrow 20, maxPerPosition 1M, maxTotal 5M
        return new Fulcrum(usd, vault, pool, 5 * E, E / 10, 20 * E, 1_000_000 * E, 5_000_000 * E);
    }

    function test_measuredLeverageIsStuckBelow2x() public view {
        // The 40x position: 2,500 of my own + 97,500 borrowed = 100,000 deposited
        uint256 measured = desk.leverageOf(100_000 * E, 97_500 * E);
        console2.log("measured leverage (x100):", measured * 100 / E);
        assertEq(measured, 1.975e18);
        assertLt(measured, 2 * E);
    }

    function testFuzz_leverageCheckIsATautology(uint256 collateral, uint256 debt) public view {
        collateral = bound(collateral, 1, type(uint128).max);
        debt = bound(debt, 0, collateral);
        assertLe(desk.leverageOf(collateral, debt), 2 * E);
    }

    function test_open40xPosition() public {
        uint256 id = _open(mallory, 2_500 * E, 97_500 * E);
        assertEq(id, 1);

        console2.log("my money:", uint256(2_500));
        console2.log("borrowed:", uint256(97_500));
        console2.log("true leverage (x):", _trueLeverage(2_500 * E, 97_500 * E) / E);
        console2.log("max allowed (x):", desk.maxLeverage() / E);
    }

    function testFuzz_anyPositionUpTo41xOpens(uint256 borrowAmount) public {
        borrowAmount = bound(borrowAmount, 20 * E, 1_000_000 * E);
        uint256 userFund = borrowAmount / 40 + 1;

        _open(mallory, userFund, borrowAmount);

        assertGt(_trueLeverage(userFund, borrowAmount), 5 * E, "desk accepted something above its own 5x cap");
    }

    function test_tinyMoveLiquidatesTheFortyX() public {
        uint256 aliceId = _open(alice, 20_000 * E, 80_000 * E); // 5x by the book
        uint256 malloryId = _open(mallory, 2_500 * E, 97_500 * E); // 40x

        assertFalse(desk.isLiquidatable(aliceId));
        assertFalse(desk.isLiquidatable(malloryId));

        _shock(1_000); // -0.1%

        assertFalse(desk.isLiquidatable(aliceId), "5x position shrugs it off");
        assertTrue(desk.isLiquidatable(malloryId), "40x position is already liquidatable");
    }

    function test_fiveXSurvivesA5PercentDrop() public {
        uint256 aliceId = _open(alice, 20_000 * E, 80_000 * E);

        _shock(50_000); // -5%

        assertFalse(desk.isLiquidatable(aliceId));
        assertEq(pool.badDebt(), 0);
    }

    function test_fortyXTurnsA5PercentDropIntoBadDebt() public {
        uint256 id = _open(mallory, 2_500 * E, 97_500 * E);
        uint256 lendersBefore = pool.totalAssets();

        _shock(50_000); // -5%: position is now worth 95,000 against 97,500 of debt

        assertTrue(desk.isLiquidatable(id));

        address liquidator = makeAddr("liquidator");
        vm.prank(liquidator);
        desk.liquidate(id);

        uint256 lost = lendersBefore - pool.totalAssets();
        console2.log("bad debt:", pool.badDebt() / E);
        console2.log("lenders lost :", lost / E);
        console2.log("liquidator profit:", usd.balanceOf(liquidator) / E);

        assertEq(pool.badDebt(), 2_500 * E);
        assertEq(lost, 2_500 * E);
        assertEq(usd.balanceOf(liquidator), 0, "nothing left to liquidate for, so nobody is incentivised to hurry");
    }

    function test_badDebtZone() public {
        uint256[7] memory drops = [uint256(10_000), 25_000, 30_000, 50_000, 100_000, 190_000, 210_000]; // 1, 2.5, 3, 5, 10, 19, 21 %

        console2.log("drop (bps) | bad debt @40x | bad debt @5x");
        for (uint256 i; i < drops.length; ++i) {
            uint256 snap = vm.snapshotState();
            uint256 badFortyX = _dropAndLiquidate(2_500 * E, 97_500 * E, drops[i]);
            vm.revertToState(snap);

            snap = vm.snapshotState();
            uint256 badFiveX = _dropAndLiquidate(20_000 * E, 80_000 * E, drops[i]);
            vm.revertToState(snap);

            console2.log(drops[i] / 100, badFortyX / E, badFiveX / E);
        }
    }

    function _dropAndLiquidate(uint256 userFund, uint256 borrowAmount, uint256 ppm) internal returns (uint256) {
        uint256 id = _open(mallory, userFund, borrowAmount);
        _shock(ppm);
        if (desk.isLiquidatable(id)) {
            vm.prank(makeAddr("liq"));
            desk.liquidate(id);
        }
        return pool.badDebt();
    }
}
