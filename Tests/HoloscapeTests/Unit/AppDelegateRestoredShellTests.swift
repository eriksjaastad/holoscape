import AppKit
import XCTest
@testable import Holoscape

@MainActor
final class AppDelegateRestoredShellTests: XCTestCase {
    func testLaunchRecoveryInventoryFailureUsesInjectedResolutionPrompt() async {
        let appDelegate = AppDelegate()
        var promptCallCount = 0
        appDelegate.launchRecoveryInventoryFailurePrompt = {
            promptCallCount += 1
            return .retry
        }

        let resolution = await appDelegate.launchRecoveryResolveInventoryFailure()

        XCTAssertEqual(resolution, .retry)
        XCTAssertEqual(promptCallCount, 1)
    }

    func testLaunchRecoveryQuitUsesInjectedTerminationHandler() {
        let appDelegate = AppDelegate()
        var didRequestQuit = false
        appDelegate.launchRecoveryQuitHandler = { didRequestQuit = true }

        appDelegate.launchRecoveryQuit()

        XCTAssertTrue(didRequestQuit)
    }

    func testMainWindowPersistsGeometryOnMoveAndApplicationQuit() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: manager, configService: configService)
        let expected = NSRect(x: 180, y: 220, width: 900, height: 650)
        controller.window.setFrame(expected, display: false)
        controller.windowDidMove(
            Notification(name: NSWindow.didMoveNotification, object: controller.window)
        )

        XCTAssertNotEqual(
            configService.load().windowFrame,
            PersistedWindowFrame(rect: expected),
            "A live drag must not synchronously write durable geometry"
        )
        controller.flushWindowFrameSaveForTesting()
        XCTAssertEqual(configService.load().windowFrame, PersistedWindowFrame(rect: expected))

        let movedAgain = NSRect(x: 240, y: 180, width: 1100, height: 720)
        controller.window.setFrame(movedAgain, display: false)
        let appDelegate = AppDelegate()
        appDelegate.windowControllerRef = controller
        appDelegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )

        XCTAssertEqual(configService.load().windowFrame, PersistedWindowFrame(rect: movedAgain))
    }

    func testMainWindowPersistsResizeGeometryWithTheSameDebounce() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryResizeTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: manager, configService: configService)
        let resized = NSRect(x: 180, y: 220, width: 1200, height: 780)
        controller.window.setFrame(resized, display: false)
        controller.windowDidResize(
            Notification(name: NSWindow.didResizeNotification, object: controller.window)
        )

        XCTAssertNotEqual(
            configService.load().windowFrame,
            PersistedWindowFrame(rect: resized),
            "A live resize must use the same deferred geometry save as a move"
        )
        controller.flushWindowFrameSaveForTesting()
        XCTAssertEqual(configService.load().windowFrame, PersistedWindowFrame(rect: resized))
    }

    func testDeferredGeometrySaveKeepsMovedFrameAcrossWindowReconstruction() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryReconstructionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: manager, configService: configService)
        let moved = NSRect(x: 260, y: 190, width: 1040, height: 740)
        controller.window.setFrame(moved, display: false)
        controller.windowDidMove(
            Notification(name: NSWindow.didMoveNotification, object: controller.window)
        )

        let oldWindow = controller.window
        let contentView = try XCTUnwrap(oldWindow.contentView)
        controller.beginWindowReconstruction()
        let reconstruction = ShapedWindowController(
            environment: ["HOLOSCAPE_AMPLIFY_SHAPED_WINDOWS": "1"]
        ).reconstructWindow(
            currentWindow: oldWindow,
            contentView: contentView,
            targetShape: nil
        )
        controller.window = reconstruction.newWindow
        controller.window.delegate = controller
        controller.window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)
        controller.endWindowReconstruction()

        controller.flushWindowFrameSaveForTesting()

        XCTAssertEqual(
            configService.load().windowFrame,
            PersistedWindowFrame(rect: moved),
            "The debounced save must persist the frame captured before reconstruction"
        )
    }

    func testTerminationPreservesLastNormalGeometryWhileWindowIsFullScreen() throws {
        let normalFrame = NSRect(x: 180, y: 220, width: 900, height: 650)
        let persisted = MainWindowController.windowFrameForPersistence(
            isFullScreen: true,
            currentFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            lastNormalFrame: normalFrame,
            fallback: nil
        )

        XCTAssertEqual(persisted, normalFrame)
    }

    func testTerminationPreservesNormalGeometryAfterFullScreenWindowReconstruction() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryFullScreenReconstructionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: manager, configService: configService)
        let normal = NSRect(x: 180, y: 220, width: 900, height: 650)
        controller.window.setFrame(normal, display: false)
        controller.windowWillEnterFullScreen(
            Notification(name: NSWindow.willEnterFullScreenNotification, object: controller.window)
        )

        let oldWindow = controller.window
        let contentView = try XCTUnwrap(oldWindow.contentView)
        controller.beginWindowReconstruction()
        let replacement = ShapedWindowController(
            environment: ["HOLOSCAPE_AMPLIFY_SHAPED_WINDOWS": "1"]
        ).reconstructWindow(
            currentWindow: oldWindow,
            contentView: contentView,
            targetShape: ResolvedWindowShape(kind: .polygons([
                Polygon(points: [
                    Point(x: 0, y: 0),
                    Point(x: 100, y: 0),
                    Point(x: 50, y: 100),
                ]),
            ]))
        )
        controller.window = replacement.newWindow
        controller.window.delegate = controller
        controller.window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)
        controller.endWindowReconstruction()

        let appDelegate = AppDelegate()
        appDelegate.windowControllerRef = controller
        appDelegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )

        XCTAssertEqual(
            configService.load().windowFrame,
            PersistedWindowFrame(rect: normal),
            "Termination must use explicit full-screen state after reconstruction drops the style bit"
        )
    }

    func testNormalMoveAfterFullScreenWindowReconstructionResumesGeometryPersistence() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryPostFullScreenReconstructionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: manager, configService: configService)
        controller.window.setFrame(NSRect(x: 180, y: 220, width: 900, height: 650), display: false)
        controller.windowWillEnterFullScreen(
            Notification(name: NSWindow.willEnterFullScreenNotification, object: controller.window)
        )

        let oldWindow = controller.window
        let contentView = try XCTUnwrap(oldWindow.contentView)
        controller.beginWindowReconstruction()
        let replacement = ShapedWindowController(
            environment: ["HOLOSCAPE_AMPLIFY_SHAPED_WINDOWS": "1"]
        ).reconstructWindow(
            currentWindow: oldWindow,
            contentView: contentView,
            targetShape: nil
        )
        controller.window = replacement.newWindow
        controller.window.delegate = controller
        controller.endWindowReconstruction()
        controller.finishWindowReconstructionForTesting()

        let moved = NSRect(x: 320, y: 210, width: 960, height: 700)
        controller.window.setFrame(moved, display: false)
        controller.windowDidMove(
            Notification(name: NSWindow.didMoveNotification, object: controller.window)
        )
        controller.flushWindowFrameSaveForTesting()

        XCTAssertEqual(
            configService.load().windowFrame,
            PersistedWindowFrame(rect: moved),
            "A normal move after reconstruction must clear stale full-screen state"
        )
    }

    func testMainWindowRestoresPersistedGeometryOnLaunch() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowGeometryRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }

        let configService = ConfigService(configDir: configDirectory)
        var config = configService.load()
        config.windowFrame = PersistedWindowFrame(x: 180, y: 140, width: 900, height: 650)
        XCTAssertTrue(configService.save(config))

        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let manager = ChannelManager(configService: configService)
        let controller = MainWindowController(
            channelManager: manager,
            configService: configService,
            restoreVisibleFrame: visibleFrame
        )

        XCTAssertEqual(controller.window.frame, config.windowFrame?.cgRect)
    }

    func testCrashContextReportsUnavailablePersistedHistory() {
        let failure = HistorySnapshotLoadFailure(
            operation: .decode,
            path: "/tmp/history-buffer.json",
            message: "invalid JSON"
        )

        let lines = AppDelegate.crashContextLines(
            persistedHistory: nil,
            historyRecoveryFailure: failure,
            activeChannelCount: 0
        )

        XCTAssertTrue(lines.contains("Historical command and error context is unavailable."))
        XCTAssertTrue(lines.contains("\nSubmit a crash report?"))
    }

    func testCrashContextPreservesRecoveredCountsAndActiveChannels() {
        let history = HistorySnapshot(
            recentCommands: [CommandEntry(command: "pwd", channelName: "Shell", timestamp: Date())],
            recentChannelSwitches: [],
            recentSettingsChanges: [],
            recentErrors: [ErrorEntry(message: "failed", context: nil, timestamp: Date())],
            capturedAt: Date()
        )

        let lines = AppDelegate.crashContextLines(
            persistedHistory: history,
            historyRecoveryFailure: nil,
            activeChannelCount: 2
        )

        XCTAssertTrue(lines.contains("Last 1 commands captured."))
        XCTAssertTrue(lines.contains("1 errors logged before crash."))
        XCTAssertTrue(lines.contains("2 channels were active."))
        XCTAssertFalse(lines.contains("Historical command and error context is unavailable."))
    }

    private final class RecordingAPIServer: HoloscapeAPIServer {
        var startCallCount = 0
        var stopCallCount = 0

        override func start() { startCallCount += 1 }
        override func stop() { stopCallCount += 1 }
    }

    func testStoppedAPIServerRejectsAlreadyAdmittedMutation() async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPIAdmissionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let windowController = MainWindowController(
            channelManager: manager,
            configService: ConfigService(configDir: tempDirectory)
        )
        let apiServer = HoloscapeAPIServer(
            channelManager: manager,
            windowController: windowController,
            port: 0
        )
        apiServer.start()
        let listResponse = await apiServer.route(HTTPRequest(
            method: "GET",
            path: "/channels",
            queryParams: [:],
            body: nil
        ))
        XCTAssertEqual(listResponse.status, 200)

        apiServer.stop()
        let createResponse = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: ["type": "shell"])
        ))

        XCTAssertEqual(createResponse.status, 503)
        XCTAssertEqual(createResponse.statusText, "Service Unavailable")
        XCTAssertEqual(manager.count, 0, "A request accepted before stop must not mutate the teardown snapshot")
    }

    func testCreateChannelAPIRejectsMutationWhileLifecycleDisablesChannelChanges() async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPIMutationGateTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let windowController = MainWindowController(
            channelManager: manager,
            configService: ConfigService(configDir: tempDirectory)
        )
        let apiServer = HoloscapeAPIServer(
            channelManager: manager,
            windowController: windowController,
            port: 0
        )
        apiServer.start()
        defer { apiServer.stop() }
        windowController.setChannelMutationEnabled(false)

        let response = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: ["type": "shell"])
        ))

        XCTAssertEqual(response.status, 503)
        XCTAssertEqual(response.statusText, "Service Unavailable")
        XCTAssertEqual(manager.count, 0)
    }

    func testCreateChannelAPIAcceptsSupportedChannelType() async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPISupportedTypeTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.nextStartRecord = BrokerSessionRecord(
            id: BrokerSessionID(rawValue: "api-created-shell"),
            channelType: .shell,
            label: "Shell",
            command: "/bin/zsh",
            arguments: [],
            workingDirectory: tempDirectory.path,
            environmentProfile: .shell,
            lifecycle: .running,
            exitCode: nil,
            createdAt: Date(timeIntervalSince1970: 10),
            updatedAt: Date(timeIntervalSince1970: 10),
            lastAttachedChannelID: nil
        )
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let windowController = MainWindowController(
            channelManager: manager,
            configService: ConfigService(configDir: tempDirectory)
        )
        let apiServer = HoloscapeAPIServer(
            channelManager: manager,
            windowController: windowController,
            port: 0
        )
        apiServer.start()
        defer { apiServer.stop() }

        let response = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: [
                "type": "shell",
                "dir": tempDirectory.path
            ])
        ))

        XCTAssertEqual(response.status, 201)
        XCTAssertEqual(response.statusText, "Created")
        XCTAssertEqual(manager.count, 1)
        XCTAssertEqual(coordinator.startCallCount, 1)

        let defaultedResponse = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: [
                "dir": tempDirectory.path
            ])
        ))

        XCTAssertEqual(defaultedResponse.status, 201)
        XCTAssertEqual(defaultedResponse.statusText, "Created")
        XCTAssertEqual(manager.count, 2)
        XCTAssertEqual(coordinator.startCallCount, 2)
    }

    func testCreateChannelAPIRejectsInvalidArguments() async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPIInvalidArgumentsTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let windowController = MainWindowController(
            channelManager: manager,
            configService: ConfigService(configDir: tempDirectory)
        )
        let apiServer = HoloscapeAPIServer(
            channelManager: manager,
            windowController: windowController,
            port: 0
        )
        apiServer.start()
        defer { apiServer.stop() }

        let response = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: ["type": "unsupported"])
        ))

        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(response.statusText, "Bad Request")
        XCTAssertEqual(manager.count, 0)

        let malformedResponse = await apiServer.route(HTTPRequest(
            method: "POST",
            path: "/channels",
            queryParams: [:],
            body: try JSONSerialization.data(withJSONObject: ["type": 42])
        ))

        XCTAssertEqual(malformedResponse.status, 400)
        XCTAssertEqual(malformedResponse.statusText, "Bad Request")
        XCTAssertEqual(manager.count, 0)

        for field in ["dir", "label", "cmd"] {
            let response = await apiServer.route(HTTPRequest(
                method: "POST",
                path: "/channels",
                queryParams: [:],
                body: try JSONSerialization.data(withJSONObject: [
                    "type": "shell",
                    field: 42,
                ])
            ))

            XCTAssertEqual(response.status, 400, "Expected malformed \(field) to be rejected")
            XCTAssertEqual(response.statusText, "Bad Request")
            XCTAssertEqual(manager.count, 0)
        }
    }

    func testTerminationDeadlineKeepsAPIServerStoppedUntilDetachAuthorityCompletes() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPIRestartTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let channel = manager.createChannel(
            type: .shell,
            role: "Deferred",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        } as! MockChannelController
        channel.defersDeactivationCompletion = true
        let windowController = MainWindowController(
            channelManager: manager,
            configService: ConfigService(configDir: tempDirectory)
        )
        let apiServer = RecordingAPIServer(
            channelManager: manager,
            windowController: windowController,
            port: 0
        )
        apiServer.setNotificationMuted(true, for: channel.channelId)
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        appDelegate.windowControllerRef = windowController
        appDelegate.launchRecovery = LaunchRecoveryCoordinator(
            state: LaunchRecoveryState(phase: .completed),
            host: appDelegate
        )
        appDelegate.apiServer = apiServer
        appDelegate.terminationTeardownTimeout = 0.01

        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        let timeoutDeadline = Date().addingTimeInterval(1)
        while appDelegate.terminationCoordinator.isInProgress, Date() < timeoutDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTAssertFalse(appDelegate.terminationCoordinator.isInProgress)
        XCTAssertTrue(appDelegate.terminationCoordinator.hasStarted)
        XCTAssertFalse(windowController.channelMutationEnabled)
        XCTAssertEqual(apiServer.stopCallCount, 1)
        XCTAssertEqual(apiServer.startCallCount, 0)
        XCTAssertTrue(apiServer.isNotificationMuted(for: channel.channelId))
        XCTAssertTrue(appDelegate.apiServer === apiServer)

        channel.finishDeactivation()

        XCTAssertFalse(appDelegate.terminationCoordinator.hasStarted)
        XCTAssertEqual(apiServer.startCallCount, 1)
        XCTAssertTrue(apiServer.isNotificationMuted(for: channel.channelId))
        XCTAssertTrue(appDelegate.apiServer === apiServer)
        XCTAssertTrue(windowController.channelMutationEnabled)
    }

    func testTerminationTeardownDeadlineDeniesQuitInsteadOfWaitingForever() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateTerminationDeadlineTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let channel = manager.createChannel(
            type: .shell,
            role: "Deferred",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        } as! MockChannelController
        channel.defersDeactivationCompletion = true
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        appDelegate.terminationTeardownTimeout = 0.01
        var replies: [Bool] = []

        appDelegate.beginTerminationTeardown { replies.append($0) }
        let deadline = Date().addingTimeInterval(1)
        while replies.isEmpty, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(replies, [false])
        XCTAssertEqual(channel.deactivateCallCount, 1)
    }

    func testSecondQuitJoinsActiveTerminationTransactionWithoutStartingAnotherDetach() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateTerminationJoinTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let channel = manager.createChannel(
            type: .shell,
            role: "Deferred",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        } as! MockChannelController
        channel.defersDeactivationCompletion = true
        let windowController = MainWindowController(channelManager: manager, configService: configService)
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        appDelegate.windowControllerRef = windowController
        appDelegate.launchRecovery = LaunchRecoveryCoordinator(
            state: LaunchRecoveryState(phase: .completed),
            host: appDelegate
        )

        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        XCTAssertEqual(channel.deactivateCallCount, 1)

        channel.finishDeactivation()
        XCTAssertTrue(appDelegate.terminationCoordinator.isComplete)
    }

    func testTerminationTeardownDeniesQuitWhenFinalSnapshotCannotBePersisted() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateTerminationSaveFailureTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let channel = manager.createChannel(
            type: .shell,
            role: "Deferred",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        } as! MockChannelController
        channel.defersDeactivationCompletion = true
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        var replies: [Bool] = []

        appDelegate.beginTerminationTeardown { replies.append($0) }
        XCTAssertTrue(replies.isEmpty)

        try FileManager.default.removeItem(at: tempDirectory)
        try "blocking file".write(to: tempDirectory, atomically: true, encoding: .utf8)
        channel.finishDeactivation()

        XCTAssertEqual(replies, [false])

        try FileManager.default.removeItem(at: tempDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        channel.defersDeactivationCompletion = false
        appDelegate.beginTerminationTeardown { replies.append($0) }

        XCTAssertEqual(replies, [false, true])
    }

    func testApplicationWillTerminateUsesSynchronousCoordinatorFallbackWithoutClaimingDetach() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateWillTerminateFallbackTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let channel = manager.createChannel(type: .shell, role: "Fallback", workingDirectory: nil) { id, type, label, number, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: number)
        } as! MockChannelController
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        appDelegate.launchRecovery = LaunchRecoveryCoordinator(
            state: LaunchRecoveryState(phase: .completed),
            host: appDelegate
        )

        appDelegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        XCTAssertEqual(channel.deactivateCallCount, 0)
        XCTAssertTrue(configService.load().channels.contains(where: { $0.id == channel.channelId }))
    }

    func testTerminationTeardownDoesNotDetachWhenInitialSnapshotCannotBePersisted() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateInitialSaveFailureTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "blocking file".write(to: tempDirectory, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let channel = manager.createChannel(
            type: .shell,
            role: "Unsaved",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        } as! MockChannelController
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        var replies: [Bool] = []

        appDelegate.beginTerminationTeardown { replies.append($0) }

        XCTAssertEqual(replies, [false])
        XCTAssertEqual(channel.deactivateCallCount, 0)
    }

    func testRecoveredBrokerSessionSaveKeepsSavedChannelThatCouldNotBeConstructed() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegatePartialRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let configService = ConfigService(configDir: tempDirectory)
        let skipped = ChannelMetadata(
            id: UUID(),
            type: .agentAPI,
            role: "API Agent",
            workingDirectory: "/tmp/partial-restore-api",
            command: "claude"
        )
        let saved = ChannelMetadata(id: UUID(), type: .mcp, role: "Saved MCP", endpoint: "http://127.0.0.1:9/mcp")
        var config = configService.load()
        config.channels = [skipped, saved]
        XCTAssertTrue(configService.save(config))

        let broker = RecordingBrokerSessionCoordinator()
        broker.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "partial-restore-survivor"),
                channelType: .shell,
                label: "Survivor",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/partial-restore-survivor",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: broker,
            launchRecoveryState: LaunchRecoveryState(phase: .restoring)
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        // A missing Keychain credential is temporary: the API agent cannot be
        // constructed now but must still be restorable on a later launch.
        appDelegate.agentAPIAuthTypeResolver = {
            throw AgentAPIKeyResolver.ResolveError.missingKey(service: "test", account: "missing")
        }

        appDelegate.restoreSavedChannelsAndRecoveredBrokerSessions()

        XCTAssertEqual(manager.allChannels().count, 2, "The saved MCP tab and the recovered shell are registered")
        let persisted = configService.load().channels
        XCTAssertEqual(persisted.first, skipped, "The skipped saved entry keeps its metadata and position")
        XCTAssertEqual(persisted.dropFirst().first?.id, saved.id)
        XCTAssertEqual(persisted.count, 3)
        XCTAssertEqual(persisted.last?.brokerSessionID, BrokerSessionID(rawValue: "partial-restore-survivor"))
    }

    func testQuitDuringLaunchRecoveryDisablesMutationsAndAbandonsRecovery() async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateLaunchRecoveryQuitTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let configService = ConfigService(configDir: tempDirectory)
        let seed = ChannelManager(configService: configService)
        _ = seed.createChannel(type: .shell, role: "Saved", workingDirectory: nil) { id, type, label, number, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: number)
        }
        XCTAssertTrue(seed.saveState())

        // An unreadable broker inventory parks recovery in its retry wait.
        let broker = RecordingBrokerSessionCoordinator()
        broker.reattachableSessionsError = RecordingError.registryUnreadable
        let appDelegate = AppDelegate()
        let recovery = LaunchRecoveryCoordinator(
            state: LaunchRecoveryState(phase: .awaitingInventory),
            host: appDelegate,
            inventoryRetryDelay: .seconds(60)
        )
        appDelegate.launchRecovery = recovery
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: broker,
            launchRecoveryState: recovery.state
        )
        let windowController = MainWindowController(channelManager: manager, configService: configService)
        appDelegate.channelManagerRef = manager
        appDelegate.windowControllerRef = windowController

        recovery.begin(restoringSavedChannels: true)
        let parkedDeadline = Date().addingTimeInterval(2)
        while manager.brokerRegistryReadFailure == nil, Date() < parkedDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotNil(manager.brokerRegistryReadFailure)

        XCTAssertFalse(windowController.channelMutationEnabled)
        XCTAssertEqual(windowController.openChannel(type: "shell", directory: nil, label: nil), .mutationsDisabled)
        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateNow)

        XCTAssertEqual(recovery.state.phase, .abandoned)
        var recoveryEnded = false
        let recoveryTask = recovery.recoveryTask
        Task { await recoveryTask?.value; recoveryEnded = true }
        let endedDeadline = Date().addingTimeInterval(2)
        while !recoveryEnded, Date() < endedDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(recoveryEnded, "Quit must end the pending recovery instead of leaving it to finish later")
        XCTAssertEqual(manager.count, 0)
        XCTAssertEqual(configService.load().channels.map(\.role), ["Saved"])
    }

    func testEphemeralQuitDuringLaunchRecoverySkipsPersistenceAndShutsDownBroker() {
        let appDelegate = AppDelegate()
        appDelegate.ephemeralBrokerLifecycleOverride = true
        let shutdown = expectation(description: "ephemeral broker shutdown")
        appDelegate.ephemeralBrokerShutdownOperation = { _ in shutdown.fulfill() }
        let recovery = LaunchRecoveryCoordinator(
            state: LaunchRecoveryState(phase: .awaitingInventory),
            host: appDelegate
        )
        appDelegate.launchRecovery = recovery

        XCTAssertEqual(appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        wait(for: [shutdown], timeout: 1)
        XCTAssertEqual(recovery.state.phase, .abandoned)
        XCTAssertFalse(appDelegate.terminationCoordinator.hasStarted)
    }

    func testLaunchRecoveryDisablesMutatingMenusButKeepsQuitAvailable() {
        let mainMenu = NSMenu(title: "Main")
        let appItem = NSMenuItem(title: "Holoscape", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "Holoscape")
        let settings = NSMenuItem(
            title: "Settings",
            action: #selector(AppDelegate.openSettings),
            keyEquivalent: ","
        )
        let quit = NSMenuItem(
            title: "Quit",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.target = NSApplication.shared
        appMenu.addItem(settings)
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        let newShell = NSMenuItem(
            title: "New Shell Channel",
            action: #selector(MainWindowController.createShellChannel),
            keyEquivalent: "n"
        )
        fileMenu.addItem(newShell)
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)
        quit.isEnabled = true

        let appDelegate = AppDelegate()
        appDelegate.setLaunchRecoveryInteractionEnabled(false, menu: mainMenu)

        XCTAssertFalse(settings.isEnabled)
        XCTAssertFalse(newShell.isEnabled)
        XCTAssertFalse(AppDelegate.shouldDisableDuringLaunchRecovery(quit))
        XCTAssertTrue(AppDelegate.shouldDisableDuringLaunchRecovery(newShell))

        appDelegate.setLaunchRecoveryInteractionEnabled(true, menu: mainMenu)

        XCTAssertTrue(settings.isEnabled)
        XCTAssertTrue(newShell.isEnabled)
    }

    private enum RecordingError: Error {
        case unexpectedStart
        case missingSession
        case registryUnreadable
    }

    private final class RecordingBrokerSessionCoordinator: BrokerSessionCoordinating {
        var requiresOffMainBrokerWork = false
        var reattachableSessionRecords: [BrokerSessionRecord] = []
        var nextStartRecord: BrokerSessionRecord?
        var reattachError: Error?
        var reattachableSessionsError: Error?
        var startCallCount = 0
        var reattachCalls: [(id: BrokerSessionID, attachedChannelID: UUID)] = []
        var readScrollbackTailCalls: [(id: BrokerSessionID, maxBytes: Int)] = []
        var retiredSessionIDs: [BrokerSessionID] = []
        var retirementHandler: (() -> Void)?
        private var shouldBlockRetirement = false
        private let retirementRelease = DispatchSemaphore(value: 0)

        func blockRetirement() {
            requiresOffMainBrokerWork = true
            shouldBlockRetirement = true
        }

        func finishRetirement() {
            retirementRelease.signal()
        }

        func start(
            _ request: BrokerSessionLaunchRequest,
            channelType: ChannelType,
            label: String?,
            attachedChannelID: UUID?
        ) throws -> BrokerSessionRecord {
            startCallCount += 1
            if let nextStartRecord {
                return nextStartRecord
            }
            throw RecordingError.unexpectedStart
        }

        func detach(_ id: BrokerSessionID) throws -> BrokerSessionRecord { throw RecordingError.missingSession }
        func retireUntrackedSession(_ id: BrokerSessionID) throws {}
        func retireCompletedSession(_ id: BrokerSessionID) throws {
            retiredSessionIDs.append(id)
            retirementHandler?()
            if shouldBlockRetirement {
                _ = retirementRelease.wait(timeout: .now() + 2)
            }
        }

        func reattach(_ id: BrokerSessionID, attachedChannelID: UUID) throws -> BrokerSessionRecord {
            reattachCalls.append((id: id, attachedChannelID: attachedChannelID))
            if let reattachError {
                throw reattachError
            }
            guard let record = reattachableSessionRecords.first(where: { $0.id == id }) else {
                throw RecordingError.missingSession
            }
            return BrokerSessionRecord(
                id: record.id,
                channelType: record.channelType,
                label: record.label,
                command: record.command,
                arguments: record.arguments,
                workingDirectory: record.workingDirectory,
                environmentProfile: record.environmentProfile,
                lifecycle: .running,
                exitCode: nil,
                createdAt: record.createdAt,
                updatedAt: Date(timeIntervalSince1970: 12),
                lastAttachedChannelID: attachedChannelID
            )
        }

        func reattachableSessions() throws -> [BrokerSessionRecord] {
            if let reattachableSessionsError { throw reattachableSessionsError }
            return reattachableSessionRecords
        }
        func exit(_ id: BrokerSessionID, exitCode: Int32) throws -> BrokerSessionRecord { throw RecordingError.missingSession }
        func markErrored(_ id: BrokerSessionID) throws -> BrokerSessionRecord { throw RecordingError.missingSession }
        func updateWorkingDirectory(_ id: BrokerSessionID, to directory: String) throws -> BrokerSessionRecord { throw RecordingError.missingSession }
        func sendInput(_ id: BrokerSessionID, bytes: [UInt8]) throws {}
        func readAvailableOutput(_ id: BrokerSessionID) throws -> Data { Data() }
        func readScrollbackTail(_ id: BrokerSessionID, maxBytes: Int) throws -> Data {
            readScrollbackTailCalls.append((id: id, maxBytes: maxBytes))
            return Data("restored-agent-scrollback".utf8)
        }
        func resize(_ id: BrokerSessionID, size: TerminalGridSize) throws {}
        func isRunning(_ id: BrokerSessionID) throws -> Bool { true }
        func terminationStatus(_ id: BrokerSessionID) throws -> Int32? { nil }
        func reconcileRuntimeStatus(_ id: BrokerSessionID) throws -> BrokerSessionRecord {
            guard let record = reattachableSessionRecords.first(where: { $0.id == id }) else {
                throw RecordingError.missingSession
            }
            return record
        }
    }

    func testRestoredAgentUsesChannelManagerBrokerCoordinatorForExistingSession() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008168")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-agent-broker-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/app-restored-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRestoredAgentTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/app-restored-agent",
            command: "codex",
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.createChannelFromMetadata(metadata) as? AgentChannelController)
        controller.activate()

        XCTAssertEqual(controller.brokerSessionID, brokerSessionID)
        XCTAssertEqual(coordinator.startCallCount, 0, "Restoring a saved broker-backed agent must reattach the existing session instead of spawning a replacement")
        XCTAssertEqual(coordinator.reattachCalls.map(\.id), [brokerSessionID])
        XCTAssertEqual(coordinator.reattachCalls.map(\.attachedChannelID), [channelID])
        XCTAssertEqual(coordinator.readScrollbackTailCalls.map(\.id), [brokerSessionID])
        XCTAssertEqual(
            coordinator.readScrollbackTailCalls.map(\.maxBytes),
            [ScrollbackPersistencePolicy.maxReplayBytesOnReattach],
            "Restored broker-backed agent tabs must replay the documented daily-driver scrollback tail, not the old audit-only 64 KiB cap"
        )
        XCTAssertEqual(controller.state, .active)
        XCTAssertTrue(controller.isBridgeDeliveryEligible)
    }

    func testRestoredAgentUsesBrokerLaunchIdentityForBridgeEligibility() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008199")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-shell-shaped-agent-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Misclassified Agent",
                command: "/bin/sh",
                arguments: [],
                workingDirectory: "/tmp/app-restored-shell-shaped-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRestoredAgentEligibilityTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Saved Agent Label",
            workingDirectory: "/tmp/app-restored-shell-shaped-agent",
            command: "claude",
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.createChannelFromMetadata(metadata) as? AgentChannelController)
        controller.activate()

        XCTAssertEqual(controller.state, .active)
        XCTAssertFalse(controller.isBridgeDeliveryEligible)
    }

    func testRestoreChannelReappliesPersistedAgentAttentionStateAfterActivation() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008169")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-agent-attention-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/app-restored-agent-attention",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRestoredAgentAttentionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let savedState = PersistentChannelState(
            kind: .needsApproval,
            source: .agentAdapter,
            updatedAt: Date(timeIntervalSince1970: 12),
            reason: "Approve command execution",
            recoveryAction: .reconnect
        )
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/app-restored-agent-attention",
            command: "codex",
            persistentState: savedState,
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .active, "Restoring presentation state must not fake process lifecycle")
        XCTAssertEqual(controller.persistentState, savedState)
    }

    func testRestoreChannelDoesNotReplayAttentionWithoutSavedProcessGeneration() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let replacementSessionID = BrokerSessionID(rawValue: "fresh-legacy-agent-session")
        coordinator.nextStartRecord = BrokerSessionRecord(
            id: replacementSessionID,
            channelType: .agentDirect,
            label: "Codex",
            command: "/usr/bin/env",
            arguments: ["codex"],
            workingDirectory: "/tmp/legacy-agent",
            environmentProfile: .agentOAuth,
            lifecycle: .running,
            exitCode: nil,
            createdAt: Date(timeIntervalSince1970: 20),
            updatedAt: Date(timeIntervalSince1970: 20),
            lastAttachedChannelID: nil
        )
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateLegacyAgentAttentionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let savedState = PersistentChannelState(
            kind: .needsApproval,
            source: .agentAdapter,
            reason: "Approval owned by an unknown legacy process"
        )
        let metadata = ChannelMetadata(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000008172")!,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/legacy-agent",
            command: "codex",
            persistentState: savedState
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.brokerSessionID, replacementSessionID)
        XCTAssertEqual(controller.persistentState.kind, .running)
        XCTAssertEqual(controller.persistentState.source, .processLifecycle)
        XCTAssertNil(controller.adapterPersistentState)
        XCTAssertEqual(coordinator.startCallCount, 1)
    }

    func testRestoreChannelReappliesAdapterStaleAttentionToSameBrokerGeneration() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008173")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-agent-stale-attention-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/app-restored-agent-stale-attention",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRestoredAgentStaleAttentionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let savedState = PersistentChannelState(
            kind: .stale,
            source: .agentAdapter,
            updatedAt: Date(timeIntervalSince1970: 12),
            reason: "codex:session_missing",
            recoveryAction: .recreateBrokerSession
        )
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/app-restored-agent-stale-attention",
            command: "codex",
            persistentState: savedState,
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .active, "Adapter presentation state must not fake process lifecycle")
        XCTAssertEqual(controller.brokerSessionID, brokerSessionID)
        XCTAssertEqual(controller.persistentState, savedState)
        XCTAssertEqual(controller.adapterPersistentState, savedState)
    }

    func testRestoreChannelDoesNotReplayAttentionWhenSavedBrokerProcessIsGone() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008171")!
        let brokerSessionID = BrokerSessionID(rawValue: "exited-app-restored-agent-session")
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateMissingRestoredAgentTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/missing-restored-agent",
            command: "codex",
            persistentState: PersistentChannelState(
                kind: .needsApproval,
                source: .agentAdapter,
                reason: "Approval owned by exited process"
            ),
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .stale)
        XCTAssertEqual(controller.staleBrokerSessionID, brokerSessionID)
        XCTAssertEqual(controller.persistentState.kind, .stale)
        XCTAssertNil(controller.adapterPersistentState)
        XCTAssertEqual(coordinator.startCallCount, 0, "Restore must not spawn a replacement for a missing saved process")
        XCTAssertTrue(coordinator.reattachCalls.isEmpty)
    }

    func testRestoreChannelPrefersLiveReplacementOverSavedStaleAgentIdentity() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008175")!
        let staleSessionID = BrokerSessionID(rawValue: "stale-agent-generation")
        let replacementSessionID = BrokerSessionID(rawValue: "live-agent-replacement")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: staleSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/live-agent-replacement",
                environmentProfile: .agentOAuth,
                lifecycle: .stale,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: replacementSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/live-agent-replacement",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 20),
                updatedAt: Date(timeIntervalSince1970: 21),
                lastAttachedChannelID: channelID
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateLiveAgentReplacementTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/live-agent-replacement",
            command: "codex",
            persistentState: PersistentChannelState(
                kind: .stale,
                source: .brokerRegistry,
                reason: "Saved before replacement identity was persisted",
                recoveryAction: .recreateBrokerSession
            ),
            brokerSessionID: staleSessionID,
            staleBrokerSessionID: staleSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.brokerSessionID, replacementSessionID)
        XCTAssertNil(controller.staleBrokerSessionID)
        XCTAssertEqual(controller.persistentState.kind, .running)
        XCTAssertEqual(coordinator.reattachCalls.map(\.id), [replacementSessionID])
        XCTAssertEqual(coordinator.startCallCount, 0)
    }

    func testRestoreChannelPrefersLiveReplacementOverSavedStaleShellIdentity() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008176")!
        let staleSessionID = BrokerSessionID(rawValue: "stale-shell-generation")
        let replacementSessionID = BrokerSessionID(rawValue: "live-shell-replacement")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: staleSessionID,
                channelType: .shell,
                label: "Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/live-shell-replacement",
                environmentProfile: .shell,
                lifecycle: .stale,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: replacementSessionID,
                channelType: .shell,
                label: "Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/live-shell-replacement",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 20),
                updatedAt: Date(timeIntervalSince1970: 21),
                lastAttachedChannelID: channelID
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateLiveShellReplacementTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .shell,
            role: "Shell",
            workingDirectory: "/tmp/live-shell-replacement",
            brokerSessionID: staleSessionID,
            staleBrokerSessionID: staleSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? ShellChannelController)

        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.brokerSessionID, replacementSessionID)
        XCTAssertNil(controller.staleBrokerSessionID)
        XCTAssertEqual(coordinator.reattachCalls.map(\.id), [replacementSessionID])
        XCTAssertEqual(coordinator.startCallCount, 0)
    }

    func testRetryAfterRegistryReadFailureReattachesSavedProcessGenerationInPlace() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008174")!
        let brokerSessionID = BrokerSessionID(rawValue: "registry-retry-agent-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/registry-retry-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        coordinator.reattachError = RecordingError.registryUnreadable
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRegistryRetryAgentTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/registry-retry-agent",
            command: "codex",
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertEqual(controller.brokerSessionID, brokerSessionID, "An indeterminate registry failure must preserve the saved process generation")
        XCTAssertEqual(coordinator.startCallCount, 0)

        coordinator.reattachError = nil
        controller.retry()

        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.brokerSessionID, brokerSessionID)
        XCTAssertEqual(coordinator.reattachCalls.map(\.id), [brokerSessionID, brokerSessionID])
        XCTAssertEqual(coordinator.startCallCount, 0, "Retry must not spawn a replacement after an indeterminate registry failure")
    }

    func testRestoreChannelDoesNotReapplyOutdatedRuntimeStateOverLiveAgent() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008170")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-agent-runtime-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .agentDirect,
                label: "Codex",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/app-restored-agent-runtime",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 10),
                updatedAt: Date(timeIntervalSince1970: 11),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRestoredAgentRuntimeTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let savedState = PersistentChannelState(
            kind: .running,
            source: .agentAdapter,
            updatedAt: Date(timeIntervalSince1970: 12),
            reason: "Outdated saved activity"
        )
        let metadata = ChannelMetadata(
            id: channelID,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/tmp/app-restored-agent-runtime",
            command: "codex",
            persistentState: savedState,
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.persistentState.kind, .running)
        XCTAssertEqual(controller.persistentState.source, .processLifecycle)
        XCTAssertNil(controller.persistentState.reason)
        XCTAssertNotEqual(controller.persistentState, savedState)
    }

    func testRestoreChannelDoesNotReapplyAttentionWhenActivationIsSkipped() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateSkippedAgentAttentionTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: RecordingBrokerSessionCoordinator()
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let savedState = PersistentChannelState(
            kind: .needsApproval,
            source: .terminalOutput,
            reason: "Outdated approval prompt"
        )
        let metadata = ChannelMetadata(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000008171")!,
            type: .agentDirect,
            role: "Codex",
            workingDirectory: "/Volumes/TeamShare/project",
            command: "codex",
            persistentState: savedState
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: metadata) as? AgentChannelController)

        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertEqual(controller.persistentState.kind, .disconnected)
        XCTAssertEqual(controller.persistentState.source, .processLifecycle)
        XCTAssertNotEqual(controller.persistentState, savedState)
    }

    func testRestoreUnmatchedBrokerBackedSessionsAsTabsReattachesAndPersistsRecoveredShell() async throws {
        let fixture = try UnixSocketBrokerFixture()
        defer { fixture.cleanup() }
        let workingDirectory = fixture.directory.path
        let original = try fixture.coordinator.start(
            BrokerSessionLaunchRequest(
                command: "/bin/zsh",
                arguments: ["-o", "nopromptsp", "--login"],
                workingDirectory: workingDirectory,
                environmentProfile: .shell,
                initialSize: TerminalGridSize(columns: 120, rows: 40)
            ),
            channelType: .shell,
            label: "Recovered Shell",
            attachedChannelID: nil
        )
        let configService = ConfigService(configDir: fixture.directory.appendingPathComponent("config"))
        let recoveryCoordinator = fixture.makeCoordinator(timestamp: Date(timeIntervalSince1970: 901))
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recoveryCoordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager

        let recoveryPrepared = await manager.prepareBrokerRecovery()
        XCTAssertTrue(recoveryPrepared)
        XCTAssertEqual(appDelegate.restoreUnmatchedBrokerBackedSessionsAsTabs(), 1)
        let restoredShell = try XCTUnwrap(manager.allChannels().first as? ShellChannelController)
        let activeDeadline = Date().addingTimeInterval(2)
        while Date() < activeDeadline, restoredShell.state != .active {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(restoredShell.state, .active)
        XCTAssertEqual(restoredShell.brokerSessionID, original.id)
        XCTAssertEqual(try fixture.activeSessionIDs(), [original.id], "Recovery must reattach the survivor, not create a replacement")

        restoredShell.sendInput("printf 'unmatched-recovery-live\n'")
        let outputDeadline = Date().addingTimeInterval(3)
        while Date() < outputDeadline,
              !restoredShell.lastLines(30).joined(separator: "\n").contains("unmatched-recovery-live") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(
            restoredShell.lastLines(30).joined(separator: "\n").contains("unmatched-recovery-live")
        )

        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.map(\.brokerSessionID), [original.id])
        XCTAssertEqual(savedChannels.first?.workingDirectory, workingDirectory)
    }

    func testRestoredMatchedBrokerShellUsesRegistryWorkingDirectoryTruth() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000008993")!
        let brokerSessionID = BrokerSessionID(rawValue: "app-restored-updated-cwd-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .shell,
                label: "work",
                command: "/bin/zsh",
                arguments: ["--login"],
                workingDirectory: "/Users/test/work/current",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 30),
                updatedAt: Date(timeIntervalSince1970: 40),
                lastAttachedChannelID: channelID
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateBrokerCWDTruthTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let staleMetadata = ChannelMetadata(
            id: channelID,
            type: .shell,
            role: "work",
            workingDirectory: "/Users/test/work/previous",
            brokerSessionID: brokerSessionID
        )

        let controller = try XCTUnwrap(appDelegate.restoreChannel(from: staleMetadata) as? ShellChannelController)

        XCTAssertEqual(controller.brokerSessionID, brokerSessionID)
        XCTAssertEqual(
            controller.workingDirectory,
            "/Users/test/work/current",
            "A matched live broker record is newer cwd truth than the last debounced channel save"
        )
    }

    func testRecoveredUnmatchedBrokerSessionDoesNotDuplicateAcrossRepeatedRelaunches() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let brokerSessionID = BrokerSessionID(rawValue: "app-repeated-relaunch-unmatched-shell-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: brokerSessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/app-repeated-relaunch-shell",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 30),
                updatedAt: Date(timeIntervalSince1970: 31),
                lastAttachedChannelID: nil
            )
        ]
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRepeatedBrokerRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let configService = ConfigService(configDir: tempDirectory)

        let firstLaunchManager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )
        let firstLaunchDelegate = AppDelegate()
        firstLaunchDelegate.channelManagerRef = firstLaunchManager

        XCTAssertEqual(firstLaunchDelegate.restoreUnmatchedBrokerBackedSessionsAsTabs(), 1)
        XCTAssertEqual(firstLaunchManager.count, 1)
        XCTAssertEqual(configService.load().channels.map(\.brokerSessionID), [brokerSessionID])

        let secondLaunchManager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )
        let secondLaunchDelegate = AppDelegate()
        secondLaunchDelegate.channelManagerRef = secondLaunchManager
        secondLaunchManager.restoreState { metadata in
            guard let controller = secondLaunchDelegate.createChannelFromMetadata(metadata) else { return nil }
            controller.activate()
            return controller
        }

        XCTAssertEqual(secondLaunchDelegate.restoreUnmatchedBrokerBackedSessionsAsTabs(), 0)
        XCTAssertEqual(secondLaunchManager.count, 1)
        let secondLaunchChannels = secondLaunchManager.allChannels()
        XCTAssertEqual(secondLaunchChannels.count, 1)
        let restoredShell = try XCTUnwrap(secondLaunchChannels.first as? ShellChannelController)
        XCTAssertEqual(restoredShell.brokerSessionID, brokerSessionID)
        XCTAssertEqual(restoredShell.workingDirectory, "/tmp/app-repeated-relaunch-shell")
        XCTAssertEqual(configService.load().channels.map(\.brokerSessionID), [brokerSessionID])
        XCTAssertEqual(coordinator.startCallCount, 0, "Repeated relaunch must reattach the recovered session, not spawn a replacement")
        XCTAssertEqual(coordinator.reattachCalls.map(\.id), [brokerSessionID, brokerSessionID])
    }

    func testRestoredAgentPreservesRawProfileLabel() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateRawAgentLabelRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentDirect,
            role: "mini-claude",
            command: "claude"
        )

        let controller = try XCTUnwrap(appDelegate.createChannelFromMetadata(metadata) as? AgentChannelController)

        XCTAssertEqual(controller.displayLabel, "mini-claude")
    }

    func testRestoredAgentPreservesPersistedInferredLabelSemantics() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateInferredAgentLabelRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let manager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentDirect,
            role: "mini-claude",
            useRawLabel: false,
            command: "claude"
        )

        let controller = try XCTUnwrap(appDelegate.createChannelFromMetadata(metadata) as? AgentChannelController)

        XCTAssertEqual(controller.displayLabel, "MIN")
    }

    func testAgentAPIRetirementAuthorityRestoresWithoutCredential() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegatePendingAPIRetirementRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let coordinator = RecordingBrokerSessionCoordinator()
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let retired = expectation(description: "retirement-only authority completed")
        coordinator.retirementHandler = { retired.fulfill() }
        var credentialResolutionCount = 0
        appDelegate.agentAPIAuthTypeResolver = {
            credentialResolutionCount += 1
            throw AgentAPIKeyResolver.ResolveError.missingKey(service: "test", account: "missing")
        }
        let sessionID = BrokerSessionID(rawValue: "pending-agent-api-retirement")
        let pending = BrokerExitedOutputRetirement(
            sessionID: sessionID,
            outputFailureDescription: "outputAcknowledgementFailed",
            outputFailureKind: .failed
        )
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentAPI,
            role: "API Agent",
            workingDirectory: "/tmp/pending-agent-api-retirement",
            command: "claude",
            brokerSessionID: sessionID,
            pendingExitedOutputRetirement: pending
        )

        let controller = try XCTUnwrap(
            appDelegate.restoreChannel(from: metadata) as? AgentChannelController
        )

        wait(for: [retired], timeout: 1)
        let cleanupDeadline = Date().addingTimeInterval(1)
        while controller.pendingExitedOutputRetirement != nil, Date() < cleanupDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(coordinator.retiredSessionIDs, [sessionID])
        XCTAssertEqual(controller.channelType, .agentAPI)
        XCTAssertNil(controller.pendingExitedOutputRetirement)
        XCTAssertEqual(credentialResolutionCount, 0)
        XCTAssertEqual(coordinator.startCallCount, 0)
    }

    func testAgentAPICloseTombstoneRestoresWithoutCredential() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegateAPICloseTombstoneRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let coordinator = RecordingBrokerSessionCoordinator()
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        var credentialResolutionCount = 0
        appDelegate.agentAPIAuthTypeResolver = {
            credentialResolutionCount += 1
            throw AgentAPIKeyResolver.ResolveError.missingKey(service: "test", account: "missing")
        }
        let sessionID = BrokerSessionID(rawValue: "closed-agent-api-session")
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentAPI,
            role: "Closed API Agent",
            workingDirectory: "/tmp/closed-agent-api",
            command: "claude",
            brokerSessionID: sessionID,
            closeTombstone: true
        )

        let controller = try XCTUnwrap(
            appDelegate.createChannelFromMetadata(metadata) as? AgentChannelController
        )

        XCTAssertEqual(controller.channelType, .agentAPI)
        XCTAssertEqual(credentialResolutionCount, 0)
        XCTAssertEqual(coordinator.startCallCount, 0)
    }

    func testCredentiallessAgentReconnectAfterDeniedQuitWaitsForCleanupAndFailsClosed() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDelegatePendingAPIRetirementReconnectTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.blockRetirement()
        let retirementStarted = expectation(description: "retirement-only cleanup started")
        coordinator.retirementHandler = { retirementStarted.fulfill() }
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        var credentialResolutionCount = 0
        appDelegate.agentAPIAuthTypeResolver = {
            credentialResolutionCount += 1
            throw AgentAPIKeyResolver.ResolveError.missingKey(service: "test", account: "missing")
        }
        let sessionID = BrokerSessionID(rawValue: "pending-agent-api-retirement-reconnect")
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentAPI,
            role: "API Agent",
            workingDirectory: "/tmp/pending-agent-api-retirement-reconnect",
            command: "claude",
            brokerSessionID: sessionID,
            pendingExitedOutputRetirement: BrokerExitedOutputRetirement(
                sessionID: sessionID,
                outputFailureDescription: "outputAcknowledgementFailed",
                outputFailureKind: .failed
            )
        )

        let controller = try XCTUnwrap(
            appDelegate.restoreChannel(from: metadata) as? AgentChannelController
        )
        wait(for: [retirementStarted], timeout: 1)
        XCTAssertEqual(coordinator.retiredSessionIDs, [sessionID])

        var teardownCompleted = false
        controller.deactivate { _ in teardownCompleted = true }
        XCTAssertFalse(teardownCompleted)

        controller.retry()
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(credentialResolutionCount, 0)
        XCTAssertEqual(coordinator.startCallCount, 0)

        coordinator.finishRetirement()
        let cleanupDeadline = Date().addingTimeInterval(1)
        while (!teardownCompleted
            || controller.state != .disconnected
            || controller.pendingExitedOutputRetirement != nil),
            Date() < cleanupDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(teardownCompleted)
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertNil(controller.pendingExitedOutputRetirement)
        XCTAssertEqual(coordinator.startCallCount, 0)
        XCTAssertEqual(credentialResolutionCount, 0)

        controller.retry()
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertEqual(credentialResolutionCount, 1)
        XCTAssertEqual(coordinator.startCallCount, 0)
    }

    func testRestoredAPIAgentPreservesRawProfileLabel() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentAPI,
            role: "mini-claude",
            useRawLabel: true,
            command: "claude"
        )

        let controller = AppDelegate.restoredAgentController(
            from: metadata,
            authType: .apiKey("test-key"),
            existingBrokerSessionID: nil,
            restoredStaleBrokerSessionID: metadata.staleBrokerSessionID,
            coordinator: RecordingBrokerSessionCoordinator()
        )

        XCTAssertEqual(controller.channelType, .agentAPI)
        XCTAssertEqual(controller.displayLabel, "mini-claude")
    }

    func testRestoredMCPRejectsMalformedAndUnsupportedEndpoints() {
        let appDelegate = AppDelegate()
        for endpoint in [
            "not a URL",
            "file:///tmp/mcp.sock",
            "https://mcp.example.com/%zz",
            "https://mcp.example.com/%2",
        ] {
            let metadata = ChannelMetadata(
                id: UUID(),
                type: .mcp,
                role: "Invalid MCP",
                endpoint: endpoint
            )
            XCTAssertNil(appDelegate.createChannelFromMetadata(metadata), endpoint)
        }
    }

    func testRestoredGroupChatPreservesProfileAndInstanceIdentity() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .groupChat,
            role: "Team Chat",
            instanceNumber: 3,
            apiURL: "https://chat.example.com",
            apiKeyEnv: "TEAM_CHAT_KEY"
        )

        let controller = AppDelegate.restoredGroupChatController(
            from: metadata,
            apiURL: URL(string: "https://chat.example.com")!,
            apiKey: "test-key"
        )

        XCTAssertEqual(controller.displayLabel, "Team Chat 3")
        XCTAssertEqual(controller.instanceNumber, 3)
        XCTAssertEqual(controller.apiKeyEnv, "TEAM_CHAT_KEY")
    }

    func testRestoredLegacyRootShellMigratesToDefaultProjectDirectory() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "/",
            workingDirectory: "/"
        )

        let restored = AppDelegate.restoredShellLaunchParameters(from: metadata)

        XCTAssertNil(restored.label)
        XCTAssertEqual(restored.workingDirectory, DefaultWorkingDirectory.preferredPath)
    }

    func testRestoredFileURLRootShellMigratesToDefaultProjectDirectory() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "Shell",
            workingDirectory: "file:///"
        )

        let restored = AppDelegate.restoredShellLaunchParameters(from: metadata)

        XCTAssertNil(restored.label)
        XCTAssertEqual(restored.workingDirectory, DefaultWorkingDirectory.preferredPath)
    }

    func testRestoredNamedDirectoryIsPreserved() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "holoscape",
            workingDirectory: "/Users/test/projects/holoscape"
        )

        let restored = AppDelegate.restoredShellLaunchParameters(from: metadata)

        XCTAssertEqual(restored.label, "holoscape")
        XCTAssertEqual(restored.workingDirectory, "/Users/test/projects/holoscape")
    }

    func testRestoredGenericShellLabelBecomesDynamicDirectoryLabel() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "Shell",
            workingDirectory: "/Users/test/projects/holoscape"
        )

        let restored = AppDelegate.restoredShellLaunchParameters(from: metadata)

        XCTAssertNil(restored.label)
        XCTAssertEqual(restored.workingDirectory, "/Users/test/projects/holoscape")
    }

    func testRestoredShellOnNetworkVolumeDoesNotAutoActivateWithoutBrokerSession() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "Network Project",
            workingDirectory: "/Volumes/TeamShare/project"
        )

        XCTAssertFalse(
            AppDelegate.shouldAutoActivateRestoredChannel(metadata),
            "Restoring an old local tab on /Volumes must not launch a new process at app startup, because setting that directory as cwd re-triggers macOS network-volume TCC prompts every launch."
        )
    }

    func testRestoredAgentOnNetworkVolumeDoesNotAutoActivateWithoutBrokerSession() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .agentDirect,
            role: "Claude-TeamShare",
            workingDirectory: "file:///Volumes/TeamShare/project",
            command: "claude"
        )

        XCTAssertFalse(AppDelegate.shouldAutoActivateRestoredChannel(metadata))
    }

    func testRestoredNetworkVolumeTabWithBrokerSessionCanReattach() {
        let metadata = ChannelMetadata(
            id: UUID(),
            type: .shell,
            role: "Network Project",
            workingDirectory: "/Volumes/TeamShare/project",
            brokerSessionID: BrokerSessionID(rawValue: "network-volume-survivor")
        )

        XCTAssertTrue(
            AppDelegate.shouldAutoActivateRestoredChannel(metadata),
            "A broker-backed survivor should still reattach; the prompt loop risk is launching a new process with /Volumes as cwd."
        )
    }

    @MainActor
    func testLaunchChromeAppearanceAppliesConfiguredBackgroundToStandardWindowButKeepsShapedWindowClear() throws {
        _ = NSApplication.shared
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("AppDelegateLaunchAppearanceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let configService = ConfigService(configDir: tempRoot)
        var config = HoloscapeConfig.default
        config.appearance.skinName = "Default"
        config.appearance.backgroundColor = "#ff0000"
        config.appearance.transparency = 0.75
        configService.save(config)

        let channelManager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: channelManager, configService: configService)
        addTeardownBlock {
            controller.window.close()
            controller.skinEngine.stopWatching()
            try? FileManager.default.removeItem(at: tempRoot)
        }

        AppDelegate.applyWindowChromeAppearance(controller.resolvedAppearanceForLaunch, to: controller.window)
        let expected = try XCTUnwrap(NSColor(hex: "#ff0000")?.usingColorSpace(.sRGB))
        let actual = try XCTUnwrap(controller.window.backgroundColor.usingColorSpace(.sRGB))
        XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.01)
        XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.01)
        XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.01)
        XCTAssertEqual(controller.window.alphaValue, 0.75, accuracy: 0.01)

        controller.reloadSkin(named: "OrbitalHUD")
        XCTAssertTrue(controller.window is ShapedBorderlessWindow)
        AppDelegate.applyWindowChromeAppearance(controller.resolvedAppearanceForLaunch, to: controller.window)
        XCTAssertEqual(controller.window.backgroundColor, .clear)
        XCTAssertEqual(controller.window.alphaValue, 0.75, accuracy: 0.01)
    }
}
