import AppKit

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, AppearanceSettingsDelegate {
    private var windowController: MainWindowController?
    /// Test seam for termination admission; production ownership remains private.
    var windowControllerRef: MainWindowController? {
        get { windowController }
        set { windowController = newValue }
    }
    private let configService = ConfigService()
    private let crashScanner = CrashReportScanner()
    private let bugReportService = BugReportService()
    private var notificationService: NotificationService?
    var channelManagerRef: ChannelManager?
    /// Test seam for credential-unavailable restore paths.
    var agentAPIAuthTypeResolver: () throws -> AgentAuthType = {
        try AgentAPIKeyResolver().authType()
    }
    private var settingsWindowController: AppearanceSettingsWindowController?
    private var setupDiagnosticsWindowController: SetupDiagnosticsWindowController?
    private var scrollbackStorageWindowController: ScrollbackMaintenanceWindowController?
    var apiServer: HoloscapeAPIServer?
    /// Owns launch-recovery orchestration. Test seam: replace it with a
    /// coordinator over a completed state to exercise post-launch behavior.
    lazy var launchRecovery = LaunchRecoveryCoordinator(
        state: LaunchRecoveryState(phase: .awaitingInventory),
        host: self
    )
    /// Owns the bounded save/detach/final-save transaction for AppKit quit.
    lazy var terminationCoordinator = TerminationCoordinator(host: self)
    private var previousLaunchTimestamp: Date?
    /// Test seam and hard upper bound for app-owned teardown authority. A timed
    /// out quit is denied while the live app retains the original cleanup.
    var terminationTeardownTimeout: TimeInterval {
        get { terminationCoordinator.timeout }
        set { terminationCoordinator.timeout = newValue }
    }
    private var pendingExternalURLs: [URL] = []
    private var launchRecoveryMenuItemStates: [(item: NSMenuItem, wasEnabled: Bool)] = []
    var launchRecoveryInventoryFailurePrompt: () -> LaunchRecoveryInventoryFailureResolution = {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Terminal Session Recovery Is Unavailable"
        alert.informativeText = "Holoscape could not verify which terminal sessions survived. Your saved tabs have not been changed. Retry recovery or quit Holoscape and try again."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .retry : .quit
    }
    var launchRecoveryQuitHandler: () -> Void = {
        NSApp.terminate(nil)
    }

    private var isUITesting: Bool {
        CommandLine.arguments.contains("--ui-testing")
    }

    var ephemeralBrokerLifecycleOverride: Bool?
    var ephemeralBrokerShutdownOperation: @Sendable (String) throws -> Void = { socketPath in
        try BrokerSessionHostClientRuntime.shutDownSocketHostIfPresent(socketPath: socketPath)
    }

    private var usesEphemeralBrokerLifecycle: Bool {
        ephemeralBrokerLifecycleOverride
            ?? CommandLine.arguments.contains("--ephemeral-broker")
    }

    private var ephemeralBrokerShutdownInProgress = false
    private var ephemeralBrokerShutdownComplete = false
    private var ephemeralBrokerShutdownCompletions: [(@MainActor (Bool) -> Void)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure app activates as a foreground GUI application
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Build menu bar
        setupMenuBar()

        // Load config and apply appearance
        let config = configService.load()

        // Create channel manager and window
        let channelManager = ChannelManager(
            configService: configService,
            launchRecoveryState: launchRecovery.state
        )
        self.channelManagerRef = channelManager
        windowController = MainWindowController(channelManager: channelManager, configService: configService)

        if !isUITesting {
            // Set up session profile manager
            let discoveryService = ProjectDiscoveryService(configService: configService)
            let profileManager = SessionProfileManager(configService: configService, discoveryService: discoveryService)
            windowController?.setProfileManager(profileManager)

            // Set up notifications without triggering a macOS TCC prompt on
            // first launch. Authorization is requested lazily when the first
            // eligible background notification would actually be delivered.
            notificationService = NotificationService.makeForApplication(configService: configService)
            if let notificationService {
                notificationService.channelSwitchDelegate = windowController
                windowController?.setNotificationService(notificationService)
            }
        }


        // MainWindowController.init already loaded any persisted skin and applied
        // window surfaces; sync non-chrome configured background + window alpha.
        if let window = windowController?.window,
           let launchAppearance = windowController?.resolvedAppearanceForLaunch {
            Self.applyWindowChromeAppearance(launchAppearance, to: window)
        }

        previousLaunchTimestamp = config.lastLaunchTimestamp
        launchRecovery.begin(
            restoringSavedChannels: !isUITesting || CommandLine.arguments.contains("--restore-channels")
        )

        windowController?.refreshAllTabs()

        // Show window — maximize during UI testing to ensure all sidebar entries are visible
        if isUITesting, let window = windowController?.window, let screen = NSScreen.main {
            window.setFrame(screen.visibleFrame, display: true)
        }
    }

    /// Keep launch-time restoration authoritative by disabling every mutating
    /// menu command until saved tabs and surviving broker sessions are restored.
    /// Quit stays available and already skips destructive saves while recovery
    /// is incomplete. Original enabled states are restored exactly.
    func setLaunchRecoveryInteractionEnabled(_ enabled: Bool, menu: NSMenu? = NSApp.mainMenu) {
        if enabled {
            for state in launchRecoveryMenuItemStates {
                state.item.isEnabled = state.wasEnabled
            }
            launchRecoveryMenuItemStates.removeAll()
            return
        }

        guard launchRecoveryMenuItemStates.isEmpty, let menu else { return }
        func disableMutatingItems(in current: NSMenu) {
            for item in current.items {
                if let submenu = item.submenu {
                    disableMutatingItems(in: submenu)
                }
                guard Self.shouldDisableDuringLaunchRecovery(item) else { continue }
                launchRecoveryMenuItemStates.append((item, item.isEnabled))
                item.isEnabled = false
            }
        }
        disableMutatingItems(in: menu)
    }

    static func shouldDisableDuringLaunchRecovery(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        return NSStringFromSelector(action) != "terminate:"
    }

    private func runPostRecoveryLaunchMaintenance(previousLaunchTimestamp: Date?) {
        guard !isUITesting else { return }
        Task { [bugReportService] in
            let summary = await bugReportService.retryPendingReports()
            if summary.discoveredCount > 0 || !summary.failures.isEmpty {
                NSLog("%@", summary.logMessage)
            }
        }
        checkForCrashes(lastLaunch: previousLaunchTimestamp)

        // Reload after channel restoration so recording launch metadata can
        // never overwrite the newly authoritative tab/session snapshot.
        var config = configService.load()
        config.lastLaunchTimestamp = Date()
        configService.save(config)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launchRecovery.state.isCompleted else {
            pendingExternalURLs.append(contentsOf: urls)
            NSLog("Queued \(urls.count) external URL(s) until launch recovery completes")
            return
        }
        for url in urls {
            handleURL(url)
        }
    }

    private func handleURL(_ url: URL) {
        guard !terminationCoordinator.blocksExternalChannelCreation else {
            NSLog("Ignored external URL while application termination is pending")
            return
        }
        guard url.scheme == "holoscape" else { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let params = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )

        switch url.host {
        case "new-channel":
            let typeStr = params["type"] ?? "shell"
            let dir = params["dir"]
            let label = params["label"]
            let cmd = params["cmd"]
            windowController?.openChannel(type: typeStr, directory: dir, label: label, command: cmd)
        default:
            NSLog("Holoscape URL: unknown host '\(url.host ?? "")'")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        launchRecovery.abandonIfIncomplete()
        apiServer?.stop()
        let shouldSave = !isUITesting || CommandLine.arguments.contains("--restore-channels")
            || usesEphemeralBrokerLifecycle
        if shouldSave && launchRecovery.state.isCompleted {
            if !terminationCoordinator.hasStarted {
                _ = terminationCoordinator.finalizeAtApplicationWillTerminate()
            }
        } else if shouldSave {
            NSLog("Skipping channel save during incomplete launch recovery")
        }
        if let result = windowController?.historyBuffer.flush(),
           case let .failure(error) = result {
            NSLog("HistoryBuffer final flush failed during app termination: %@", error.localizedDescription)
        }
        windowController?.historyBuffer.stopPeriodicFlush()
        _ = windowController?.saveWindowFrame()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let launchRecoveryCompleted = launchRecovery.state.isCompleted
        launchRecovery.abandonIfIncomplete()
        if usesEphemeralBrokerLifecycle, !launchRecoveryCompleted {
            beginEphemeralBrokerShutdown { [weak sender] shouldTerminate in
                sender?.reply(toApplicationShouldTerminate: shouldTerminate)
            }
            return .terminateLater
        }
        let shouldSave = !isUITesting || CommandLine.arguments.contains("--restore-channels")
        let shouldCoordinateTermination = shouldSave || usesEphemeralBrokerLifecycle
        let hasChannelManager = windowController?.channelManager != nil || channelManagerRef != nil
        let canCoordinateTermination = launchRecovery.state.isCompleted || usesEphemeralBrokerLifecycle
        guard shouldCoordinateTermination, canCoordinateTermination, hasChannelManager else {
            if usesEphemeralBrokerLifecycle {
                beginEphemeralBrokerShutdown { [weak sender] shouldTerminate in
                    sender?.reply(toApplicationShouldTerminate: shouldTerminate)
                }
                return .terminateLater
            }
            return .terminateNow
        }
        if terminationCoordinator.isComplete {
            if usesEphemeralBrokerLifecycle, !ephemeralBrokerShutdownComplete {
                beginEphemeralBrokerShutdown { [weak sender] shouldTerminate in
                    sender?.reply(toApplicationShouldTerminate: shouldTerminate)
                }
                return .terminateLater
            }
            return .terminateNow
        }
        beginTerminationTeardown { [weak self, weak sender] shouldTerminate in
            guard shouldTerminate else {
                sender?.reply(toApplicationShouldTerminate: false)
                return
            }
            guard self?.usesEphemeralBrokerLifecycle == true else {
                sender?.reply(toApplicationShouldTerminate: true)
                return
            }
            self?.beginEphemeralBrokerShutdown { shouldTerminate in
                sender?.reply(toApplicationShouldTerminate: shouldTerminate)
            }
        }
        return .terminateLater
    }

    private func beginEphemeralBrokerShutdown(
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        if ephemeralBrokerShutdownComplete {
            completion(true)
            return
        }
        ephemeralBrokerShutdownCompletions.append(completion)
        guard !ephemeralBrokerShutdownInProgress else { return }
        ephemeralBrokerShutdownInProgress = true
        apiServer?.stop()

        let environment = ProcessInfo.processInfo.environment
        let socketPath = LazyBrokerSessionHostUnixSocketTransport.defaultSocketPath(
            environment: environment
        )
        let shutdownOperation = ephemeralBrokerShutdownOperation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let failure: Error?
            do {
                try shutdownOperation(socketPath)
                failure = nil
            } catch {
                failure = error
            }
            DispatchQueue.main.async {
                guard let self else {
                    completion(false)
                    return
                }
                self.ephemeralBrokerShutdownInProgress = false
                let completions = self.ephemeralBrokerShutdownCompletions
                self.ephemeralBrokerShutdownCompletions.removeAll()
                if let failure {
                    NSLog(
                        "Isolated broker shutdown failed; keeping Holoscape open: %@",
                        failure.localizedDescription
                    )
                    completions.forEach { $0(false) }
                    return
                }
                self.ephemeralBrokerShutdownComplete = true
                completions.forEach { $0(true) }
            }
        }
    }

    /// Compatibility seam for AppDelegate integration tests. Transaction state
    /// and completion authority live in `TerminationCoordinator`.
    func beginTerminationTeardown(
        reply: @escaping @MainActor (Bool) -> Void
    ) {
        terminationCoordinator.begin(reply: reply)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func appearanceSettingsDidChange(_ settings: AppearanceConfig) {
        windowController?.recordAppearanceChange(settings)
        applyAppearance(settings)
    }

    func appearanceSettingsDidSelectSkin(_ name: String) {
        // Route the v2 chrome reload through MainWindowController, which
        // owns the SkinEngine instance, the active SkinFontBundle, and
        // the chrome view references `applySkin` re-injects into.
        windowController?.reloadSkin(named: name)
    }

    func appearanceSettingsDidRequestScrollbackStorage() {
        let controller = scrollbackStorageWindowController ?? ScrollbackMaintenanceWindowController()
        scrollbackStorageWindowController = controller
        controller.refreshListing()
        controller.showWindow(nil)
        controller.window?.center()
    }

    @objc func openSettings() {
        let config = configService.load()
        let controller = AppearanceSettingsWindowController(
            config: config.appearance,
            configService: configService,
            densityModeManager: windowController?.densityModeManager,
            skinEngine: windowController?.skinEngine
        )
        controller.settingsDelegate = self
        controller.showWindow(nil)
        controller.window?.center()
        settingsWindowController = controller  // retain
    }

    @objc func showBugReportDialog() {
        windowController?.showBugReportDialog()
    }

    @objc func showSetupDiagnostics() {
        let controller = SetupDiagnosticsWindowController(
            diagnosticsService: SetupDiagnosticsService(configService: configService)
        )
        controller.showWindow(nil)
        controller.window?.center()
        setupDiagnosticsWindowController = controller
    }

    // MARK: - Private

    private func startAPIServerIfNeeded(channelManager: ChannelManager) {
        guard apiServer == nil, let wc = windowController else { return }
        var apiPort: UInt16 = 7865
        if let idx = CommandLine.arguments.firstIndex(of: "--api-port"),
           idx + 1 < CommandLine.arguments.count,
           let p = UInt16(CommandLine.arguments[idx + 1]) {
            apiPort = p
        }
        apiServer = HoloscapeAPIServer(channelManager: channelManager, windowController: wc, port: apiPort)
        apiServer?.start()
        wc.apiServer = apiServer
    }

    private func stopAPIServerForTermination() {
        apiServer?.stop()
    }

    private func showMainWindow() {
        guard let window = windowController?.window else { return }
        if isUITesting, let screen = NSScreen.main { window.setFrame(screen.visibleFrame, display: true) }
        window.makeKeyAndOrderFront(nil)
    }

    private func drainPendingExternalURLs() {
        let urls = pendingExternalURLs
        pendingExternalURLs.removeAll()
        for url in urls { handleURL(url) }
    }

    private func ensureInitialChannelIfNeeded() {
        guard let channelManager = channelManagerRef else { return }
        if channelManager.count == 0 {
            let existingBrokerSession = channelManager.firstUnmatchedBrokerBackedShellSessionToRestore()
            let defaultDir = DefaultWorkingDirectory.preferredURL
            let channel = channelManager.createChannel(
                type: .shell,
                role: existingBrokerSession?.label,
                workingDirectory: existingBrokerSession?.workingDirectory.map(URL.init(fileURLWithPath:)) ?? defaultDir
            ) { id, _, _, instanceNum, workDir in
                ShellChannelController.brokerBacked(
                    id: id,
                    instanceNumber: instanceNum,
                    label: existingBrokerSession?.label,
                    workingDirectory: workDir?.path,
                    existingBrokerSessionID: existingBrokerSession?.id
                )
            }
            channel.delegate = windowController
            windowController?.configureChannelPresentation(channel)
            channel.activate()
            windowController?.switchToChannel(channel.channelId)
        } else if let first = channelManager.allChannels().first {
            windowController?.switchToChannel(first.channelId)
        }
    }

    /// Restore the saved tab list, then surface broker sessions that survived a
    /// hard crash without a saved tab entry.
    ///
    /// Split out of `applicationDidFinishLaunching` so relaunch/restore behavior
    /// (including which tabs are allowed to activate) is directly testable.
    func restoreSavedChannelsAndRecoveredBrokerSessions() {
        guard let channelManager = channelManagerRef else { return }
        channelManager.restoreState { [weak self] metadata in
            self?.restoreChannel(from: metadata)
        }
        restoreUnmatchedBrokerBackedSessionsAsTabs()
    }

    /// Restore one saved tab: construct its controller, wire the delegate, and
    /// activate it.
    ///
    /// Two restore paths deliberately skip activation:
    /// - `agentAPI` waits for a valid key before starting a process.
    /// - a tab restored into an already-stale broker state has no live broker
    ///   session to attach; activating it would spawn a replacement the user did
    ///   not ask for and would discard the stale recovery guidance. It waits for
    ///   an explicit recovery action (`ChannelManager.recoverChannel`).
    @discardableResult
    func restoreChannel(from metadata: ChannelMetadata) -> (any ChannelController)? {
        guard let controller = createChannelFromMetadata(metadata) else { return nil }
        controller.delegate = windowController
        windowController?.configureChannelPresentation(controller)
        // The same activation ordering comment from applicationDidFinishLaunching
        // applies here: delegate first, then activate, so state-change callbacks
        // are not dropped on restore.
        if Self.shouldAutoActivateRestoredChannel(
            metadata,
            hasResolvedBrokerSession: metadata.staleBrokerSessionID != nil && controller.state != .stale
        ), controller.state != .stale {
            controller.activate()
        }
        // Runtime activation establishes the truthful process lifecycle first.
        // The controller restores only source-aware attention that still has a
        // live saved process owner. Legacy metadata without a process generation
        // starts a replacement and must not transfer the old process's attention.
        if let persistentState = metadata.persistentState,
           let savedBrokerSessionID = metadata.brokerSessionID,
           let agentController = controller as? AgentChannelController {
            agentController.restorePersistentAttentionState(
                persistentState,
                afterReattaching: savedBrokerSessionID
            )
        }
        return controller
    }

    static func shouldAutoActivateRestoredChannel(
        _ metadata: ChannelMetadata,
        hasResolvedBrokerSession: Bool = false
    ) -> Bool {
        // ChannelManager owns cleanup-only restoration after registering the
        // hidden tombstone, so synchronous cleanup cannot escape persistence.
        if metadata.closeTombstone == true {
            return false
        }
        // Retirement-only authority performs broker cleanup, not an agent
        // launch, and must run even when an API credential is unavailable.
        if metadata.pendingExitedOutputRetirement != nil {
            return true
        }
        guard metadata.type != .agentAPI else { return false }
        // A live registry record matched by channel ownership is newer truth than
        // stale metadata left behind before the replacement identity was saved.
        guard metadata.staleBrokerSessionID == nil || hasResolvedBrokerSession else {
            return false
        }

        switch metadata.type {
        case .shell, .agentDirect:
            guard metadata.brokerSessionID == nil else { return true }
            guard let workingDirectory = metadata.workingDirectory else { return true }
            return !isNetworkVolumePath(workingDirectory)
        case .agentAPI:
            return false
        case .ssh, .mcp, .groupChat, .bridge:
            return true
        }
    }

    private static func isNetworkVolumePath(_ path: String) -> Bool {
        let plainPath: String
        if let url = URL(string: path), url.scheme == "file" {
            plainPath = url.path
        } else {
            plainPath = (path as NSString).expandingTildeInPath
        }
        return plainPath == "/Volumes" || plainPath.hasPrefix("/Volumes/")
    }

    @discardableResult
    func restoreUnmatchedBrokerBackedSessionsAsTabs() -> Int {
        // A hard crash can leave the broker registry with live sessions that
        // never made it into the saved tab list. Surface those survivors as
        // durable tabs instead of forcing the user to rediscover or leak the
        // broker-owned process.
        guard let channelManager = channelManagerRef else { return 0 }
        return channelManager.restoreUnmatchedBrokerBackedSessions { [weak self] metadata in
            guard let self, let controller = self.createChannelFromMetadata(metadata) else { return nil }
            controller.delegate = self.windowController
            self.windowController?.configureChannelPresentation(controller)
            controller.activate()
            return controller
        }
    }

    func createChannelFromMetadata(_ metadata: ChannelMetadata) -> (any ChannelController)? {
        // NOTE: This method only CONSTRUCTS controllers. Activation is the
        // caller's responsibility — the restore callback in
        // `applicationDidFinishLaunching` calls `activate()` after setting
        // `controller.delegate`, so delegate state-change callbacks aren't
        // dropped. See the comment on that callback for details.
        switch metadata.type {
        case .shell:
            let brokerSession = channelManagerRef?.brokerBackedShellSessionToRestore(
                for: metadata.id,
                brokerSessionID: metadata.brokerSessionID
            )
            let restoredShell = Self.restoredShellLaunchParameters(from: metadata)
            let brokerIdentity = brokerRestoreIdentity(metadata: metadata, resolvedSession: brokerSession)
            let controller = ShellChannelController.brokerBacked(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: restoredShell.label,
                workingDirectory: brokerSession?.workingDirectory ?? restoredShell.workingDirectory,
                existingBrokerSessionID: brokerIdentity.existing,
                pendingExitedOutputRetirement: metadata.pendingExitedOutputRetirement,
                restoredStaleBrokerSessionID: brokerIdentity.stale,
                coordinator: channelManagerRef?.brokerBackedTerminalCoordinator
            )
            return controller
        case .agentDirect:
            let brokerSession = channelManagerRef?.brokerBackedAgentSessionToRestore(
                for: metadata.id,
                channelType: .agentDirect,
                brokerSessionID: metadata.brokerSessionID
            )
            let brokerIdentity = brokerRestoreIdentity(metadata: metadata, resolvedSession: brokerSession)
            let controller = Self.restoredAgentController(
                from: metadata,
                authType: .oauth,
                existingBrokerSessionID: brokerIdentity.existing,
                pendingExitedOutputRetirement: metadata.pendingExitedOutputRetirement,
                restoredStaleBrokerSessionID: brokerIdentity.stale,
                coordinator: channelManagerRef?.brokerBackedTerminalCoordinator,
                bridgeDeliveryEligible: brokerSession.map {
                    SessionProfile.isBridgeEligibleAgentLaunch(command: $0.command, arguments: $0.arguments)
                }
            )
            return controller
        case .agentAPI:
            let brokerSession = channelManagerRef?.brokerBackedAgentSessionToRestore(
                for: metadata.id,
                channelType: .agentAPI,
                brokerSessionID: metadata.brokerSessionID
            )
            let brokerIdentity = brokerRestoreIdentity(metadata: metadata, resolvedSession: brokerSession)
            let authType: AgentAuthType
            if metadata.closeTombstone == true || metadata.pendingExitedOutputRetirement != nil {
                authType = .deferredAPIKey
            } else {
                do {
                    authType = try agentAPIAuthTypeResolver()
                } catch {
                    NSLog("Skipping restored agent API channel because no Keychain API key is available: \(error)")
                    return nil
                }
            }
            let controller = Self.restoredAgentController(
                from: metadata,
                authType: authType,
                existingBrokerSessionID: brokerIdentity.existing,
                pendingExitedOutputRetirement: metadata.pendingExitedOutputRetirement,
                restoredStaleBrokerSessionID: brokerIdentity.stale,
                coordinator: channelManagerRef?.brokerBackedTerminalCoordinator,
                bridgeDeliveryEligible: brokerSession.map {
                    SessionProfile.isBridgeEligibleAgentLaunch(command: $0.command, arguments: $0.arguments)
                },
                apiAuthTypeResolver: agentAPIAuthTypeResolver
            )
            // agentAPI intentionally does not auto-activate — the restore
            // callback in applicationDidFinishLaunching checks for this case.
            return controller
        case .groupChat:
            guard let credentials = GroupChatEnvironmentConfig.loadValidatedCredentials() else { return nil }
            return Self.restoredGroupChatController(
                from: metadata,
                apiURL: credentials.apiURL,
                apiKey: credentials.apiKey
            )
        case .ssh:
            guard let host = metadata.host, let user = metadata.user, let cmd = metadata.command else { return nil }
            let profile = SessionProfile(
                label: metadata.role,
                connection: .ssh,
                command: cmd,
                directory: metadata.workingDirectory ?? "",
                host: host,
                user: user
            )
            let controller = SSHChannelController(
                id: metadata.id,
                profile: profile,
                instanceNumber: metadata.instanceNumber,
                brokerSessionCoordinator: channelManagerRef?.brokerSessionCoordinator,
                restoredBrokerSessionID: metadata.closeTombstone == true ? metadata.brokerSessionID : nil
            )
            return controller
        case .mcp:
            guard let endpoint = ExternalServiceURLValidator.url(from: metadata.endpoint) else { return nil }
            let controller = MCPChannelController(id: metadata.id, endpoint: endpoint, label: metadata.role, instanceNumber: metadata.instanceNumber)
            return controller
        case .bridge:
            guard let cm = channelManagerRef else { return nil }
            let controller = BridgeChannelController(id: metadata.id, channelManager: cm, instanceNumber: metadata.instanceNumber)
            return controller
        }
    }

    static func restoredAgentController(
        from metadata: ChannelMetadata,
        authType: AgentAuthType,
        existingBrokerSessionID: BrokerSessionID?,
        pendingExitedOutputRetirement: BrokerExitedOutputRetirement? = nil,
        restoredStaleBrokerSessionID: BrokerSessionID?,
        coordinator: (any BrokerSessionCoordinating)?,
        bridgeDeliveryEligible: Bool? = nil,
        apiAuthTypeResolver: @escaping () throws -> AgentAuthType = {
            try AgentAPIKeyResolver().authType()
        }
    ) -> AgentChannelController {
        AgentChannelController.brokerBacked(
            id: metadata.id,
            authType: authType,
            workingDirectory: metadata.workingDirectory.map { URL(fileURLWithPath: $0) },
            userLabel: metadata.role,
            instanceNumber: metadata.instanceNumber,
            useRawLabel: metadata.useRawLabel ?? true,
            command: metadata.command ?? "claude",
            bridgeDeliveryEligible: bridgeDeliveryEligible,
            existingBrokerSessionID: existingBrokerSessionID,
            pendingExitedOutputRetirement: pendingExitedOutputRetirement,
            restoredStaleBrokerSessionID: restoredStaleBrokerSessionID,
            coordinator: coordinator,
            apiAuthTypeResolver: apiAuthTypeResolver
        )
    }

    /// Preserve the saved process generation across restore. A readable registry
    /// that no longer contains the saved session is definitive stale truth; a
    /// registry read failure keeps the live handle so activation retries and
    /// fails loudly rather than silently spawning a replacement.
    private func brokerRestoreIdentity(
        metadata: ChannelMetadata,
        resolvedSession: BrokerSessionRecord?
    ) -> (existing: BrokerSessionID?, stale: BrokerSessionID?) {
        if let pending = metadata.pendingExitedOutputRetirement {
            return (pending.sessionID, nil)
        }
        if let resolvedSession {
            // A reattachable live record, including a replacement found by the
            // saved channel ID, supersedes stale identity from an older process
            // generation. Never initialize a controller with both identities.
            return (resolvedSession.id, nil)
        }
        if let stale = metadata.staleBrokerSessionID {
            return (nil, stale)
        }
        guard let saved = metadata.brokerSessionID else {
            return (nil, nil)
        }
        if channelManagerRef?.brokerRegistryReadFailure != nil {
            return (saved, nil)
        }
        return (nil, saved)
    }

    static func restoredGroupChatController(
        from metadata: ChannelMetadata,
        apiURL: URL,
        apiKey: String
    ) -> GroupChatChannelController {
        GroupChatChannelController(
            id: metadata.id,
            apiURL: apiURL.absoluteString,
            apiKey: apiKey,
            label: metadata.role,
            instanceNumber: metadata.instanceNumber,
            apiKeyEnv: metadata.apiKeyEnv
        )
    }

    static func restoredShellLaunchParameters(from metadata: ChannelMetadata) -> (label: String?, workingDirectory: String) {
        let defaultPath = DefaultWorkingDirectory.preferredPath
        var rawDir = metadata.workingDirectory ?? defaultPath

        // OSC 7 saves file:// URLs — strip to plain path before comparing.
        if let url = URL(string: rawDir), url.scheme == "file" {
            rawDir = url.path
        }

        let role = metadata.role.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGenericShellRole = role.isEmpty || role == "Shell"
        let wasLegacyRootShell = rawDir == "/" && (isGenericShellRole || role == "/")

        if wasLegacyRootShell {
            return (label: nil, workingDirectory: defaultPath)
        }

        if isGenericShellRole {
            return (label: nil, workingDirectory: rawDir)
        }

        return (label: metadata.role, workingDirectory: rawDir)
    }

    private func applyAppearance(_ appearance: AppearanceConfig) {
        windowController?.applyAppearance(appearance)
        guard let window = windowController?.window else { return }
        Self.applyWindowChromeAppearance(appearance, to: window)
    }

    /// Synchronizes configured window background (for standard non-chrome windows)
    /// and window opacity onto `window` without altering `ShapedBorderlessWindow`'s `.clear` backing.
    static func applyWindowChromeAppearance(_ appearance: AppearanceConfig, to window: NSWindow) {
        // ShapedBorderlessWindow is the chrome-mode window type.
        // Its backgroundColor must stay .clear so NSNextStepFrame's
        // backing layer stays transparent — see applyWindowSurfaces
        // in MainWindowController for the full explanation.
        if !(window is ShapedBorderlessWindow) {
            let trimmed = appearance.backgroundColor.trimmingCharacters(in: .whitespacesAndNewlines)
            if let color = NSColor(hex: trimmed) {
                window.backgroundColor = color
            }
        }
        window.alphaValue = CGFloat(appearance.transparency)
    }

    static func crashContextLines(
        persistedHistory: HistorySnapshot?,
        historyRecoveryFailure: HistorySnapshotLoadFailure?,
        activeChannelCount: Int
    ) -> [String] {
        var contextLines = ["A crash was detected from a previous session."]
        if historyRecoveryFailure != nil {
            contextLines.append("Historical command and error context is unavailable.")
        } else if let persistedHistory {
            let commandCount = persistedHistory.recentCommands.count
            let errorCount = persistedHistory.recentErrors.count
            if commandCount > 0 { contextLines.append("Last \(commandCount) commands captured.") }
            if errorCount > 0 { contextLines.append("\(errorCount) errors logged before crash.") }
        }
        if activeChannelCount > 0 {
            contextLines.append("\(activeChannelCount) channels were active.")
        }
        contextLines.append("\nSubmit a crash report?")
        return contextLines
    }

    nonisolated static func scanCrashReports(
        lastLaunch: Date?,
        using scan: (Date) -> CrashReportScanResult
    ) -> CrashReportScanResult? {
        guard let lastLaunch else { return nil }
        return scan(lastLaunch)
    }

    nonisolated static func reportCrashScanFailures(
        _ failures: [CrashReportScanFailure],
        logger: (String) -> Void = { NSLog("%@", $0) }
    ) {
        for failure in failures {
            logger(
                "Crash report scan \(failure.operation.rawValue) failed for "
                    + "\(failure.path): \(failure.message)"
            )
        }
    }

    private func checkForCrashes(lastLaunch: Date?) {
        guard let result = Self.scanCrashReports(lastLaunch: lastLaunch, using: { date in
            crashScanner.scanForCrashes(since: date)
        }) else { return }
        Self.reportCrashScanFailures(result.failures)
        guard let crash = result.logs.first else { return }

        // Load persisted state for context. Missing history is expected; an
        // unreadable/corrupt snapshot remains visible while report submission
        // continues without that optional context.
        let config = configService.load()
        let persistedHistory: HistorySnapshot?
        let historyRecoveryFailure: HistorySnapshotLoadFailure?
        switch HistoryBuffer.loadPersistedSnapshot() {
        case .success(let snapshot):
            persistedHistory = snapshot
            historyRecoveryFailure = nil
        case .failure(let failure):
            persistedHistory = nil
            historyRecoveryFailure = failure
            NSLog("Crash history recovery failed: %@", failure.localizedDescription)
        }

        let alert = NSAlert()
        alert.messageText = "Holoscape Crashed"

        let contextLines = Self.crashContextLines(
            persistedHistory: persistedHistory,
            historyRecoveryFailure: historyRecoveryFailure,
            activeChannelCount: config.channels.count
        )
        alert.informativeText = contextLines.joined(separator: " ")

        alert.addButton(withTitle: "Submit Report")
        alert.addButton(withTitle: "Dismiss")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            let report = CrashReport(
                crashTrace: String(crash.content.prefix(10000)),
                lastChannelState: config.channels.isEmpty ? nil : config.channels,
                timestamp: crash.creationDate,
                macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                appVersion: appVersion(),
                hardwareModel: Self.hardwareModel(),
                historySnapshot: persistedHistory
            )
            let service = self.bugReportService
            Task {
                do {
                    let response = try await service.submitCrashReport(report)
                    if !response.success {
                        do {
                            try service.savePendingCrashReport(report)
                        } catch {
                            print("[BugReportService] Failed to save rejected crash report: \(error.localizedDescription)")
                        }
                    }
                } catch let submissionError {
                    do {
                        try service.savePendingCrashReport(report)
                    } catch {
                        print(
                            "[BugReportService] Crash report submission failed (\(submissionError.localizedDescription)) "
                                + "and local persistence failed: \(error.localizedDescription)"
                        )
                    }
                }
            }
        }
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Holoscape")
        appMenu.addItem(withTitle: "About Holoscape", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        let diagnosticsItem = NSMenuItem(title: "Setup Diagnostics…", action: #selector(showSetupDiagnostics), keyEquivalent: "")
        diagnosticsItem.target = self
        appMenu.addItem(diagnosticsItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Holoscape", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (for standard text editing)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // View menu — items are populated by MainWindowController in
        // setupKeyboardShortcuts so menu targets resolve to `self` on the
        // controller rather than depending on the responder chain.
        let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let viewMenu = NSMenu(title: "View")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window menu — standard macOS window management
        let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        // Help menu
        let helpMenuItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        let helpMenu = NSMenu(title: "Help")
        let reportBugItem = NSMenuItem(title: "Report Bug", action: #selector(showBugReportDialog), keyEquivalent: "b")
        reportBugItem.keyEquivalentModifierMask = [.command, .shift]
        reportBugItem.target = self
        helpMenu.addItem(reportBugItem)
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Launch recovery host

extension AppDelegate: LaunchRecoveryHost {
    func launchRecoverySetInteractionEnabled(_ enabled: Bool) {
        setLaunchRecoveryInteractionEnabled(enabled)
        windowController?.setChannelMutationEnabled(enabled)
    }

    func launchRecoveryPrepareBrokerInventory() async -> Bool {
        await channelManagerRef?.prepareBrokerRecovery() != false
    }

    func launchRecoveryRestoreChannels() {
        restoreSavedChannelsAndRecoveredBrokerSessions()
    }

    func launchRecoveryEnsureInitialChannel() {
        ensureInitialChannelIfNeeded()
        windowController?.restoreSplitLayout()
    }

    func launchRecoveryDidComplete() {
        windowController?.refreshAllTabs()
        runPostRecoveryLaunchMaintenance(previousLaunchTimestamp: previousLaunchTimestamp)
        if let channelManager = channelManagerRef {
            startAPIServerIfNeeded(channelManager: channelManager)
        }
        showMainWindow()
        drainPendingExternalURLs()
    }

    func launchRecoveryResolveInventoryFailure() async -> LaunchRecoveryInventoryFailureResolution {
        launchRecoveryInventoryFailurePrompt()
    }

    func launchRecoveryQuit() {
        launchRecoveryQuitHandler()
    }
}

// MARK: - Termination coordinator host

extension AppDelegate: TerminationCoordinatorHost {
    func terminationSetInteractionEnabled(_ enabled: Bool) {
        if enabled {
            apiServer?.start()
        } else {
            stopAPIServerForTermination()
        }
        setLaunchRecoveryInteractionEnabled(enabled)
        windowController?.setChannelMutationEnabled(enabled)
    }

    func terminationSaveChannelState() -> Bool {
        if let windowController {
            return windowController.saveChannelState()
        }
        return channelManagerRef?.saveState() ?? false
    }

    func terminationDetachChannels(
        completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void
    ) {
        guard let channelManager = windowController?.channelManager ?? channelManagerRef else {
            completion(.completed)
            return
        }
        channelManager.detachAllChannelsForAppTermination(completion: completion)
    }
}

// MARK: - System Info Helpers

extension AppDelegate {
    func appVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let bytes = model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    func hardwareModel() -> String {
        Self.hardwareModel()
    }
}
