// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";
import { PiggyVault } from "./PiggyVault.sol";

/// @notice Minimal view of the callback proxy's reserve ledger. The lib's
///         IPayable exposes debt() only; the deployed proxy also exposes
///         reserves(address) (verified live on Base Sepolia), declared here
///         the same way script/Deploy.s.sol declares its minimal proxy view.
interface ICallbackProxyReserves {
    function reserves(address contract_) external view returns (uint256);
}

/// @title PiggyGuardCallback — destination-chain callback receiver (Base Sepolia).
/// @notice The contract the Reactive network calls back into. Authentication is
///         the Omni double guard (inherited from AbstractCallback):
///         - onlyServiceProvider: caller must be the destination-chain callback
///           proxy (its address is a constructor argument — the Base Sepolia
///           proxy address comes from the official docs at deploy time);
///         - onlyCallbackSender: the address the proxy injects into the
///           payload's first 160 bits must be our PiggyGuardReactive contract.
///         Each function forwards one automated action to the PiggyVault.
/// @dev This contract holds no trading position. The proxy can collect fees
///      from its prepaid credit or request native funds via inherited pay().
///      Deploy order (plan §2.2): reactive first,
///      then this contract, then setCallback() backfills the address.
contract PiggyGuardCallback is AbstractCallback {
    event ActionReceived(
        string action, address indexed reactiveSender, uint256 price, uint256 actionId
    );

    error ZeroAddress();

    PiggyVault public immutable vault;

    constructor(IPayable callbackProxy_, address reactiveContract_, address vault_)
        payable
        AbstractCallback(callbackProxy_, reactiveContract_)
    {
        // A zero in any of the three wiring addresses would silently disable
        // authentication or forwarding; fail the deployment instead.
        if (
            address(callbackProxy_) == address(0) || reactiveContract_ == address(0)
                || vault_ == address(0)
        ) revert ZeroAddress();
        vault = PiggyVault(vault_);
    }

    /// @notice Stop-loss: sell the whole risk position. The payload carries
    ///         the trigger price (for logs) and the stop-loss threshold, so
    ///         the vault can re-check the condition and execute at the
    ///         feed's current price (fix-04, Perch round-3 C1/C2).
    function executeStopLoss(address sender, uint256 price, uint256 stopLossThreshold, uint256 actionId)
        external
        onlyServiceProvider
        onlyCallbackSender(sender)
    {
        emit ActionReceived("stopLoss", sender, price, actionId);
        vault.executeStopLoss(price, stopLossThreshold, actionId);
    }

    /// @notice Take-profit: sell half the risk position. Same payload
    ///         shape as the stop-loss: trigger price plus the take-profit
    ///         threshold for the vault's execution-time re-check.
    function executeTakeProfit(
        address sender,
        uint256 price,
        uint256 takeProfitThreshold,
        uint256 actionId
    ) external onlyServiceProvider onlyCallbackSender(sender) {
        emit ActionReceived("takeProfit", sender, price, actionId);
        vault.executeTakeProfit(price, takeProfitThreshold, actionId);
    }

    /// @notice DCA tick: buy the risk asset with the vault's fixed DCA amount.
    ///         The payload carries the strategy band for an execution-time
    ///         check; the vault reads the price from the feed itself. The event
    ///         carries the feed price seen at receipt time so off-chain
    ///         parsers can reconcile the execution (fix-03, Perch P22).
    function executeDCA(
        address sender,
        uint256 stopLossThreshold,
        uint256 takeProfitThreshold,
        uint256 actionId
    ) external onlyServiceProvider onlyCallbackSender(sender) {
        emit ActionReceived("dca", sender, vault.priceFeed().latestPrice(), actionId);
        vault.executeDCA(stopLossThreshold, takeProfitThreshold, actionId);
    }

    /// @notice Reserve this contract currently holds at the callback proxy;
    ///         delivery is billed against it (plan R4). One-call preflight
    ///         for monitors and the demo script, so a drained reserve is
    ///         visible before it silently eats a callback.
    function proxyReserves() external view returns (uint256) {
        return ICallbackProxyReserves(address(_SERVICE_PROVIDER)).reserves(address(this));
    }

    /// @notice Outstanding delivery debt at the callback proxy; nonzero
    ///         means deliveries are throttled until the debt is settled.
    function proxyDebt() external view returns (uint256) {
        return _SERVICE_PROVIDER.debt(address(this));
    }
}
