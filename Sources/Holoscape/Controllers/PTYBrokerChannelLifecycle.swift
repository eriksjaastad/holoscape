import Foundation

/// Shared broker session recovery, start, and exit helpers used by both
/// `ShellChannelController` and `AgentChannelController`.
@MainActor
enum PTYBrokerChannelLifecycle {
    static func resolveRecoveryAction(
        state: ChannelState,
        lastStartFailureKind: TerminalStartFailureKind?
    ) -> ChannelRecoveryAction? {
        guard state == .disconnected || state == .stale else { return nil }
        switch lastStartFailureKind {
        case .brokerHostUnavailable:
            return .retryBrokerHost
        case .brokerSessionStale:
            return .recreateBrokerSession
        case .failed, .none:
            return state == .disconnected ? .reconnect : nil
        }
    }

    static func channelState(for startFailureKind: TerminalStartFailureKind?) -> ChannelState {
        switch startFailureKind {
        case .brokerHostUnavailable, .brokerSessionStale:
            return .stale
        case .failed, .none:
            return .disconnected
        }
    }

    static func applyFailure(
        kind: TerminalStartFailureKind?,
        terminal: TerminalProcess,
        brokerSessionID: inout BrokerSessionID?,
        staleBrokerSessionID: inout BrokerSessionID?,
        lastStartFailureKind: inout TerminalStartFailureKind?,
        onStaleSession: () -> Void = {}
    ) -> ChannelState {
        lastStartFailureKind = kind
        switch kind {
        case .brokerHostUnavailable:
            if let terminalBrokerSessionID = terminal.brokerOwnedSessionID {
                brokerSessionID = terminalBrokerSessionID
            }
            staleBrokerSessionID = nil
        case .brokerSessionStale:
            brokerSessionID = nil
            staleBrokerSessionID = terminal.staleBrokerSessionID
            onStaleSession()
        case .failed, .none:
            if let terminalBrokerSessionID = terminal.brokerOwnedSessionID {
                brokerSessionID = terminalBrokerSessionID
            }
        }
        return channelState(for: kind)
    }

    static func startSession(
        coordinator: (any BrokerSessionCoordinating)?,
        channelId: UUID,
        channelType: ChannelType,
        command: String,
        arguments: [String],
        environmentProfile: BrokerEnvironmentProfile,
        label: String?,
        workingDirectory: String?,
        initialSize: TerminalGridSize,
        logPrefix: String,
        brokerSessionID: inout BrokerSessionID?
    ) -> Bool {
        guard let coordinator else { return true }
        let request = BrokerSessionLaunchRequest(
            command: command,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environmentProfile: environmentProfile,
            initialSize: initialSize
        )
        do {
            brokerSessionID = try coordinator.start(
                request,
                channelType: channelType,
                label: label,
                attachedChannelID: channelId
            ).id
            return true
        } catch {
            NSLog("\(logPrefix) broker session start failed: \(error)")
            return false
        }
    }

    static func recordExit(
        coordinator: (any BrokerSessionCoordinating)?,
        brokerSessionID: BrokerSessionID?,
        exitCode: Int32?,
        recoveryAction: ChannelRecoveryAction?,
        logPrefix: String,
        lastSessionFailureState: inout PersistentChannelState?
    ) {
        guard let coordinator, let brokerSessionID else { return }
        do {
            if let exitCode {
                _ = try coordinator.exit(brokerSessionID, exitCode: exitCode)
            } else {
                _ = try coordinator.markErrored(brokerSessionID)
            }
        } catch {
            NSLog("\(logPrefix) broker session exit failed: \(error)")
            lastSessionFailureState = failureState(
                reason: String(describing: error),
                recoveryAction: recoveryAction
            )
        }
    }

    static func failureState(
        reason: String,
        recoveryAction: ChannelRecoveryAction?
    ) -> PersistentChannelState {
        PersistentChannelState(
            kind: .error,
            source: .brokerRegistry,
            reason: reason,
            recoveryAction: recoveryAction
        )
    }
}
