// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { MockPriceFeed } from "../src/MockPriceFeed.sol";
import { PiggyVault } from "../src/PiggyVault.sol";
import { PiggyGuardCallback } from "../src/PiggyGuardCallback.sol";
import { PiggyGuardReactive } from "../src/PiggyGuardReactive.sol";
import { MockSystem } from "./mocks/MockSystem.sol";

/// @notice Exercises real request payloads, proxy authentication, vault trades,
///         and result logs together, including delayed and repeated delivery.
contract AuditRegressionTest is Test {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    MockSystem system;
    MockPriceFeed feed;
    PiggyVault vault;
    PiggyGuardReactive guard;
    PiggyGuardCallback callback;
    uint256 private priceIndex;
    uint256 private cronNumber;

    function setUp() public {
        vm.etch(SYSTEM, type(MockSystem).runtimeCode);
        system = MockSystem(payable(SYSTEM));
        feed = new MockPriceFeed(100e8);
        vault = new PiggyVault(address(feed), 10e8);
        guard = new PiggyGuardReactive(address(feed), 90e8, 120e8,
            0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70);
        callback = new PiggyGuardCallback(IPayable(payable(SYSTEM)), address(guard), address(vault));
        vault.setExecutor(address(callback));
        guard.setCallback(address(callback));
        guard.setVault(address(vault));
        vault.fundRisk(2e8);
        vault.fundSafe(100e8);
    }

    function _log(address emitter, uint256 chainId, uint256 topic, uint256 topic1, bytes memory data)
        internal view returns (IReactive.LogRecord memory record)
    {
        record.chainId = chainId;
        record.contractAddress = emitter;
        record.topic0 = topic;
        record.topic1 = topic1;
        record.data = data;
        record.blockNumber = block.number;
    }

    function _price(uint256 price) internal {
        feed.pushPrice(price);
        IReactive.LogRecord memory record =
            _log(address(feed), 84532, guard.PRICE_UPDATED_TOPIC(), price, abi.encode(block.timestamp));
        record.logIndex = ++priceIndex;
        vm.prank(SYSTEM);
        guard.react(record);
    }

    function _cron() internal {
        cronNumber += 100;
        IReactive.LogRecord memory record =
            _log(guard.CRON_CONTRACT(), 5318007, guard.CRON100_TOPIC(), 0, abi.encode(cronNumber));
        vm.prank(SYSTEM);
        guard.react(record);
    }

    function _deliver(bytes memory payload, bool relayResults) internal {
        // Model the trusted proxy replacing the first ABI argument only.
        address sender = address(guard);
        assembly { mstore(add(payload, 36), sender) }
        vm.recordLogs();
        vm.prank(SYSTEM);
        (bool success, bytes memory reason) = address(callback).call(payload);
        if (!success) assembly { revert(add(reason, 32), mload(reason)) }
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (!relayResults) return;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(vault)) continue;
            IReactive.LogRecord memory record =
                _log(address(vault), 84532, uint256(logs[i].topics[0]), 0, logs[i].data);
            vm.prank(SYSTEM);
            guard.react(record);
        }
    }

    function testAudit_ExecutedTakeProfitCannotSellAgainWithoutNewCrossing() public {
        _price(130e8);
        _deliver(system.lastPayload(), true);
        assertEq(vault.riskBalance(), 1e8);
        assertEq(vault.safeBalance(), 230e8);
        _price(130e8);
        assertEq(system.callbackRequests(), 1, "confirmed crossing must stay latched");
        _cron();
        assertEq(system.callbackRequests(), 1, "DCA must yield outside the band");
        _price(100e8);
        _price(130e8);
        assertEq(system.callbackRequests(), 2, "a new crossing must still work");
        _deliver(system.lastPayload(), true);
        assertEq(vault.riskBalance(), 0.5e8);
    }

    function testAudit_RedTeamDelayedTakeProfitRetryCannotSellTwiceAndFundsWithdraw() public {
        _price(130e8);
        bytes memory original = system.lastPayload();
        // A timeout cannot tell a failed delivery from a slow delivery or a
        // successful trade whose result log was delayed.
        vm.roll(block.number + guard.REARM_TIMEOUT_BLOCKS() + 1);
        _cron();
        bytes memory retry = system.lastPayload();
        assertEq(system.callbackRequests(), 2);
        _deliver(original, false);
        _deliver(retry, true);
        assertEq(vault.riskBalance(), 1e8, "retry must share the original monetary action id");
        assertEq(vault.safeBalance(), 230e8);
        assertEq(guard.pendingTakeProfitId(), 0, "the replay receipt must close the missing confirmation");
        assertTrue(guard.takeProfitLatched());
        vm.roll(block.number + guard.REARM_TIMEOUT_BLOCKS() + 1);
        _cron();
        assertEq(system.callbackRequests(), 2, "do not bill another retry for a settled sale");
        vault.withdrawRisk(1e8);
        vault.withdrawSafe(230e8);
        assertEq(vault.riskBalance(), 0);
        assertEq(vault.safeBalance(), 0);
    }
}
