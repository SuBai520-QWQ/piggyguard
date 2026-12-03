// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { MockPriceFeed } from "../src/MockPriceFeed.sol";
import { PiggyVault } from "../src/PiggyVault.sol";
import { PiggyGuardCallback } from "../src/PiggyGuardCallback.sol";
import { PiggyGuardReactive } from "../src/PiggyGuardReactive.sol";

/// @notice Minimal view of the Reactive callback proxy on Base Sepolia: only
///         the reserve top-up WireUpBase needs. Declared here (rather than
///         relying on the full IPayable surface) so the script compiles
///         against any proxy build that exposes depositTo(address).
interface ICallbackProxy {
    function depositTo(address recipient) external payable;
}

/// @title PiggyGuard deploy script (stage 3 — testnets only).
/// @notice Deploy order follows plan §2.2: feed + vault (Base Sepolia) ->
///         reactive (Lasna, payable 0.1 lREACT) -> callback (Base Sepolia)
///         -> vault executor, result subscriptions and callback wiring.
///         Four steps, each on a specific chain — a script may only talk to
///         contracts that live on the chain its --rpc-url points at:
///           Step 1 (Base Sepolia): `forge script script/Deploy.s.sol:DeployBase
///             --rpc-url $BASE_SEPOLIA_RPC --broadcast`
///           Step 2 (Lasna): `forge script script/Deploy.s.sol:DeployReactive
///             --rpc-url $LASNA_RPC --broadcast`
///           Step 3 (Base Sepolia): `forge script script/Deploy.s.sol:WireUpBase
///             --rpc-url $BASE_SEPOLIA_RPC --broadcast`
///           Step 4 (Lasna): `forge script script/Deploy.s.sol:WireUpReactive
///             --rpc-url $LASNA_RPC --broadcast`
///         Required env vars: PRIVATE_KEY, BASE_SEPOLIA_CALLBACK_PROXY
///         (Base Sepolia callback proxy address, from dev.reactive.network),
///         plus the addresses printed by earlier steps (PRICE_FEED, VAULT,
///         REACTIVE, CALLBACK). Optional: INITIAL_PRICE (default $100),
///         STOP_LOSS (default $90), TAKE_PROFIT (default $120), DCA_AMOUNT
///         (default $10), REACTIVE_RESERVE (default 0.1 ether — the Lasna
///         reserve the reactive contract starts with; size it as
///         expected reactions × per-reaction cost and re-check `debt`
///         before demo day, see README "Reserves"), CALLBACK_RESERVE
///         (default 0.05 ether, in wei — the Base Sepolia reserve
///         WireUpBase tops up to this reserve at the callback proxy;
///         0 skips the deposit; outstanding debt must be settled separately).
///         After deployment: fund the reactive contract's SYSTEM reserves with
///         `depositTo` (lREACT) and the callback contract's proxy reserves
///         (Base Sepolia ETH) — see README "Reserves" — or the loop silently
///         stops (plan R4). WireUpBase now performs the callback-side
///         deposit itself.
contract DeployBase is Script {
    function run() external {
        require(block.chainid == 84532, "Base Sepolia only");
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        uint256 initialPrice = vm.envOr("INITIAL_PRICE", uint256(100_00000000));
        uint256 dcaAmount = vm.envOr("DCA_AMOUNT", uint256(10_00000000));

        // Prices are 8-decimal fixed point, not dollars: a bare `100` here
        // would mean $0.000001 instead of $100.
        require(
            initialPrice >= 1e8,
            "INITIAL_PRICE must be >= 1e8 (8-decimal fixed point: 1e8 == $1.00)"
        );
        require(dcaAmount != 0, "DCA_AMOUNT is zero");

        vm.startBroadcast(deployerKey);
        MockPriceFeed feed = new MockPriceFeed(initialPrice);
        PiggyVault vault = new PiggyVault(address(feed), dcaAmount);
        vm.stopBroadcast();

        console.log("MockPriceFeed:", address(feed));
        console.log("PiggyVault:", address(vault));
        console.log("NEXT: deploy reactive on Lasna (DeployReactive), then");
        console.log("WireUpBase on Base Sepolia, then WireUpReactive on Lasna.");
        console.log("NOTE: the callback contract is deployed by WireUpBase, once");
        console.log("the reactive address is known (its address is immutable).");
    }
}

contract DeployReactive is Script {
    /// @notice Cron100 topic — must equal PiggyGuardReactive.CRON100_TOPIC.
    uint256 private constant CRON100_TOPIC =
        0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70;

    function run() external {
        require(block.chainid == 5318007, "Lasna only");
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address priceFeed = vm.envAddress("PRICE_FEED");
        uint256 stopLoss = vm.envOr("STOP_LOSS", uint256(90_00000000));
        uint256 takeProfit = vm.envOr("TAKE_PROFIT", uint256(120_00000000));
        // Reserve the reactive contract starts with (review H4/L7): was a
        // hardcoded 0.1 ether; now env-configurable with the same default.
        uint256 reserve = vm.envOr("REACTIVE_RESERVE", uint256(0.1 ether));

        // Thresholds are 8-decimal fixed point, not dollars: a bare `90`
        // would mean $0.0000009, i.e. a stop-loss that can never trigger.
        require(
            stopLoss >= 1e8,
            "STOP_LOSS must be >= 1e8 (8-decimal fixed point: 1e8 == $1.00)"
        );
        require(
            takeProfit >= 1e8,
            "TAKE_PROFIT must be >= 1e8 (8-decimal fixed point: 1e8 == $1.00)"
        );

        vm.startBroadcast(deployerKey);
        PiggyGuardReactive guard = new PiggyGuardReactive{ value: reserve }(
            priceFeed, stopLoss, takeProfit, CRON100_TOPIC
        );
        vm.stopBroadcast();

        console.log("PiggyGuardReactive (Lasna):", address(guard));
        console.log("NEXT (Base Sepolia): WireUpBase with REACTIVE=%s", address(guard));
    }
}

contract WireUpBase is Script {
    /// @notice Base Sepolia only. Deploys the callback contract and points the
    ///         vault's executor at it. Must NOT touch the Lasna reactive
    ///         contract: on this chain that address has no code, so a call to
    ///         it would revert the whole broadcast (review C1).
    function run() external {
        require(block.chainid == 84532, "Base Sepolia only");
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address proxy = vm.envAddress("BASE_SEPOLIA_CALLBACK_PROXY");
        address reactive = vm.envAddress("REACTIVE");
        address vaultAddr = vm.envAddress("VAULT");
        // Callback-delivery reserve, in wei. 0 means "already funded, or
        // fund it by hand later" and skips the deposit instead of reverting.
        uint256 callbackReserve = vm.envOr("CALLBACK_RESERVE", uint256(0.05 ether));
        // Fail fast on a mistyped VAULT (review M7): the vault lives on this
        // chain, so it must have code here. The reactive address must NOT be
        // checked — it lives on Lasna and has no code on Base Sepolia (C1).
        require(vaultAddr.code.length > 0, "VAULT has no code on this chain");
        // Same fail-fast for the callback proxy: a mistyped proxy address
        // would deploy a callback whose onlyServiceProvider guard can never
        // be satisfied, and every callback would then be rejected.
        require(
            proxy.code.length > 0,
            "BASE_SEPOLIA_CALLBACK_PROXY has no code on this chain"
        );
        PiggyVault vault = PiggyVault(vaultAddr);
        require(vault.owner() == vm.addr(deployerKey), "not the vault owner");
        PiggyGuardCallback callback = PiggyGuardCallback(payable(vault.executor()));

        if (address(callback) == address(0)) {
            vm.broadcast(deployerKey);
            callback = new PiggyGuardCallback(IPayable(payable(proxy)), reactive, vaultAddr);
            vm.broadcast(deployerKey);
            vault.setExecutor(address(callback));
        } else {
            require(address(callback.vault()) == vaultAddr && callback._CALLBACK_SENDER() == reactive
                && address(callback._SERVICE_PROVIDER()) == proxy, "existing executor wiring differs");
        }
        // The callback proxy bills delivery to the callback contract, so the
        // callback needs a reserve before the first callback lands (plan R4).
        // Without it the loop stops silently on the first delivery.
        uint256 deposited;
        if (callbackReserve > 0) {
            require(callback.proxyDebt() == 0, "settle callback debt before wiring");
            uint256 credit = callback.proxyReserves();
            if (callbackReserve > credit) {
                deposited = callbackReserve - credit;
                vm.broadcast(deployerKey);
                ICallbackProxy(proxy).depositTo{ value: deposited }(address(callback));
                require(callback.proxyReserves() == callbackReserve, "callback reserve not credited");
            }
        }
        console.log("PiggyGuardCallback (Base Sepolia):", address(callback));
        console.log("vault.executor =", address(callback));
        if (callbackReserve > 0) {
            console.log("callback proxy reserve deposited (wei):", deposited);
        } else {
            console.log("CALLBACK_RESERVE is 0: existing reserve unchanged");
        }
        console.log("NEXT (Lasna): WireUpReactive with CALLBACK=%s", address(callback));
    }
}

contract WireUpReactive is Script {
    /// @notice Lasna only. Backfills the callback and vault addresses on the
    ///         reactive contract and enables the vault-result subscriptions.
    function run() external {
        require(block.chainid == 5318007, "Lasna only");
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address reactive = vm.envAddress("REACTIVE");
        address callbackAddr = vm.envAddress("CALLBACK");
        address vaultAddr = vm.envAddress("VAULT");
        // Fail fast on a mistyped REACTIVE (review M7): unlike in WireUpBase,
        // the reactive contract DOES live on this chain (Lasna).
        require(reactive.code.length > 0, "REACTIVE has no code on this chain");
        require(callbackAddr != address(0) && vaultAddr != address(0), "zero Base address");
        PiggyGuardReactive guard = PiggyGuardReactive(payable(reactive));

        vm.startBroadcast(deployerKey);
        guard.setVault(vaultAddr);
        if (guard.callback() != callbackAddr) guard.setCallback(callbackAddr);
        vm.stopBroadcast();

        console.log("PiggyGuardReactive (Lasna):", reactive);
        console.log("reactive.callback =", callbackAddr);
        console.log("reactive.vault =", vaultAddr);
    }
}
