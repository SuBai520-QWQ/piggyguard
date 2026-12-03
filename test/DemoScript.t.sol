// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {Demo} from "../script/Demo.s.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {PiggyVault} from "../src/PiggyVault.sol";
import {PiggyGuardCallback} from "../src/PiggyGuardCallback.sol";

/// @dev Called by the single script integration test because vm.setEnv is
///      process-wide and concurrent script test cases would race each other.
abstract contract DemoScriptAssertions is Test {
    function _assertDemoWiringAndSeed(
        uint256 deployerKey, MockPriceFeed demoFeed, PiggyVault demoVault, PiggyGuardCallback demoCallback
    ) internal {
        address demoDeployer = vm.addr(deployerKey);
        vm.startPrank(demoDeployer);
        MockPriceFeed unrelatedFeed = new MockPriceFeed(100e8);
        PiggyVault unrelatedVault = new PiggyVault(address(demoFeed), 10e8);
        PiggyGuardCallback unrelatedCallback =
            new PiggyGuardCallback(IPayable(payable(address(0xB0B))), address(0xCA11), address(unrelatedVault));
        vm.stopPrank();
        Demo demo = new Demo();
        vm.setEnv("PRIVATE_KEY", vm.toString(deployerKey));
        vm.setEnv("PRICE_FEED", vm.toString(address(unrelatedFeed)));
        vm.setEnv("VAULT", vm.toString(address(demoVault)));
        vm.setEnv("CALLBACK", vm.toString(address(demoCallback)));
        vm.setEnv("DEMO_RISK", "200000000");
        vm.setEnv("DEMO_SAFE", "10000000000");
        vm.setEnv("DEMO_PRICE", "8500000000");
        // A same-owner feed still needs to be the vault's execution feed.
        vm.expectRevert("vault.priceFeed() != PRICE_FEED");
        demo.run();
        assertEq(demoVault.riskBalance(), 0);
        assertEq(demoVault.safeBalance(), 0);
        assertEq(unrelatedFeed.latestPrice(), 100e8);

        vm.setEnv("PRICE_FEED", vm.toString(address(demoFeed)));
        vm.prank(demoDeployer);
        demoVault.setExecutor(address(unrelatedCallback));
        vm.setEnv("CALLBACK", vm.toString(address(unrelatedCallback)));
        vm.expectRevert("callback.vault() != VAULT");
        demo.run();
        assertEq(demoVault.riskBalance(), 0);
        assertEq(demoVault.safeBalance(), 0);
        assertEq(demoFeed.latestPrice(), 100e8);

        vm.prank(demoDeployer);
        demoVault.setExecutor(address(demoCallback));
        vm.setEnv("CALLBACK", vm.toString(address(demoCallback)));
        vm.setEnv("DEMO_SAFE", "0");
        vm.expectRevert("demo funding amount is zero");
        demo.run();
        assertEq(demoVault.riskBalance(), 0);
        vm.setEnv("DEMO_SAFE", "10000000000");
        vm.prank(demoDeployer);
        demoVault.pause();
        vm.expectRevert("vault is paused");
        demo.run();
        vm.prank(demoDeployer);
        demoVault.unpause();
        demo.run();
        assertEq(demoVault.riskBalance(), 2e8);
        assertEq(demoVault.safeBalance(), 100e8);
        assertEq(demoFeed.latestPrice(), 85e8);
    }
}
