import AppKit
import SwiftTerm

@MainActor
class ShellChannelController: NSObject, ChannelController, LocalProcessTerminalViewDelegate {
    let channelId: UUID
    let channelType: ChannelType = .shell
    var hasUnread: Bool = false
    private(set) var state: ChannelState = .disconnected
    let commandHistory = CommandHistory()
    weak var delegate: ChannelControllerDelegate?

    private let terminal: TerminalProcess
    private var restoredCloseCleanupCompletion: (@MainActor (TerminalCleanupOutcome) -> Void)?
    private let brokerSessionCoordinator: (any BrokerSessionCoordinating)?
    private(set) var brokerSessionID: BrokerSessionID?
    var pendingExitedOutputRetirement: BrokerExitedOutputRetirement? {
        terminal.pendingExitedOutputRetirement
    }
    /// Broker session this tab could not reattach because the broker no longer
    /// owns it. Retained (and persisted) while the tab is stale so the recreate
    /// guidance and the tab/session association survive relaunch/restore.
    private(set) var staleBrokerSessionID: BrokerSessionID?
    let instanceNumber: Int?
    private let explicitLabel: String?
    private(set) var customDisplayLabel: String?
    private(set) var workingDirectory: String?
    private var directoryTracker: ShellDirectoryTracker
    /// Last directory durably acknowledged by the process owner. Channel metadata
    /// and replacement launches use this value rather than speculative presentation
    /// state inferred from typed input before the shell reports OSC 7 truth.
    private(set) var persistedWorkingDirectory: String?
    private(set) var activatedAt: Date?
    private(set) var lastInteractionAt: Date = Date()
    private var lastStartFailureKind: TerminalStartFailureKind?
    private var lastSessionFailureState: PersistentChannelState?
    private(set) var brokerSessionPersistenceIsAuthoritative = false

    var persistentState: PersistentChannelState {
        if let lastSessionFailureState { return lastSessionFailureState }
        return .fromRuntimeState(state, recoveryAction: recoveryAction)
    }

    var notificationDirectoryPath: String? {
        workingDirectory
    }

    var navigationContext: ChannelNavigationContext {
        ChannelNavigationContext(
            typeLabel: channelType.sidebarPrefix,
            identityLabel: nil,
            locationPath: persistedWorkingDirectory
        )
    }

    var displayBaseLabel: String {
        if let customDisplayLabel {
            return customDisplayLabel
        }
        let base: String
        if let dir = workingDirectory {
            let directoryLabel = URL(fileURLWithPath: dir).lastPathComponent
            if let label = explicitLabel,
               !Self.isGenericShellLabel(label),
               label != directoryLabel {
                base = label
            } else {
                base = directoryLabel
            }
        } else if let label = explicitLabel, !Self.isGenericShellLabel(label) {
            base = label
        } else {
            base = "Shell"
        }
        return ChannelGitBranchLabel.decorate(base, workingDirectory: workingDirectory)
    }

    var displayLabel: String {
        let base = displayBaseLabel
        if customDisplayLabel != nil {
            return base
        }
        if let n = instanceNumber {
            return "\(base) \(n)"
        }
        return base
    }

    private static func isGenericShellLabel(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Shell") == .orderedSame
    }

    func setCustomDisplayLabel(_ label: String?) {
        customDisplayLabel = ChannelCustomDisplayLabel.normalized(label)
    }

    var contentView: NSView { terminal.terminalContentView }

    var persistedBrokerSessionID: BrokerSessionID? {
        brokerSessionID ?? staleBrokerSessionID
    }

    func applyAppearance(_ config: AppearanceConfig) {
        (terminal.terminalContentView as? HoloscapeTerminalView)?.applyAppearance(config)
    }

    func applySkinContext(_ skinContext: SkinContext?) {
        (terminal.terminalContentView as? HoloscapeTerminalView)?.skinContext = skinContext
    }

    func applyPresentation(skinContext: SkinContext?, appearance: AppearanceConfig) {
        (terminal.terminalContentView as? HoloscapeTerminalView)?.applyPresentation(
            skinContext: skinContext,
            appearance: appearance
        )
    }

    var recoveryAction: ChannelRecoveryAction? {
        PTYBrokerChannelLifecycle.resolveRecoveryAction(
            state: state,
            lastStartFailureKind: lastStartFailureKind
        )
    }

    static func brokerBacked(
        id: UUID,
        instanceNumber: Int?,
        label: String? = nil,
        workingDirectory: String? = nil,
        existingBrokerSessionID: BrokerSessionID? = nil,
        pendingExitedOutputRetirement: BrokerExitedOutputRetirement? = nil,
        restoredStaleBrokerSessionID: BrokerSessionID? = nil,
        coordinator: (any BrokerSessionCoordinating)? = nil
    ) -> ShellChannelController {
        let terminal = BrokerBackedTerminalProcess(
            channelID: id,
            channelType: .shell,
            label: label,
            environmentProfile: .shell,
            existingBrokerSessionID: existingBrokerSessionID,
            pendingExitedOutputRetirement: pendingExitedOutputRetirement,
            coordinator: coordinator ?? BrokerSessionCoordinator(runtime: BrokerSessionHostClientRuntime.currentExecutableHostRuntime())
        )
        return ShellChannelController(
            id: id,
            instanceNumber: instanceNumber,
            label: label,
            workingDirectory: workingDirectory,
            terminal: terminal,
            brokerSessionCoordinator: nil,
            restoredStaleBrokerSessionID: restoredStaleBrokerSessionID
        )
    }

    init(
        id: UUID,
        instanceNumber: Int?,
        label: String? = nil,
        workingDirectory: String? = nil,
        terminal: TerminalProcess? = nil,
        brokerSessionCoordinator: (any BrokerSessionCoordinating)? = nil,
        restoredStaleBrokerSessionID: BrokerSessionID? = nil
    ) {
        self.channelId = id
        self.instanceNumber = instanceNumber
        self.explicitLabel = label
        let directoryTracker = ShellDirectoryTracker(currentDirectory: workingDirectory)
        self.workingDirectory = directoryTracker.currentDirectory
        self.directoryTracker = directoryTracker
        self.persistedWorkingDirectory = directoryTracker.currentDirectory
        self.terminal = terminal ?? HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.brokerSessionCoordinator = brokerSessionCoordinator
        super.init()
        if let terminalView = self.terminal as? LocalProcessTerminalView {
            terminalView.processDelegate = self
        }
        self.terminal.setUserInputHandler { [weak self] data in
            self?.handleUserInput(data)
        }
        self.terminal.setHostCurrentDirectoryHandler { [weak self] directory in
            self?.handleHostCurrentDirectoryUpdate(directory)
        }
        self.terminal.setSessionFailureHandler { [weak self] failure in
            self?.handleSessionFailure(failure)
        }
        self.terminal.setStartCompletionHandler { [weak self] in
            self?.finishTerminalStart()
        }
        self.terminal.setTerminationHandler { [weak self] exitCode in
            guard let self else { return }
            self.recordBrokerExit(exitCode: exitCode)
            if self.brokerSessionCoordinator == nil {
                self.brokerSessionID = self.terminal.brokerOwnedSessionID
                self.brokerSessionPersistenceIsAuthoritative = true
            }
            self.state = .disconnected
            self.delegate?.channelStateDidChange(self, to: .disconnected)
        }
        // Output notifications handled by Claude Code hooks (idle_prompt, permission_prompt)
        // rangeChanged is too noisy for unread detection (fires on cursor blinks, redraws)

        // A tab whose broker session the broker no longer owns comes back stale
        // with the same recreate guidance it showed before the app quit. It does
        // not activate: starting a replacement here would be a silent substitute
        // for the recovery action the guidance promises.
        if let restoredStaleBrokerSessionID {
            self.staleBrokerSessionID = restoredStaleBrokerSessionID
            self.lastStartFailureKind = .brokerSessionStale
            self.state = .stale
        }
    }

    func sendInput(_ text: String) {
        guard state == .active else { return }
        recordUserInteraction()
        commandHistory.add(text)
        let bytes = Array((text.hasSuffix("\n") ? text : text + "\n").utf8)
        terminal.send(bytes)
    }

    func submitInput(_ text: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard state == .active else {
            completion(false)
            return
        }
        let bytes = Array((text.hasSuffix("\n") ? text : text + "\n").utf8)
        terminal.submit(bytes) { [weak self] succeeded in
            guard let self, succeeded else {
                completion(false)
                return
            }
            self.recordUserInteraction()
            self.commandHistory.add(text)
            completion(true)
        }
    }

    func activate() {
        state = .connecting
        delegate?.channelStateDidChange(self, to: .connecting)

        let launchDirectory = persistedWorkingDirectory
        if terminal.brokerOwnedSessionID == nil, workingDirectory != launchDirectory {
            let tracker = ShellDirectoryTracker(currentDirectory: launchDirectory)
            directoryTracker = tracker
            workingDirectory = tracker.currentDirectory
        }

        let shell = "/bin/zsh"
        let env = Self.launchEnvironment(from: ProcessInfo.processInfo.environment)
        let envPairs = env.map { "\($0.key)=\($0.value)" }

        // Wire output notifications so channelDidReceiveOutput fires when the
        // shell produces output — this drives the hasUnread / bullet indicator.
        terminal.setOutputHandler { [weak self] in
            guard let self else { return }
            self.delegate?.channelDidReceiveOutput(self)
        }

        guard recordBrokerStart(
            command: shell,
            arguments: ["-o", "nopromptsp", "--login"],
            environmentProfile: .shell,
            label: explicitLabel,
            workingDirectory: launchDirectory
        ) else {
            state = .disconnected
            delegate?.channelStateDidChange(self, to: .disconnected)
            return
        }

        terminal.startProcess(
            executable: shell,
            args: ["-o", "nopromptsp", "--login"],
            environment: envPairs,
            execName: "zsh",
            currentDirectory: launchDirectory
        )
        if terminal.completesStartAsynchronously { return }
        finishActivation()
    }

    private func finishTerminalStart() {
        if restoredCloseCleanupCompletion != nil {
            finishRestoredCloseCleanupStart()
        } else {
            finishActivation()
        }
    }

    func resumeRestoredCloseCleanup(
        completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void
    ) {
        guard terminal.brokerOwnedSessionID != nil || terminal.pendingExitedOutputRetirement != nil else {
            completion(.completed)
            return
        }
        restoredCloseCleanupCompletion = completion
        terminal.setOutputHandler(nil)
        terminal.resumeBrokerSessionForCleanup()
        if !terminal.completesStartAsynchronously {
            finishRestoredCloseCleanupStart()
        }
    }

    private func finishRestoredCloseCleanupStart() {
        guard let completion = restoredCloseCleanupCompletion else { return }
        restoredCloseCleanupCompletion = nil
        terminal.retireBrokerSessionForClose { [weak self] outcome in
            self?.recordBrokerDetach()
            completion(outcome)
        }
    }

    private func finishActivation() {
        if let sessionFailure = terminal.sessionFailure {
            handleSessionFailure(sessionFailure)
            return
        }
        if let startFailure = terminal.startFailureDescription {
            NSLog("Shell terminal start failed: \(startFailure)")
            if brokerSessionCoordinator == nil, terminal.brokerOwnedSessionID == nil {
                brokerSessionID = nil
                brokerSessionPersistenceIsAuthoritative = true
            }
            let failedState = applyBrokerFailure(kind: terminal.startFailureKind)
            state = failedState
            delegate?.channelStateDidChange(self, to: failedState)
            return
        }
        if let terminalBrokerSessionID = terminal.brokerOwnedSessionID {
            brokerSessionID = terminalBrokerSessionID
        }
        brokerSessionPersistenceIsAuthoritative = true
        lastSessionFailureState = nil
        lastStartFailureKind = nil
        staleBrokerSessionID = nil
        state = .active
        let now = Date()
        activatedAt = now
        recordUserInteraction(at: now)
        delegate?.channelStateDidChange(self, to: .active)
    }

    static func launchEnvironment(from parentEnvironment: [String: String]) -> [String: String] {
        var environment = parentEnvironment
        // Status ownership belongs only to an agent process launched by its tab.
        // Never let a shell inherit the token of the process that launched Holoscape.
        environment["HOLOSCAPE_AGENT_STATUS_OWNER_TOKEN"] = nil
        // GUI-launched apps can inherit no terminal identity or a non-interactive
        // value. Keep direct shells aligned with broker-owned shell sessions.
        environment["TERM"] = "xterm-256color"
        if !TerminalEnvironment.isUTF8Locale(environment["LANG"]) {
            environment["LANG"] = "en_US.UTF-8"
        }
        // Apple_Terminal for OSC 7 directory notifications from zsh.
        environment["TERM_PROGRAM"] = "Apple_Terminal"
        return environment
    }

    func deactivate() {
        deactivate { _ in }
    }

    func deactivate(completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void) {
        terminal.setOutputHandler(nil)
        terminal.detachBrokerSession(completion: completion)
        recordBrokerDetach()
        state = .disconnected
        delegate?.channelStateDidChange(self, to: .disconnected)
    }

    func deactivateForClose(completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void) {
        terminal.retireBrokerSessionForClose { [weak self] outcome in
            self?.terminal.setOutputHandler(nil)
            self?.recordBrokerDetach()
            completion(outcome)
        }
        state = .disconnected
        delegate?.channelStateDidChange(self, to: .disconnected)
    }

    func deactivateForAppTermination(
        completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void
    ) {
        terminal.detachBrokerSessionPreservingOutput { [weak self] outcome in
            guard outcome == .completed, let self else {
                completion(outcome)
                return
            }
            BrokerSessionCleanup.detachForAppTermination(
                self.brokerSessionID,
                using: self.brokerSessionCoordinator,
                logPrefix: "Shell",
                completion: completion
            )
        }
        state = .disconnected
        delegate?.channelStateDidChange(self, to: .disconnected)
    }

    func retry() {
        activate()
    }

    func lastLines(_ count: Int) -> [String] {
        terminal.lastLines(count)
    }

    // MARK: - LocalProcessTerminalViewDelegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor [weak self] in
            self?.terminal.resizeToCurrentGrid()
        }
    }

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.recordBrokerExit(exitCode: exitCode)
            self.state = .disconnected
            self.delegate?.channelStateDidChange(self, to: .disconnected)
        }
    }

    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        // Could update tab label with terminal title
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        Task { @MainActor [weak self] in
            self?.handleHostCurrentDirectoryUpdate(directory)
        }
    }

    private func handleHostCurrentDirectoryUpdate(_ directory: String?) {
        guard let nextDirectory = directoryTracker.applyHostDirectoryUpdate(directory) else { return }
        updateWorkingDirectory(nextDirectory, persistConfirmedDirectory: true)
    }

    private func handleUserInput(_ data: ArraySlice<UInt8>) {
        recordUserInteraction()
        guard let nextDirectory = directoryTracker.consume(data: data) else { return }
        updateWorkingDirectory(nextDirectory, persistConfirmedDirectory: false)
    }

    func recordUserInteraction(at date: Date = Date()) {
        lastInteractionAt = date
    }

    private func channelState(for startFailureKind: TerminalStartFailureKind?) -> ChannelState {
        PTYBrokerChannelLifecycle.channelState(for: startFailureKind)
    }

    private func applyBrokerFailure(kind: TerminalStartFailureKind?) -> ChannelState {
        PTYBrokerChannelLifecycle.applyFailure(
            kind: kind,
            terminal: terminal,
            brokerSessionID: &brokerSessionID,
            staleBrokerSessionID: &staleBrokerSessionID,
            lastStartFailureKind: &lastStartFailureKind
        )
    }

    private func handleSessionFailure(_ failure: TerminalSessionFailure) {
        lastSessionFailureState = failure.kind == .failed
            ? brokerFailureState(reason: failure.description)
            : nil
        if terminal.brokerOwnedSessionID == nil {
            brokerSessionID = nil
            brokerSessionPersistenceIsAuthoritative = true
        }
        let downgradedState = applyBrokerFailure(kind: failure.kind)
        guard state != downgradedState else { return }
        state = downgradedState
        delegate?.channelStateDidChange(self, to: downgradedState)
    }

    private func updateWorkingDirectory(
        _ nextDirectory: String,
        persistConfirmedDirectory: Bool
    ) {
        let presentationChanged = nextDirectory != workingDirectory
        if presentationChanged {
            workingDirectory = nextDirectory
        }

        var durableDirectoryChanged = false
        if persistConfirmedDirectory, nextDirectory != persistedWorkingDirectory {
            do {
                try terminal.updateWorkingDirectory(nextDirectory)
                persistedWorkingDirectory = nextDirectory
                durableDirectoryChanged = true
            } catch {
                // Keep durable launch/config truth unchanged so a failed broker
                // write cannot be presented as persisted. Repeated host truth retries.
                NSLog("Shell broker working-directory update failed: \(error)")
            }
        }

        if presentationChanged || durableDirectoryChanged {
            delegate?.channelStateDidChange(self, to: state)
        }
    }

    private func recordBrokerStart(
        command: String,
        arguments: [String],
        environmentProfile: BrokerEnvironmentProfile,
        label: String?,
        workingDirectory: String?
    ) -> Bool {
        PTYBrokerChannelLifecycle.startSession(
            coordinator: brokerSessionCoordinator,
            channelId: channelId,
            channelType: channelType,
            command: command,
            arguments: arguments,
            environmentProfile: environmentProfile,
            label: label,
            workingDirectory: workingDirectory,
            initialSize: terminal.currentGridSize,
            logPrefix: "Shell",
            brokerSessionID: &brokerSessionID
        )
    }

    private func recordBrokerDetach() {
        _ = BrokerSessionCleanup.detach(
            brokerSessionID,
            using: brokerSessionCoordinator,
            logPrefix: "Shell"
        )
    }

    private func recordBrokerExit(exitCode: Int32?) {
        PTYBrokerChannelLifecycle.recordExit(
            coordinator: brokerSessionCoordinator,
            brokerSessionID: brokerSessionID,
            exitCode: exitCode,
            recoveryAction: recoveryAction,
            logPrefix: "Shell",
            lastSessionFailureState: &lastSessionFailureState
        )
    }

    private func brokerFailureState(reason: String) -> PersistentChannelState {
        PTYBrokerChannelLifecycle.failureState(reason: reason, recoveryAction: recoveryAction)
    }
}
