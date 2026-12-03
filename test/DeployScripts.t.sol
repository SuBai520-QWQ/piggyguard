// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {DeployBase, DeployReactive, WireUpBase, WireUpReactive} from "../script/Deploy.s.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {PiggyVault} from "../src/PiggyVault.sol";
import {PiggyGuardCallback} from "../src/PiggyGuardCallback.sol";
import {PiggyGuardReactive} from "../src/PiggyGuardReactive.sol";
import {MockSystem} from "./mocks/MockSystem.sol";
import {DemoScriptAssertions} from "./DemoScript.t.sol";

/// @dev Tests the real script entry points without broadcasting transactions.
contract DeployScriptsTest is DemoScriptAssertions {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    uint256 constant DEPLOYER_KEY = 0xA11CE;

    address deployer;
    MockSystem system;
    MockPriceFeed feed;
    PiggyVault vault;
    PiggyGuardReactive guard;

    function setUp() public {
        deployer = vm.addr(DEPLOYER_KEY);
        vm.deal(deployer, 1 ether);
        vm.etch(SYSTEM, type(MockSystem).runtimeCode);
        system = MockSystem(payable(SYSTEM));
        vm.setEnv("PRIVATE_KEY", vm.toString(DEPLOYER_KEY));
    }

    function testDeploymentAndDemoScriptWiring() public {
        _assertDeployBase();
        _assertDeployReactiveNativeReserve();
        _assertWireUpBaseProxyReserve();
        _assertWireUpReactive();
        vm.chainId(84532);
        _assertDemoWiringAndSeed(DEPLOYER_KEY, feed, vault, PiggyGuardCallback(payable(vault.executor())));
    }

    function _assertWireUpReactive() internal {
        WireUpReactive wiring = new WireUpReactive();
        vm.expectRevert("Lasna only");
        wiring.run();
        vm.chainId(5318007);
        wiring.run();
        assertEq(guard.callback(), vault.executor());
        assertEq(guard.vault(), address(vault));
        assertEq(system.subscribeCalls(), 7);
        bytes32[5] memory topics = [PiggyVault.StopLossExecuted.selector, PiggyVault.StopLossSkipped.selector,
            PiggyVault.TakeProfitExecuted.selector, PiggyVault.TakeProfitSkipped.selector, PiggyVault.ActionIgnored.selector];
        for (uint256 index; index < topics.length; ++index) {
            (uint256 chainId, address emitter, uint256 topic,,,) = system.subscriptions(index + 2);
            assertEq(chainId, 84532);
            assertEq(emitter, address(vault));
            assertEq(bytes32(topic), topics[index]);
        }
        wiring.run();
        assertEq(system.subscribeCalls(), 7, "retry must not add duplicate subscriptions");
    }

    function _assertDeployBase() internal {
        vm.chainId(84532);
        vm.setEnv("INITIAL_PRICE", "10000000000");
        vm.setEnv("DCA_AMOUNT", "1000000000");
        DeployBase deployment = new DeployBase();
        uint256 nonce = vm.getNonce(deployer);
        address deployedFeed = vm.computeCreateAddress(deployer, nonce);
        address deployedVault = vm.computeCreateAddress(deployer, nonce + 1);
        deployment.run();
        feed = MockPriceFeed(deployedFeed);
        vault = PiggyVault(deployedVault);
        vm.setEnv("PRICE_FEED", vm.toString(deployedFeed));
        vm.setEnv("VAULT", vm.toString(deployedVault));
        assertEq(MockPriceFeed(deployedFeed).owner(), deployer);
        assertEq(MockPriceFeed(deployedFeed).latestPrice(), 100e8);
        assertEq(PiggyVault(deployedVault).owner(), deployer);
        assertEq(address(PiggyVault(deployedVault).priceFeed()), deployedFeed);
        assertEq(PiggyVault(deployedVault).dcaAmount(), 10e8);
    }

    function _assertDeployReactiveNativeReserve() internal {
        vm.chainId(5318007);
        vm.setEnv("STOP_LOSS", "9000000000");
        vm.setEnv("TAKE_PROFIT", "12000000000");
        vm.setEnv("REACTIVE_RESERVE", "100000000000000000");
        DeployReactive deployment = new DeployReactive();
        address deployedGuard = vm.computeCreateAddress(deployer, vm.getNonce(deployer));
        uint256 providerBalance = SYSTEM.balance;
        deployment.run();
        guard = PiggyGuardReactive(payable(deployedGuard));
        vm.setEnv("REACTIVE", vm.toString(deployedGuard));
        assertEq(PiggyGuardReactive(payable(deployedGuard)).owner(), deployer);
        assertEq(PiggyGuardReactive(payable(deployedGuard)).priceFeed(), address(feed));
        assertEq(deployedGuard.balance, 0.1 ether, "constructor value stays in the reactive contract");
        assertEq(SYSTEM.balance, providerBalance, "constructor does not call depositTo");
    }

    function _assertWireUpBaseProxyReserve() internal {
        vm.chainId(84532);
        DeployScriptProxyMock proxy = new DeployScriptProxyMock();
        vm.setEnv("BASE_SEPOLIA_CALLBACK_PROXY", vm.toString(address(proxy)));
        vm.setEnv("CALLBACK_RESERVE", "50000000000000000");
        WireUpBase wiring = new WireUpBase();
        wiring.run();
        address deployedCallback = vault.executor();
        assertEq(address(PiggyGuardCallback(payable(deployedCallback)).vault()), address(vault));
        assertEq(PiggyGuardCallback(payable(deployedCallback))._CALLBACK_SENDER(), address(guard));
        assertEq(address(PiggyGuardCallback(payable(deployedCallback))._SERVICE_PROVIDER()), address(proxy));
        assertEq(proxy.reserves(deployedCallback), 0.05 ether);
        assertEq(address(proxy).balance, 0.05 ether);
        assertEq(deployedCallback.balance, 0, "reserve is credited at the proxy");

        wiring.run();
        assertEq(vault.executor(), deployedCallback);
        assertEq(address(proxy).balance, 0.05 ether, "same target must not charge twice");
        vm.setEnv("CALLBACK_RESERVE", "60000000000000000");
        wiring.run();
        assertEq(proxy.reserves(deployedCallback), 0.06 ether, "deposit only the difference");
        vm.setEnv("CALLBACK_RESERVE", "0");
        wiring.run();
        assertEq(proxy.reserves(vault.executor()), 0.06 ether);
        assertEq(address(proxy).balance, 0.06 ether, "zero target leaves existing credit intact");
        vm.setEnv("REACTIVE", vm.toString(address(123)));
        vm.expectRevert("existing executor wiring differs");
        wiring.run();
        assertEq(vault.executor(), deployedCallback);
        vm.setEnv("REACTIVE", vm.toString(address(guard)));
        vm.setEnv("CALLBACK", vm.toString(deployedCallback));
        _assertFreshZeroReserve(proxy, wiring);
    }

    function _assertFreshZeroReserve(DeployScriptProxyMock proxy, WireUpBase wiring) internal {
        vm.prank(deployer);
        PiggyVault fresh = new PiggyVault(address(feed), 10e8);
        vm.setEnv("VAULT", vm.toString(address(fresh)));
        wiring.run();
        address recipient = fresh.executor();
        assertNotEq(recipient, address(0));
        assertEq(proxy.reserves(recipient), 0);
        vm.setEnv("CALLBACK_RESERVE", "50000000000000000");
        vm.mockCall(address(proxy), abi.encodeWithSignature("debt(address)", recipient), abi.encode(1));
        vm.expectRevert("settle callback debt before wiring");
        wiring.run();
        vm.clearMockedCalls();
        proxy.setCreditDeposits(false);
        vm.expectRevert("callback reserve not credited");
        wiring.run();
        assertEq(proxy.reserves(recipient), 0);
        assertEq(address(proxy).balance, 0.06 ether);
        proxy.setCreditDeposits(true);
        vm.setEnv("VAULT", vm.toString(address(vault)));
    }
}

contract DeployScriptProxyMock {
    mapping(address => uint256) public reserves;
    bool private creditDeposits = true;

    function setCreditDeposits(bool enabled) external {
        creditDeposits = enabled;
    }

    function depositTo(address recipient) external payable {
        if (creditDeposits) reserves[recipient] += msg.value;
    }

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    receive() external payable {}
}
