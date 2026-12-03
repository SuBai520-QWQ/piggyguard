// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractPayer } from "@reactive/src/base/AbstractPayer.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { MockPriceFeed } from "../src/MockPriceFeed.sol";
import { PiggyVault } from "../src/PiggyVault.sol";
import { PiggyGuardCallback } from "../src/PiggyGuardCallback.sol";

/// @notice Tests for the trust boundary of the loop: only the callback proxy
///         may call in, the injected sender must be our reactive contract, and
///         each of the three actions really moves the vault's state.
contract PiggyGuardCallbackTest is Test {
    address constant PROXY = address(0xB0B);
    address constant REACTIVE = address(0xA11CE);
    address constant STRANGER = address(0xBAD);

    MockPriceFeed feed;
    PiggyVault vault;
    PiggyGuardCallback callback;

    function setUp() public {
        feed = new MockPriceFeed(100_00000000); // $100.00
        vault = new PiggyVault(address(feed), 10_00000000); // DCA $10 / tick
        callback = new PiggyGuardCallback(IPayable(payable(PROXY)), REACTIVE, address(vault));
        vault.setExecutor(address(callback));
        vault.fundRisk(2_00000000); // 2 risk units
        vault.fundSafe(100_00000000); // $100 safe
    }

    // ---- authentication ----

    function testNonProxyCallReverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, address(this), PROXY)
        );
        callback.executeStopLoss(REACTIVE, 85_00000000, 90_00000000, 1);
    }

    function testAudit_AllActionsRejectNonProxyEvenWithCorrectSender() public {
        bytes memory expected =
            abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, address(this), PROXY);
        vm.expectRevert(expected);
        callback.executeTakeProfit(REACTIVE, 130_00000000, 120_00000000, 1);
        vm.expectRevert(expected);
        callback.executeDCA(REACTIVE, 90_00000000, 120_00000000, 1);
        assertEq(vault.riskBalance(), 2_00000000);
        assertEq(vault.safeBalance(), 100_00000000);
    }

    function testAudit_DcaForwardingRechecksBandAtDestination() public {
        feed.pushPrice(85_00000000);
        vm.prank(PROXY);
        callback.executeDCA(REACTIVE, 90_00000000, 120_00000000, 1);
        assertEq(vault.riskBalance(), 2_00000000);
        assertEq(vault.safeBalance(), 100_00000000);
        assertEq(vault.lastDcaId(), 0);
    }

    function testWrongReactiveSenderRevertsForAllActions() public {
        bytes memory expected = abi.encodeWithSelector(
            AbstractCallback.CallbackNotAuthorized.selector, STRANGER, REACTIVE
        );

        vm.expectRevert(expected);
        vm.prank(PROXY);
        callback.executeStopLoss(STRANGER, 85_00000000, 90_00000000, 1);

        vm.expectRevert(expected);
        vm.prank(PROXY);
        callback.executeTakeProfit(STRANGER, 115_00000000, 120_00000000, 1);

        vm.expectRevert(expected);
        vm.prank(PROXY);
        callback.executeDCA(STRANGER, 90_00000000, 120_00000000, 1);
    }

    // ---- forwarding: each action really changes vault state ----

    function testStopLossForwardsToVault() public {
        // fix-04: the vault executes at the feed's current price ($80),
        // with the $90 threshold from the payload re-checked there.
        feed.pushPrice(80_00000000);
        vm.prank(PROXY);
        callback.executeStopLoss(REACTIVE, 85_00000000, 90_00000000, 1);

        assertEq(vault.riskBalance(), 0);
        assertEq(vault.safeBalance(), 260_00000000); // 2 * $80 + $100
        assertEq(vault.lastStopLossId(), 1);
    }

    function testTakeProfitForwardsToVault() public {
        feed.pushPrice(120_00000000); // condition holds at the feed price
        vm.prank(PROXY);
        callback.executeTakeProfit(REACTIVE, 115_00000000, 120_00000000, 1);

        assertEq(vault.riskBalance(), 1_00000000); // sold 50%
        assertEq(vault.safeBalance(), 220_00000000); // 1 * $120 + $100
        assertEq(vault.lastTakeProfitId(), 1);
    }

    function testDcaForwardsToVault() public {
        vm.prank(PROXY);
        callback.executeDCA(REACTIVE, 90_00000000, 120_00000000, 1);

        assertEq(vault.safeBalance(), 90_00000000); // spent $10
        assertEq(vault.riskBalance(), 2_10000000); // bought 0.1 at $100
        assertEq(vault.lastDcaId(), 1);
    }

    // ---- M3 at the integration boundary ----

    function testReplayedCallbackIsIgnoredByVault() public {
        feed.pushPrice(80_00000000);
        vm.prank(PROXY);
        callback.executeStopLoss(REACTIVE, 85_00000000, 90_00000000, 1);
        assertEq(vault.safeBalance(), 260_00000000);

        // Same payload delivered twice: the vault must not sell again.
        vm.prank(PROXY);
        callback.executeStopLoss(REACTIVE, 85_00000000, 90_00000000, 1);
        assertEq(vault.riskBalance(), 0);
        assertEq(vault.safeBalance(), 260_00000000);
        assertEq(vault.lastStopLossId(), 1);
    }

    // ---- M6: constructor zero-address validation ----

    function testConstructorRejectsZeroProxy() public {
        vm.expectRevert(PiggyGuardCallback.ZeroAddress.selector);
        new PiggyGuardCallback(IPayable(payable(address(0))), REACTIVE, address(vault));
    }

    function testConstructorRejectsZeroReactive() public {
        vm.expectRevert(PiggyGuardCallback.ZeroAddress.selector);
        new PiggyGuardCallback(IPayable(payable(PROXY)), address(0), address(vault));
    }

    function testConstructorRejectsZeroVault() public {
        vm.expectRevert(PiggyGuardCallback.ZeroAddress.selector);
        new PiggyGuardCallback(IPayable(payable(PROXY)), REACTIVE, address(0));
    }

    // ---- reserve visibility (stage-3 optimisation) ----

    function testProxyReservesAndDebtPassThrough() public {
        vm.mockCall(
            PROXY, abi.encodeWithSignature("reserves(address)", address(callback)), abi.encode(777)
        );
        vm.mockCall(PROXY, abi.encodeCall(IPayable.debt, (address(callback))), abi.encode(55));
        assertEq(callback.proxyReserves(), 777);
        assertEq(callback.proxyDebt(), 55);
    }
}
