import AppKit
import XCTest
@testable import Holoscape

@MainActor
final class ChannelManagerTests: XCTestCase {
    private final class ControllableConfigService: ConfigService {
        var shouldFailSaves = false

        override func save(_ config: HoloscapeConfig) -> Bool {
            shouldFailSaves ? false : super.save(config)
        }
    }

    private final class RecordingBrokerSessionCoordinator: BrokerSessionCoordinating {
        struct StartCall: Equatable {
            let request: BrokerSessionLaunchRequest
            let channelType: ChannelType
            let label: String?
            let attachedChannelID: UUID?
        }

        var startCalls: [StartCall] = []
        var detachCalls: [BrokerSessionID] = []
        var requiresOffMainBrokerWork = false
        var reattachableSessionRecords: [BrokerSessionRecord] = []
        var reattachableSessionsError: Error?
        var detachError: Error?
        private(set) var reattachableSessionsCallCount = 0

        func start(
            _ request: BrokerSessionLaunchRequest,
            channelType: ChannelType,
            label: String?,
            attachedChannelID: UUID?
        ) throws -> BrokerSessionRecord {
            startCalls.append(StartCall(
                request: request,
                channelType: channelType,
                label: label,
                attachedChannelID: attachedChannelID
            ))
            return BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "recording-channel-manager-broker-session"),
                channelType: channelType,
                label: label,
                command: request.command,
                arguments: request.arguments,
                workingDirectory: request.workingDirectory,
                environmentProfile: request.environmentProfile,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: attachedChannelID
            )
        }

        func detach(_ id: BrokerSessionID) throws -> BrokerSessionRecord {
            detachCalls.append(id)
            if let detachError { throw detachError }
            return BrokerSessionRecord(
                id: id,
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: nil,
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            )
        }

        func retireUntrackedSession(_ id: BrokerSessionID) throws {}

        func reattach(_ id: BrokerSessionID, attachedChannelID: UUID) throws -> BrokerSessionRecord { throw XCTSkip("unused") }
        func reattachableSessions() throws -> [BrokerSessionRecord] {
            reattachableSessionsCallCount += 1
            if let reattachableSessionsError { throw reattachableSessionsError }
            return reattachableSessionRecords
        }
        func exit(_ id: BrokerSessionID, exitCode: Int32) throws -> BrokerSessionRecord { throw XCTSkip("unused") }
        func markErrored(_ id: BrokerSessionID) throws -> BrokerSessionRecord { throw XCTSkip("unused") }
        func updateWorkingDirectory(_ id: BrokerSessionID, to directory: String) throws -> BrokerSessionRecord { throw XCTSkip("unused") }
        func sendInput(_ id: BrokerSessionID, bytes: [UInt8]) throws {}
        func readAvailableOutput(_ id: BrokerSessionID) throws -> Data { Data() }
        func readScrollbackTail(_ id: BrokerSessionID, maxBytes: Int) throws -> Data { Data() }
        func resize(_ id: BrokerSessionID, size: TerminalGridSize) throws {}
        func isRunning(_ id: BrokerSessionID) throws -> Bool { true }
        func terminationStatus(_ id: BrokerSessionID) throws -> Int32? { nil }
        func reconcileRuntimeStatus(_ id: BrokerSessionID) throws -> BrokerSessionRecord { throw XCTSkip("unused") }
    }

    private final class StubTerminalProcess: TerminalProcess {
        let terminalContentView = NSView()
        let currentGridSize = TerminalGridSize(columns: 80, rows: 24)
        let brokerOwnedSessionID: BrokerSessionID?
        private(set) var pendingExitedOutputRetirement: BrokerExitedOutputRetirement?
        var defersDetachCompletion = false
        var defersStartCompletion = false
        var cleanupOutcome: TerminalCleanupOutcome = .completed
        private(set) var startCallCount = 0
        private(set) var detachCallCount = 0
        private var startCompletionHandler: (() -> Void)?
        private var cleanupDetachCompletions: [@MainActor (TerminalCleanupOutcome) -> Void] = []
        private var userInputHandler: ((ArraySlice<UInt8>) -> Void)?

        init(
            brokerOwnedSessionID: BrokerSessionID?,
            pendingExitedOutputRetirement: BrokerExitedOutputRetirement? = nil
        ) {
            self.brokerOwnedSessionID = brokerOwnedSessionID
            self.pendingExitedOutputRetirement = pendingExitedOutputRetirement
        }

        func startProcess(
            executable: String,
            args: [String],
            environment: [String]?,
            execName: String?,
            currentDirectory: String?
        ) {
            startCallCount += 1
        }

        func resumeBrokerSessionForCleanup() {
            startCallCount += 1
        }

        func send(_ bytes: [UInt8]) {
            userInputHandler?(ArraySlice(bytes))
        }

        func setOutputHandler(_ handler: (() -> Void)?) {}
        func setUserInputHandler(_ handler: ((ArraySlice<UInt8>) -> Void)?) { userInputHandler = handler }
        func setTerminationHandler(_ handler: ((Int32?) -> Void)?) {}
        func setStartCompletionHandler(_ handler: (() -> Void)?) { startCompletionHandler = handler }
        var completesStartAsynchronously: Bool { defersStartCompletion }
        func lastLines(_ count: Int) -> [String] { [] }
        func detachBrokerSession(
            completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void
        ) {
            detachCallCount += 1
            if defersDetachCompletion {
                cleanupDetachCompletions.append(completion)
            } else {
                completion(cleanupOutcome)
            }
        }
        func detachBrokerSessionForCleanup(
            completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void
        ) {
            detachCallCount += 1
            if defersDetachCompletion {
                cleanupDetachCompletions.append(completion)
            } else {
                completion(cleanupOutcome)
            }
        }
        func finishStart() {
            defersStartCompletion = false
            startCompletionHandler?()
        }
        func finishDetach(with pending: BrokerExitedOutputRetirement?) {
            pendingExitedOutputRetirement = pending
            let cleanupCompletions = cleanupDetachCompletions
            cleanupDetachCompletions.removeAll()
            cleanupCompletions.forEach { $0(cleanupOutcome) }
        }
    }

    private var temporaryConfigDirectory: URL!
    private var configService: ConfigService!
    private var manager: ChannelManager!

    override func setUp() async throws {
        try await super.setUp()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await MainActor.run {
            temporaryConfigDirectory = directory
            configService = ConfigService(configDir: directory)
            manager = ChannelManager(configService: configService)
        }
    }

    override func tearDown() async throws {
        let directory = await MainActor.run {
            manager = nil
            configService = nil
            let directory = temporaryConfigDirectory
            temporaryConfigDirectory = nil
            return directory
        }
        if let directory {
            try FileManager.default.removeItem(at: directory)
        }
        try await super.tearDown()
    }

    // MARK: - Channel Creation

    func testCreateChannelAddsToRegistry() {
        let channel = createMockChannel(type: .shell, role: "Shell")

        XCTAssertEqual(manager.count, 1)
        XCTAssertNotNil(manager.channel(for: channel.channelId))
    }

    func testCreateMultipleChannels() {
        _ = createMockChannel(type: .shell, role: "Shell")
        _ = createMockChannel(type: .shell, role: "Shell")
        _ = createMockChannel(type: .agentDirect, role: "Agent")

        XCTAssertEqual(manager.count, 3)
    }

    func testAllChannelsReturnsInCreationOrder() {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .agentDirect, role: "Agent")
        let third = createMockChannel(type: .shell, role: "Shell")

        let all = manager.allChannels()
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all[0].channelId, first.channelId)
        XCTAssertEqual(all[1].channelId, second.channelId)
        XCTAssertEqual(all[2].channelId, third.channelId)
    }

    func testSaveStatePersistsExitedOutputRetirementAuthority() throws {
        let sessionID = BrokerSessionID(rawValue: "pending-exited-output-retirement")
        let pending = BrokerExitedOutputRetirement(
            sessionID: sessionID,
            outputFailureDescription: "outputAcknowledgementFailed",
            outputFailureKind: .failed
        )
        let channel = manager.createChannel(
            type: .shell,
            role: "Shell",
            workingDirectory: nil
        ) { id, _, label, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: label,
                terminal: StubTerminalProcess(
                    brokerOwnedSessionID: sessionID,
                    pendingExitedOutputRetirement: pending
                )
            )
        }
        channel.activate()

        manager.saveState()

        let saved = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(saved.brokerSessionID, sessionID)
        XCTAssertEqual(saved.pendingExitedOutputRetirement, pending)
        let roundTripped = try JSONDecoder().decode(
            ChannelMetadata.self,
            from: JSONEncoder().encode(saved)
        )
        XCTAssertEqual(roundTripped.pendingExitedOutputRetirement, pending)
    }

    func testSSHWorkspaceDirectorySurvivesPersistenceAndRestore() throws {
        let workspace = "~/projects/holoscape"
        let profile = SessionProfile(
            label: "Mini",
            connection: .ssh,
            command: "claude",
            directory: workspace,
            host: "mini.local",
            user: "erik"
        )
        let channel = try manager.createChannel(from: profile)

        XCTAssertTrue(manager.saveState())
        let metadata = try XCTUnwrap(
            configService.load().channels.first { $0.id == channel.channelId }
        )
        XCTAssertEqual(metadata.workingDirectory, workspace)

        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        let restored = try XCTUnwrap(
            appDelegate.createChannelFromMetadata(metadata) as? SSHChannelController
        )
        XCTAssertEqual(restored.profile.directory, workspace)
        XCTAssertEqual(restored.navigationContext.locationPath, workspace)
    }

    func testRenameChannelTrimsAndPersistsCustomLabel() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerRenameTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let channel = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/rename-source",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        XCTAssertTrue(manager.renameChannel(id: channel.channelId, to: "  Build Agent  "))
        XCTAssertEqual(channel.displayLabel, "Build Agent")

        manager.saveState()
        let saved = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(saved.role, "Shell", "Rename must not replace the launch/profile identity")
        XCTAssertEqual(saved.customLabel, "Build Agent")

        let restoredManager = ChannelManager(configService: configService)
        restoredManager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        XCTAssertEqual(restoredManager.labelForChannel(id: channel.channelId), "Shell")
        XCTAssertEqual(restoredManager.channel(for: channel.channelId)?.displayLabel, "Build Agent")
    }

    func testRenameChannelRejectsBlankLabelWithoutChangingDisplayName() {
        let channel = createMockChannel(type: .shell, role: "Shell")
        let originalLabel = channel.displayLabel

        XCTAssertFalse(manager.renameChannel(id: channel.channelId, to: "  \n "))
        XCTAssertEqual(channel.displayLabel, originalLabel)
    }

    func testRestoreStateAppliesPersistedCustomLabel() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerRenameRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let channelID = UUID()
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: channelID,
            type: .shell,
            role: "Shell",
            workingDirectory: "/tmp/rename-restore",
            customLabel: "Release Shell"
        )]
        configService.save(config)

        let manager = ChannelManager(configService: configService)
        manager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        XCTAssertEqual(try XCTUnwrap(manager.channel(for: channelID)).displayLabel, "Release Shell")
    }

    func testRestoreStateNormalizesPersistedCustomLabel() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerRenameNormalizationTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let channelID = UUID()
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: channelID,
            type: .shell,
            role: "Shell",
            workingDirectory: "/tmp/rename-restore",
            customLabel: "  Release Shell  "
        )]
        configService.save(config)

        let manager = ChannelManager(configService: configService)
        manager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        XCTAssertEqual(try XCTUnwrap(manager.channel(for: channelID)).displayLabel, "Release Shell")
    }

    func testSaveStatePersistsNumberedChannelIdentitySeparatelyFromCustomLabel() throws {
        let first = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/first-shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        let second = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/second-shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        XCTAssertTrue(manager.renameChannel(id: second.channelId, to: "Build"))

        let saved = configService.load().channels
        XCTAssertNil(try XCTUnwrap(saved.first { $0.id == first.channelId }).instanceNumber)
        let savedSecond = try XCTUnwrap(saved.first { $0.id == second.channelId })
        XCTAssertEqual(savedSecond.instanceNumber, 2)
        XCTAssertEqual(savedSecond.customLabel, "Build")
        XCTAssertEqual(savedSecond.role, "Shell")
    }

    func testRestoreStateRebuildsInstanceHighWaterMarks() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerInstanceRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let restoredID = UUID()
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: restoredID,
            type: .shell,
            role: "Shell",
            instanceNumber: 2,
            workingDirectory: "/tmp/restored-shell"
        )]
        configService.save(config)

        let manager = ChannelManager(configService: configService)
        manager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        let next = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/next-shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        XCTAssertEqual(manager.channel(for: restoredID)?.instanceNumber, 2)
        XCTAssertEqual(next.instanceNumber, 3)
    }

    func testUnconstructedSavedChannelsKeepTheirOrdinalsReservedWithoutHighWaterMarks() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerPreservedOrdinalTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let firstShell = ChannelMetadata(id: UUID(), type: .shell, role: "Shell", workingDirectory: "/tmp/first")
        let numberedBuild = ChannelMetadata(
            id: UUID(), type: .shell, role: "Build", instanceNumber: 2, workingDirectory: "/tmp/build"
        )
        var config = configService.load()
        config.channels = [firstShell, numberedBuild]
        config.channelInstanceHighWaterMarks = nil  // legacy config
        XCTAssertTrue(configService.save(config))

        func shellFactory(_ metadata: ChannelMetadata) -> (any ChannelController)? {
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        let manager = ChannelManager(configService: configService)
        manager.restoreState { _ in nil }  // Both entries are saved but cannot be built yet.
        var created: [any ChannelController] = []
        for role in ["Shell", "Build"] {
            created.append(manager.createChannel(type: .shell, role: role, workingDirectory: nil) { id, _, _, instanceNumber, _ in
                ShellChannelController(
                    id: id,
                    instanceNumber: instanceNumber,
                    label: role,
                    workingDirectory: "/tmp/new-\(role)",
                    terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
                )
            })
        }
        XCTAssertEqual(created.map(\.instanceNumber), [2, 3])
        XCTAssertTrue(manager.saveState())

        let relaunched = ChannelManager(configService: configService)
        relaunched.restoreState(factory: shellFactory)
        let identities = relaunched.allChannels().map { "\($0.displayLabel)" }
        XCTAssertEqual(identities.count, 4)
        XCTAssertEqual(Set(identities).count, 4, "Restored channels must have distinct identities: \(identities)")
    }

    func testDuplicateOfUnconstructedSavedChannelIsNotRestoredSecondTime() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerPreservedDuplicateTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let metadata = ChannelMetadata(id: UUID(), type: .shell, role: "Shell", workingDirectory: "/tmp/dup")
        var config = configService.load()
        config.channels = [metadata, metadata]
        XCTAssertTrue(configService.save(config))

        let manager = ChannelManager(configService: configService)
        var factoryCalls = 0
        manager.restoreState { _ in
            factoryCalls += 1
            return nil
        }
        XCTAssertEqual(factoryCalls, 1, "A repeated saved ID must not reach the factory again")
        XCTAssertTrue(manager.saveState())
        XCTAssertEqual(configService.load().channels.map(\.id), [metadata.id, metadata.id])
    }

    func testClosedHighestInstanceNumberIsNotReusedAfterRelaunch() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerDurableHighWaterTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let firstManager = ChannelManager(configService: configService)
        let channels = (1...3).map { index in
            firstManager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
                ShellChannelController(
                    id: id,
                    instanceNumber: instanceNumber,
                    label: "Shell",
                    workingDirectory: "/tmp/shell-\(index)",
                    terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
                )
            }
        }
        XCTAssertEqual(channels.map(\.instanceNumber), [nil, 2, 3])
        firstManager.saveState()
        firstManager.closeChannel(id: channels[2].channelId)
        firstManager.saveState()

        let relaunchedManager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        relaunchedManager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        let next = relaunchedManager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        XCTAssertEqual(next.instanceNumber, 4, "Relaunch must retain the closed highest ordinal instead of reusing it")

        relaunchedManager.saveState()
        for channel in relaunchedManager.allChannels() {
            relaunchedManager.closeChannel(id: channel.channelId)
        }
        relaunchedManager.saveState()
        let emptyRelaunchManager = ChannelManager(configService: ConfigService(configDir: tempDirectory))
        emptyRelaunchManager.restoreState { _ in nil }
        let afterAllClosed = emptyRelaunchManager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        XCTAssertEqual(afterAllClosed.instanceNumber, 5, "Durable history must survive even when no sibling tabs remain")
    }

    func testLaunchLabelLookupIgnoresCustomPresentationLabel() {
        let channel = createMockChannel(type: .shell, role: "Project Shell")
        XCTAssertTrue(manager.renameChannel(id: channel.channelId, to: "Build"))

        XCTAssertEqual(manager.channel(matchingLaunchLabel: "project shell")?.channelId, channel.channelId)
        XCTAssertNil(manager.channel(matchingLaunchLabel: "Build"))
    }

    func testDuplicateShellPreservesTypedLaunchIdentityAndExactCustomLabel() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("duplicate-shell", isDirectory: true)
        let source = manager.createChannel(
            type: .shell,
            role: "Project Shell",
            workingDirectory: directory
        ) { id, _, label, instanceNumber, workingDirectory in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: label,
                workingDirectory: workingDirectory?.path,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        XCTAssertTrue(manager.renameChannel(id: source.channelId, to: "  Workspace  "))

        let duplicate = try XCTUnwrap(manager.duplicateChannel(id: source.channelId))
        let duplicateShell = try XCTUnwrap(duplicate as? ShellChannelController)

        XCTAssertEqual(duplicateShell.channelType, .shell)
        XCTAssertEqual(duplicateShell.persistedWorkingDirectory, directory.path)
        XCTAssertEqual(manager.labelForChannel(id: duplicateShell.channelId), "Project Shell")
        XCTAssertEqual(duplicateShell.instanceNumber, 2)
        XCTAssertEqual(duplicateShell.customDisplayLabel, "Workspace")
        XCTAssertEqual(duplicateShell.displayLabel, "Workspace")
    }

    func testDuplicateAgentPreservesCommandIdentityAndExactCustomLabel() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("duplicate-agent", isDirectory: true)
        let source = manager.createChannel(
            type: .agentDirect,
            role: "Floor Manager",
            workingDirectory: directory
        ) { id, _, label, instanceNumber, workingDirectory in
            AgentChannelController(
                id: id,
                authType: .oauth,
                workingDirectory: workingDirectory,
                userLabel: label,
                instanceNumber: instanceNumber,
                useRawLabel: true,
                command: "codex",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }
        XCTAssertTrue(manager.renameChannel(id: source.channelId, to: "  Operator  "))

        let duplicate = try XCTUnwrap(manager.duplicateChannel(id: source.channelId))
        let duplicateAgent = try XCTUnwrap(duplicate as? AgentChannelController)

        XCTAssertEqual(duplicateAgent.channelType, .agentDirect)
        XCTAssertEqual(duplicateAgent.persistedWorkingDirectory, directory.path)
        XCTAssertEqual(duplicateAgent.persistedCommand, "codex")
        XCTAssertEqual(duplicateAgent.persistedUseRawLabel, true)
        XCTAssertEqual(duplicateAgent.tabIdentityIndicator, .codex)
        XCTAssertEqual(manager.labelForChannel(id: duplicateAgent.channelId), "Floor Manager")
        XCTAssertEqual(duplicateAgent.instanceNumber, 2)
        XCTAssertEqual(duplicateAgent.customDisplayLabel, "Operator")
        XCTAssertEqual(duplicateAgent.displayLabel, "Operator")
    }

    func testCreateLocalShellProfileUsesProfileDirectory() throws {
        let profileDirectory = temporaryConfigDirectory
            .appendingPathComponent("profile-projects", isDirectory: true)
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        let profile = SessionProfile(
            label: "Shell",
            connection: .local,
            command: "/bin/zsh",
            directory: profileDirectory.path
        )

        let channel = try manager.createChannel(from: profile)
        let shell = channel as? ShellChannelController

        XCTAssertEqual(shell?.workingDirectory, profileDirectory.path)
        XCTAssertEqual(channel.displayLabel, profileDirectory.lastPathComponent)
    }

    func testCreateLocalShellProfileUsesInjectedBrokerBackedShellCoordinator() {
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )
        let profile = SessionProfile(
            label: "Project Shell",
            connection: .local,
            command: "/bin/zsh",
            directory: "/tmp/channel-manager-broker"
        )

        let channel = try! manager.createChannel(from: profile)
        channel.activate()
        defer { channel.deactivate() }

        XCTAssertEqual(recordingCoordinator.startCalls.count, 1)
        let call = recordingCoordinator.startCalls[0]
        XCTAssertEqual(call.channelType, .shell)
        XCTAssertEqual(call.label, "Project Shell")
        XCTAssertEqual(call.request.command, "/bin/zsh")
        XCTAssertEqual(call.request.workingDirectory, "/tmp/channel-manager-broker")
        XCTAssertEqual(call.request.environmentProfile, .shell)
    }

    func testInvalidMCPProfileDoesNotCreateFallbackChannel() {
        let profile = SessionProfile(
            label: "Broken MCP",
            connection: .mcp,
            command: "",
            directory: ""
        )

        XCTAssertThrowsError(try manager.createChannel(from: profile)) { error in
            XCTAssertEqual(error as? SessionProfileLaunchError, .invalidMCPEndpoint(label: "Broken MCP"))
        }
        XCTAssertTrue(manager.allChannels().isEmpty)
    }

    func testInvalidAgentChatProfileDoesNotCreateFallbackChannel() {
        let profile = SessionProfile(
            label: "Broken Chat",
            connection: .agentChat,
            command: "",
            directory: ""
        )

        XCTAssertThrowsError(try manager.createChannel(from: profile)) { error in
            XCTAssertEqual(error as? SessionProfileLaunchError, .invalidAgentChatAPIURL(label: "Broken Chat"))
        }
        XCTAssertTrue(manager.allChannels().isEmpty)
    }

    func testMalformedAndUnsupportedExternalProfileURLsDoNotCreateChannels() {
        let profiles = [
            SessionProfile(
                label: "Malformed MCP",
                connection: .mcp,
                command: "",
                directory: "",
                endpoint: "not a URL"
            ),
            SessionProfile(
                label: "Unsupported MCP",
                connection: .mcp,
                command: "",
                directory: "",
                endpoint: "file:///tmp/mcp.sock"
            ),
            SessionProfile(
                label: "Malformed Chat",
                connection: .agentChat,
                command: "",
                directory: "",
                apiURL: "https://"
            ),
            SessionProfile(
                label: "Unsupported Chat",
                connection: .agentChat,
                command: "",
                directory: "",
                apiURL: "ftp://chat.example.com"
            ),
            SessionProfile(
                label: "Malformed MCP Percent Escape",
                connection: .mcp,
                command: "",
                directory: "",
                endpoint: "https://mcp.example.com/%zz"
            ),
            SessionProfile(
                label: "Truncated Chat Percent Escape",
                connection: .agentChat,
                command: "",
                directory: "",
                apiURL: "https://chat.example.com/%2"
            ),
        ]

        for profile in profiles {
            XCTAssertThrowsError(try manager.createChannel(from: profile), profile.label)
        }
        XCTAssertTrue(manager.allChannels().isEmpty)
    }

    func testSessionLauncherFailureDoesNotActivateSwitchOrRecordRecentSession() throws {
        let profile = SessionProfile(
            label: "Group Chat",
            connection: .agentChat,
            command: "",
            directory: ""
        )
        var config = configService.load()
        config.sessionProfiles = [profile]
        XCTAssertTrue(configService.save(config))

        let discoveryService = ProjectDiscoveryService(configService: configService)
        let profileManager = SessionProfileManager(
            configService: configService,
            discoveryService: discoveryService
        )
        let windowController = MainWindowController(
            channelManager: manager,
            configService: configService
        )
        windowController.setProfileManager(profileManager)
        var presentedError: Error?
        windowController.sessionLaunchErrorPresenter = { error, _ in
            presentedError = error
        }

        windowController.sessionLauncher(
            windowController.sessionLauncherForTesting,
            didSelectProfile: profile
        )

        XCTAssertEqual(
            presentedError as? SessionProfileLaunchError,
            .invalidAgentChatAPIURL(label: "Group Chat")
        )
        XCTAssertTrue(manager.allChannels().isEmpty)
        XCTAssertNil(windowController.activeChannelId)
        XCTAssertEqual(configService.load().recentSessions ?? [], [])
    }

    func testValidExternalProfilesCreateRequestedChannelTypes() throws {
        let mcp = try manager.createChannel(from: SessionProfile(
            label: "MCP",
            connection: .mcp,
            command: "",
            directory: "",
            endpoint: "http://127.0.0.1:8765"
        ))
        let chat = try manager.createChannel(from: SessionProfile(
            label: "Chat",
            connection: .agentChat,
            command: "",
            directory: "",
            apiURL: "http://127.0.0.1:8766"
        ))

        XCTAssertEqual(mcp.channelType, .mcp)
        XCTAssertEqual(chat.channelType, .groupChat)
    }

    func testBrokerBackedShellSessionToRestoreMatchesShellRecordByLastAttachedChannel() {
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007101")!
        let expectedSessionID = BrokerSessionID(rawValue: "matching-shell-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "other-channel-session"),
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: UUID()
            ),
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "matching-agent-session"),
                channelType: .agentDirect,
                label: nil,
                command: "claude",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.brokerBackedShellSessionToRestore(for: channelID)

        XCTAssertEqual(match?.id, expectedSessionID)
    }

    func testBrokerBackedShellSessionToRestorePrefersPersistedBrokerSessionID() {
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007201")!
        let expectedSessionID = BrokerSessionID(rawValue: "persisted-broker-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "stale-last-attached-session"),
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: nil
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.brokerBackedShellSessionToRestore(
            for: channelID,
            brokerSessionID: expectedSessionID
        )

        XCTAssertEqual(match?.id, expectedSessionID)
    }

    func testBrokerBackedShellSessionToRestorePreservesPendingCreatingIdentity() {
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007202")!
        let expectedSessionID = BrokerSessionID(rawValue: "pending-creating-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .creating,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.brokerBackedShellSessionToRestore(
            for: channelID,
            brokerSessionID: expectedSessionID
        )

        XCTAssertEqual(match?.id, expectedSessionID)
        XCTAssertEqual(match?.lifecycle, .creating)
    }

    func testBrokerBackedAgentSessionToRestorePrefersPersistedBrokerSessionID() {
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007301")!
        let expectedSessionID = BrokerSessionID(rawValue: "persisted-agent-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "shell-session-not-agent"),
                channelType: .shell,
                label: "Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "stale-last-attached-agent-session"),
                channelType: .agentDirect,
                label: "Claude",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/agent-old",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .agentDirect,
                label: "Claude",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/agent-current",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.brokerBackedAgentSessionToRestore(
            for: channelID,
            channelType: .agentDirect,
            brokerSessionID: expectedSessionID
        )

        XCTAssertEqual(match?.id, expectedSessionID)
        XCTAssertEqual(match?.workingDirectory, "/tmp/agent-current")
    }

    func testBrokerBackedAgentSessionToRestoreMatchesAgentRecordByLastAttachedChannel() {
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007302")!
        let expectedSessionID = BrokerSessionID(rawValue: "matching-api-agent-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "wrong-agent-kind"),
                channelType: .agentDirect,
                label: "Claude OAuth",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/oauth-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: channelID
            ),
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .agentAPI,
                label: "Claude API",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/api-agent",
                environmentProfile: .agentAPI,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: channelID
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.brokerBackedAgentSessionToRestore(
            for: channelID,
            channelType: .agentAPI
        )

        XCTAssertEqual(match?.id, expectedSessionID)
        XCTAssertEqual(match?.channelType, .agentAPI)
    }

    func testFirstUnmatchedBrokerBackedShellSessionToRestoreFindsCrashSurvivingShellWithoutSavedChannel() {
        let expectedSessionID = BrokerSessionID(rawValue: "crash-surviving-shell-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "agent-session-not-shell"),
                channelType: .agentDirect,
                label: "Agent",
                command: "claude",
                arguments: [],
                workingDirectory: "/tmp",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: expectedSessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/recovered",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let match = manager.firstUnmatchedBrokerBackedShellSessionToRestore()

        XCTAssertEqual(match?.id, expectedSessionID)
        XCTAssertEqual(match?.label, "Recovered Shell")
        XCTAssertEqual(match?.workingDirectory, "/tmp/recovered")
    }

    func testUnmatchedBrokerBackedSessionsToRestoreExcludesAlreadyRestoredTabs() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerUnmatchedBrokerFilterTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let persistedBrokerSessionID = BrokerSessionID(rawValue: "persisted-shell-session")
        let attachedChannelID = UUID(uuidString: "00000000-0000-0000-0000-000000007401")!
        let expectedShellSessionID = BrokerSessionID(rawValue: "unmatched-shell-session")
        let expectedAgentSessionID = BrokerSessionID(rawValue: "unmatched-agent-session")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: persistedBrokerSessionID,
                channelType: .shell,
                label: "Persisted Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/persisted",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "attached-restored-shell-session"),
                channelType: .shell,
                label: "Attached Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/attached",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: attachedChannelID
            ),
            BrokerSessionRecord(
                id: expectedShellSessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/recovered-shell",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 3),
                updatedAt: Date(timeIntervalSince1970: 3),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: expectedAgentSessionID,
                channelType: .agentDirect,
                label: "Recovered Agent",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/recovered-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 4),
                updatedAt: Date(timeIntervalSince1970: 4),
                lastAttachedChannelID: nil
            ),
        ]
        let configService = ConfigService(configDir: tempDirectory)
        var config = configService.load()
        config.channels = [
            ChannelMetadata(
                id: UUID(),
                type: .shell,
                role: "Persisted Shell",
                brokerSessionID: persistedBrokerSessionID
            )
        ]
        configService.save(config)
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )
        manager.restoreState { metadata in
            ShellChannelController(
                id: attachedChannelID,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil)
            )
        }

        let matches = manager.unmatchedBrokerBackedSessionsToRestore()

        XCTAssertEqual(matches.map(\.id), [expectedShellSessionID, expectedAgentSessionID])
    }

    /// #7378 — crash/unmatched recovery must not surface a session the broker has
    /// already marked stale. That process is gone, so a "recovered" tab for it is
    /// only a dead tab; whatever owns the identity reports its own recreate
    /// guidance through the saved-tab path.
    func testUnmatchedBrokerRecoverySkipsStaleRecordsAndKeepsLiveOnes() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerUnmatchedStaleFilterTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory.appendingPathComponent("config"))
        let coordinator = RecordingBrokerSessionCoordinator()
        let staleSessionID = BrokerSessionID(rawValue: "unmatched-stale-session")
        let liveSessionID = BrokerSessionID(rawValue: "unmatched-live-session")
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: staleSessionID,
                channelType: .shell,
                label: "Dead Shell",
                command: "/bin/zsh",
                arguments: ["--login"],
                workingDirectory: "/tmp/unmatched-dead-shell",
                environmentProfile: .shell,
                lifecycle: .stale,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: liveSessionID,
                channelType: .shell,
                label: "Live Shell",
                command: "/bin/zsh",
                arguments: ["--login"],
                workingDirectory: "/tmp/unmatched-live-shell",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 3),
                updatedAt: Date(timeIntervalSince1970: 4),
                lastAttachedChannelID: nil
            ),
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )

        XCTAssertEqual(
            manager.unmatchedBrokerBackedSessionsToRestore().map(\.id),
            [liveSessionID],
            "A session the broker already marked stale is not a crash survivor"
        )
        XCTAssertEqual(
            manager.firstUnmatchedBrokerBackedShellSessionToRestore()?.id,
            liveSessionID,
            "The default-shell fallback must not adopt a dead session"
        )

        let restoredCount = manager.restoreUnmatchedBrokerBackedSessions { _ in MockChannelController() }

        XCTAssertEqual(restoredCount, 1, "Only the live survivor may become a recovered tab")
        XCTAssertEqual(manager.count, 1)
        XCTAssertEqual(
            configService.load().channels.map(\.brokerSessionID),
            [liveSessionID],
            "A stale record must not be persisted as a recovered tab"
        )
    }

    func testRestoreUnmatchedBrokerBackedSessionsCreatesDurableTabsAndPersistsThem() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerUnmatchedBrokerRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let shellSessionID = BrokerSessionID(rawValue: "unmatched-shell-to-restore")
        let agentSessionID = BrokerSessionID(rawValue: "unmatched-agent-to-restore")
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        recordingCoordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: shellSessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/recovered-shell-tab",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: agentSessionID,
                channelType: .agentDirect,
                label: "Recovered Agent",
                command: "/usr/bin/env",
                arguments: ["codex"],
                workingDirectory: "/tmp/recovered-agent-tab",
                environmentProfile: .agentOAuth,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
        ]
        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: recordingCoordinator
        )

        let restoredCount = manager.restoreUnmatchedBrokerBackedSessions { metadata in
            switch metadata.type {
            case .shell:
                return ShellChannelController(
                    id: metadata.id,
                    instanceNumber: metadata.instanceNumber,
                    label: metadata.role,
                    workingDirectory: metadata.workingDirectory,
                    terminal: StubTerminalProcess(brokerOwnedSessionID: metadata.brokerSessionID)
                )
            case .agentDirect:
                return AgentChannelController(
                    id: metadata.id,
                    authType: .oauth,
                    workingDirectory: metadata.workingDirectory.map(URL.init(fileURLWithPath:)),
                    userLabel: metadata.role,
                    instanceNumber: metadata.instanceNumber,
                    command: metadata.command ?? "claude",
                    terminal: StubTerminalProcess(brokerOwnedSessionID: metadata.brokerSessionID)
                )
            default:
                return nil
            }
        }

        XCTAssertEqual(restoredCount, 2)
        XCTAssertEqual(manager.allChannels().map(\.channelType), [.shell, .agentDirect])
        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.map(\.brokerSessionID), [shellSessionID, agentSessionID])
        XCTAssertEqual(savedChannels.map(\.workingDirectory), ["/tmp/recovered-shell-tab", "/tmp/recovered-agent-tab"])
        XCTAssertEqual(savedChannels[1].command, "codex")
    }

    func testUnmatchedAgentRecoveryOnlyUnwrapsTheGeneratedLaunchWrapper() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerRecoveredAgentCommandTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "recovered-bash-wrapper"),
                channelType: .agentDirect,
                label: "Bash Agent",
                command: "/bin/bash",
                arguments: ["-lc", "exec claude --resume"],
                workingDirectory: "/tmp/bash-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "recovered-generated-zsh-wrapper"),
                channelType: .agentDirect,
                label: "Generated Agent",
                command: "/bin/zsh",
                arguments: ["-lc", "exec claude --resume"],
                workingDirectory: "/tmp/generated-agent",
                environmentProfile: .agentOAuth,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 3),
                updatedAt: Date(timeIntervalSince1970: 4),
                lastAttachedChannelID: nil
            ),
        ]
        let manager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        var recoveredCommands: [String] = []

        let restoredCount = manager.restoreUnmatchedBrokerBackedSessions { metadata in
            recoveredCommands.append(metadata.command ?? "")
            return MockChannelController(
                id: metadata.id,
                type: metadata.type,
                label: metadata.role,
                instanceNumber: metadata.instanceNumber,
                state: .active
            )
        }

        XCTAssertEqual(restoredCount, 2)
        XCTAssertEqual(recoveredCommands, [
            "/bin/bash -lc 'exec claude --resume'",
            "claude --resume",
        ])
    }

    func testUnmatchedAgentRecoveryAndDuplicationPreserveLiteralWords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let fixtures: [(String, [String], String, Bool)] = [
            ("/usr/bin/env", ["claude --resume"], "/usr/bin/env 'claude --resume'", false),
            ("/usr/bin/env", [""], "/usr/bin/env ''", false),
            ("/opt/claude --resume", [], "'/opt/claude --resume'", false),
            ("/usr/bin/env", ["/bin/sh", "", "a'\u{301}b", "$HOME"], "/usr/bin/env /bin/sh '' 'a'\\''\u{301}b' '$HOME'", false),
            ("/usr/bin/env", ["claude"], "claude", true),
            ("/bin/zsh", ["-lc", "exec claude --resume"], "claude --resume", true),
            ("/bin/zsh", ["-lc", "exec \u{301}bin/claude --resume"], "\u{301}bin/claude --resume", true),
        ]
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = fixtures.enumerated().map { index, fixture in
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "literal-\(index)"), channelType: .agentDirect, label: "Agent",
                command: fixture.0, arguments: fixture.1, workingDirectory: directory.path,
                environmentProfile: .agentOAuth, lifecycle: .running, exitCode: nil,
                createdAt: Date(), updatedAt: Date(), lastAttachedChannelID: nil
            )
        }
        let manager = ChannelManager(configService: ConfigService(configDir: directory), brokerBackedShellCoordinator: coordinator)
        var ids: [UUID] = []
        let count = manager.restoreUnmatchedBrokerBackedSessions { metadata in
            ids.append(metadata.id)
            return AgentChannelController(
                id: metadata.id, authType: .oauth, workingDirectory: directory, userLabel: metadata.role,
                instanceNumber: metadata.instanceNumber, command: metadata.command ?? "", terminal: MockTerminalProcess()
            )
        }
        XCTAssertEqual(count, fixtures.count)
        for (id, (executable, args, expected, eligible)) in zip(ids, fixtures) {
            let copy = try XCTUnwrap(manager.duplicateChannel(id: id) as? AgentChannelController)
            let command = copy.persistedCommand
            XCTAssertEqual(copy.isBridgeDeliveryEligible, eligible, command)
            XCTAssertEqual(Array(command.utf8), Array(expected.utf8), expected)
            guard command.utf8.elementsEqual(expected.utf8) else { continue }
            let launch = AgentChannelController.launchInvocation(for: command)
            XCTAssertEqual(SessionProfile.isBridgeEligibleAgentLaunch(command: launch.executable, arguments: launch.args), eligible)
            if eligible {
                XCTAssertEqual(launch.executable, executable)
                XCTAssertEqual(launch.args, args)
            } else {
                // Inspect only the known fixture words; never run the recovered program.
                XCTAssertEqual(launch.args, ["-lc", "exec \(expected)"])
                let output = try await ProjectDiscoveryService.listDirectories(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "printf '%s\\0' \(command)"], timeout: 2
                )
                let expectedWords = ([executable] + args).joined(separator: "\0") + "\0"
                XCTAssertEqual(output.map { Array($0.utf8) }, [Array(expectedWords.utf8)])
            }
        }
    }

    func testPartialUnmatchedBrokerRestorePreservesSkippedSurvivorForNextLaunch() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerPartialUnmatchedRestoreTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let shellSessionID = BrokerSessionID(rawValue: "partial-unmatched-shell")
        let agentSessionID = BrokerSessionID(rawValue: "partial-unmatched-agent")
        let laterShellSessionID = BrokerSessionID(rawValue: "partial-unmatched-later-shell")
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: shellSessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/partial-unmatched-shell",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: agentSessionID,
                channelType: .agentAPI,
                label: "Recovered API Agent",
                command: "/usr/bin/env",
                arguments: ["claude"],
                workingDirectory: "/tmp/partial-unmatched-agent",
                environmentProfile: .agentAPI,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 2),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            ),
            BrokerSessionRecord(
                id: laterShellSessionID,
                channelType: .shell,
                label: "Later Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/partial-unmatched-later-shell",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 3),
                updatedAt: Date(timeIntervalSince1970: 3),
                lastAttachedChannelID: nil
            ),
        ]
        let configService = ConfigService(configDir: tempDirectory)
        var initialConfig = configService.load()
        initialConfig.channels = [
            ChannelMetadata(id: UUID(), type: .shell, role: "Closed Shell", closeTombstone: true),
            ChannelMetadata(id: UUID(), type: .mcp, role: "Saved MCP"),
        ]
        XCTAssertTrue(configService.save(initialConfig))
        let firstManager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )
        firstManager.restoreState { metadata in
            MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        var firstRecoveredChannelID: UUID?
        XCTAssertEqual(firstManager.restoreUnmatchedBrokerBackedSessions { metadata in
            guard metadata.type == .shell else { return nil }
            if metadata.brokerSessionID == shellSessionID {
                firstRecoveredChannelID = metadata.id
            }
            return MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }, 2)
        XCTAssertEqual(
            configService.load().channels.map(\.brokerSessionID),
            [nil, shellSessionID, agentSessionID, laterShellSessionID]
        )
        XCTAssertEqual(firstManager.restoreUnmatchedBrokerBackedSessions { _ in
            XCTFail("A deferred survivor must not be rediscovered during the same launch")
            return nil
        }, 0)

        firstManager.closeChannel(id: try XCTUnwrap(firstRecoveredChannelID))
        XCTAssertEqual(
            configService.load().channels.map(\.brokerSessionID),
            [nil, agentSessionID, laterShellSessionID]
        )
        coordinator.reattachableSessionRecords.removeAll { $0.id == shellSessionID }

        let secondManager = ChannelManager(
            configService: ConfigService(configDir: tempDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        secondManager.restoreState { metadata in
            MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertEqual(secondManager.allChannels().map(\.channelType), [.mcp, .agentAPI, .shell])
        XCTAssertEqual(secondManager.restoreUnmatchedBrokerBackedSessions { _ in
            XCTFail("Saved survivors must not restore as duplicate unmatched tabs")
            return nil
        }, 0)
    }

    func testSaveStateDoesNotResurrectRetiredRestoredBrokerIdentity() throws {
        let sessionID = BrokerSessionID(rawValue: "completed-restored-shell")
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: sessionID,
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/recovered-completed-shell",
                environmentProfile: .shell,
                lifecycle: .exited,
                exitCode: 9,
                requestedExitCode: 0,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            )
        ]
        let terminal = MockTerminalProcess()
        terminal.brokerOwnedSessionID = sessionID
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )

        XCTAssertEqual(manager.restoreUnmatchedBrokerBackedSessions { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                workingDirectory: metadata.workingDirectory,
                terminal: terminal
            )
        }, 1)
        let controller = try XCTUnwrap(manager.allChannels().first as? ShellChannelController)
        controller.activate()

        terminal.brokerOwnedSessionID = nil
        terminal.reportSessionFailure(
            kind: .failed,
            description: "exitCodeMismatch(expected: 0, observed: 9)"
        )
        terminal.reportTermination(exitCode: 9)
        manager.saveState()

        let saved = try XCTUnwrap(configService.load().channels.first)
        XCTAssertNil(saved.brokerSessionID)
        XCTAssertEqual(saved.persistentState?.kind, .error)
        XCTAssertTrue(saved.persistentState?.reason?.contains("exitCodeMismatch") == true)
    }

    func testRestoreUnmatchedBrokerSessionsAssignsAndPersistsStableInstanceNumbers() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerUnmatchedBrokerNumberingTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = (1...2).map { index in
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "recovered-shell-\(index)"),
                channelType: .shell,
                label: "Recovered Shell",
                command: "/bin/zsh",
                arguments: [],
                workingDirectory: "/tmp/recovered-shell-\(index)",
                environmentProfile: .shell,
                lifecycle: .running,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                updatedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                lastAttachedChannelID: nil
            )
        }
        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )
        var recoveredMetadata: [ChannelMetadata] = []

        XCTAssertEqual(manager.restoreUnmatchedBrokerBackedSessions { metadata in
            recoveredMetadata.append(metadata)
            return MockChannelController(
                id: metadata.id,
                type: metadata.type,
                label: metadata.role,
                instanceNumber: metadata.instanceNumber
            )
        }, 2)

        XCTAssertEqual(recoveredMetadata.map(\.instanceNumber), [nil, 2])
        XCTAssertEqual(manager.allChannels().map(\.instanceNumber), [nil, 2])
        XCTAssertEqual(configService.load().channels.map(\.instanceNumber), [nil, 2])
    }

    func testSavedBrokerBackedAgentRestoresAndReattachesAcrossManagerRelaunch() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerAgentRelaunchTests-")
            .appendingPathComponent(UUID().uuidString)
        let configDirectory = tempDirectory.appendingPathComponent("config")
        let registryDirectory = tempDirectory.appendingPathComponent("registry")
        try FileManager.default.createDirectory(at: registryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let registry = BrokerSessionRegistry(fileURL: registryDirectory.appendingPathComponent("sessions.json"))
        let coordinator = BrokerSessionCoordinator(
            registry: registry,
            runtime: NativePTYBrokerSessionRuntime(),
            now: { Date(timeIntervalSince1970: 7_400) }
        )
        let firstConfig = ConfigService(configDir: configDirectory)
        let firstManager = ChannelManager(
            configService: firstConfig,
            brokerBackedShellCoordinator: coordinator
        )
        let profile = SessionProfile(
            label: "Crash Agent",
            connection: .local,
            command: "/bin/cat",
            directory: tempDirectory.path
        )
        let original = try firstManager.createChannel(from: profile)
        original.activate()
        guard let originalAgent = original as? AgentChannelController,
              let brokerSessionID = originalAgent.brokerSessionID else {
            return XCTFail("Broker-backed agent did not expose a broker session id")
        }
        defer { _ = try? coordinator.markErrored(brokerSessionID) }

        firstManager.saveState()
        let detachedExpectation = expectation(description: "original manager detached broker channels")
        firstManager.detachAllChannelsForAppTermination { _ in detachedExpectation.fulfill() }
        wait(for: [detachedExpectation], timeout: 1)

        let detachedRecords = try registry.load()
        XCTAssertEqual(detachedRecords.count, 1)
        let detachedRecord = try XCTUnwrap(detachedRecords.first)
        XCTAssertEqual(detachedRecord.id, brokerSessionID)
        XCTAssertEqual(detachedRecord.lifecycle, .detached)
        XCTAssertNil(detachedRecord.lastAttachedChannelID)

        let secondManager = ChannelManager(
            configService: ConfigService(configDir: configDirectory),
            brokerBackedShellCoordinator: coordinator
        )
        secondManager.restoreState { metadata in
            guard metadata.type == .agentDirect else { return nil }
            let brokerSession = secondManager.brokerBackedAgentSessionToRestore(
                for: metadata.id,
                channelType: .agentDirect,
                brokerSessionID: metadata.brokerSessionID
            )
            return AgentChannelController.brokerBacked(
                id: metadata.id,
                authType: .oauth,
                workingDirectory: metadata.workingDirectory.map(URL.init(fileURLWithPath:)),
                userLabel: metadata.role,
                instanceNumber: metadata.instanceNumber,
                command: metadata.command ?? "claude",
                existingBrokerSessionID: brokerSession?.id,
                coordinator: coordinator
            )
        }
        let restoredChannels = secondManager.allChannels()
        XCTAssertEqual(restoredChannels.count, 1)
        let restored = restoredChannels.first as? AgentChannelController
        restored?.activate()
        let reattachDeadline = Date().addingTimeInterval(1)
        while restored?.brokerSessionID != brokerSessionID, Date() < reattachDeadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(restored?.brokerSessionID, brokerSessionID)
        let reattachedRecords = try registry.load()
        XCTAssertEqual(reattachedRecords.count, 1)
        let reattachedRecord = try XCTUnwrap(reattachedRecords.first)
        XCTAssertEqual(reattachedRecord.id, brokerSessionID)
        XCTAssertEqual(reattachedRecord.lifecycle, .running)
        XCTAssertEqual(reattachedRecord.lastAttachedChannelID, original.channelId)
        XCTAssertEqual(reattachedRecord.command, "/bin/cat")
        XCTAssertEqual(reattachedRecord.workingDirectory, tempDirectory.path)
    }

    // MARK: - Channel Lookup

    func testChannelForIdReturnsCorrectChannel() {
        let channel = createMockChannel(type: .shell, role: "Shell")
        let found = manager.channel(for: channel.channelId)
        XCTAssertEqual(found?.channelId, channel.channelId)
    }

    func testChannelForUnknownIdReturnsNil() {
        XCTAssertNil(manager.channel(for: UUID()))
    }

    // MARK: - Close Channel

    func testCloseChannelRetainsControllerUntilDeferredTeardownCompletes() {
        var channel: MockChannelController? = createMockChannel(type: .shell, role: "Retained") as? MockChannelController
        channel?.defersDeactivationCompletion = true
        weak let retainedChannel = channel
        let channelID = channel!.channelId

        manager.closeChannel(id: channelID)
        channel = nil

        XCTAssertNil(manager.channel(for: channelID))
        XCTAssertNotNil(retainedChannel)
        retainedChannel?.finishDeactivation()
        XCTAssertNil(retainedChannel)
    }

    func testCloseCompletionWaitsForDurableRemoval() {
        let channel = createMockChannel(type: .shell, role: "Acknowledged Close") as! MockChannelController
        channel.defersDeactivationCompletion = true
        var outcomes: [TerminalCleanupOutcome] = []

        manager.closeChannel(id: channel.channelId) { outcomes.append($0) }

        XCTAssertTrue(outcomes.isEmpty)
        channel.finishDeactivation()

        XCTAssertEqual(outcomes, [.completed])
        XCTAssertTrue(configService.load().channels.isEmpty)
    }

    func testSSHCloseFailurePersistsIdentityUntilRestoredCleanupSucceeds() throws {
        let coordinator = RecordingBrokerSessionCoordinator()
        let firstManager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: coordinator
        )
        let profile = SessionProfile(
            label: "Remote",
            connection: .ssh,
            command: "zsh",
            directory: "~",
            host: "remote.example",
            user: "erik"
        )
        let channel = firstManager.createChannel(
            type: .ssh,
            role: profile.label,
            workingDirectory: nil
        ) { id, _, _, instanceNumber, _ in
            SSHChannelController(
                id: id,
                profile: profile,
                instanceNumber: instanceNumber,
                terminal: MockTerminalProcess(),
                brokerSessionCoordinator: coordinator
            )
        } as! SSHChannelController
        channel.activate()
        let sessionID = try XCTUnwrap(channel.brokerSessionID)
        coordinator.detachError = NSError(domain: "ssh-close", code: 1)

        firstManager.closeChannel(id: channel.channelId)

        let failedClose = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(failedClose.brokerSessionID, sessionID)
        XCTAssertEqual(failedClose.closeTombstone, true)

        let secondManager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: coordinator
        )
        let secondDelegate = AppDelegate()
        secondDelegate.channelManagerRef = secondManager
        secondManager.restoreState { secondDelegate.createChannelFromMetadata($0) }
        XCTAssertEqual(configService.load().channels.first?.brokerSessionID, sessionID)

        coordinator.detachError = nil
        let thirdManager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: coordinator
        )
        let thirdDelegate = AppDelegate()
        thirdDelegate.channelManagerRef = thirdManager
        thirdManager.restoreState { thirdDelegate.createChannelFromMetadata($0) }

        XCTAssertTrue(configService.load().channels.isEmpty)
        XCTAssertEqual(coordinator.detachCalls, [sessionID, sessionID, sessionID])
    }

    func testCloseChannelPersistsRetirementAuthorityPublishedByTeardown() throws {
        let sessionID = BrokerSessionID(rawValue: "closing-pending-retirement")
        let pending = BrokerExitedOutputRetirement(
            sessionID: sessionID,
            outputFailureDescription: "outputAcknowledgementFailed; retirementFailed",
            outputFailureKind: .failed,
            observedExitCode: 9
        )
        let terminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        terminal.defersDetachCompletion = true
        let channel = manager.createChannel(
            type: .shell,
            role: "Closing",
            workingDirectory: nil
        ) { id, _, label, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: label,
                terminal: terminal
            )
        }
        channel.activate()

        manager.closeChannel(id: channel.channelId)

        XCTAssertNil(manager.channel(for: channel.channelId))
        XCTAssertEqual(manager.count, 0)
        XCTAssertEqual(configService.load().channels.count, 0)
        terminal.finishDetach(with: pending)
        let saved = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(saved.id, channel.channelId)
        XCTAssertEqual(saved.brokerSessionID, sessionID)
        XCTAssertEqual(saved.pendingExitedOutputRetirement, pending)
        XCTAssertEqual(saved.closeTombstone, true)
    }

    func testAppTerminationWaitsForClosingChannelTeardown() throws {
        let sessionID = BrokerSessionID(rawValue: "closing-quit-barrier")
        let pending = BrokerExitedOutputRetirement(
            sessionID: sessionID,
            outputFailureDescription: "retirement failed during close",
            outputFailureKind: .failed,
            observedExitCode: 4
        )
        let terminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        terminal.defersDetachCompletion = true
        let channel = manager.createChannel(type: .shell, role: "Closing", workingDirectory: nil) {
            id, _, label, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: label,
                terminal: terminal
            )
        }
        channel.activate()
        manager.closeChannel(id: channel.channelId)
        var quitBarrierCompleted = false

        manager.detachAllChannelsForAppTermination { _ in
            quitBarrierCompleted = true
        }

        XCTAssertFalse(quitBarrierCompleted)
        terminal.finishDetach(with: pending)
        XCTAssertTrue(quitBarrierCompleted)
        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).closeTombstone, true)
    }

    func testSynchronousRestoredTombstoneCleanupDoesNotDropLaterSavedTabs() throws {
        let tombstoneID = UUID()
        let visibleID = UUID()
        var config = configService.load()
        config.channels = [
            ChannelMetadata(
                id: tombstoneID,
                type: .shell,
                role: "Closed Shell",
                closeTombstone: true
            ),
            ChannelMetadata(
                id: visibleID,
                type: .shell,
                role: "Visible Shell"
            )
        ]
        XCTAssertTrue(configService.save(config))
        let restoredManager = ChannelManager(configService: configService)

        restoredManager.restoreState { metadata in
            MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertEqual(restoredManager.allChannels().map(\.channelId), [visibleID])
        XCTAssertEqual(configService.load().channels.map(\.id), [visibleID])
    }

    func testRestoredCloseTombstoneStaysHiddenAndRemovesItselfAfterCleanup() throws {
        let id = UUID()
        let sessionID = BrokerSessionID(rawValue: "restored-close-tombstone")
        let pending = BrokerExitedOutputRetirement(
            sessionID: sessionID,
            outputFailureDescription: "retry retirement after relaunch",
            outputFailureKind: .failed,
            observedExitCode: 6
        )
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: id,
            type: .shell,
            role: "Closed Shell",
            brokerSessionID: sessionID,
            pendingExitedOutputRetirement: pending,
            closeTombstone: true
        )]
        XCTAssertTrue(configService.save(config))
        let restoredTerminal = StubTerminalProcess(
            brokerOwnedSessionID: sessionID,
            pendingExitedOutputRetirement: pending
        )
        restoredTerminal.defersDetachCompletion = true
        restoredTerminal.defersStartCompletion = true
        let restoredManager = ChannelManager(configService: configService)

        restoredManager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                terminal: restoredTerminal
            )
        }

        XCTAssertEqual(restoredManager.count, 0)
        XCTAssertTrue(restoredManager.allChannels().isEmpty)
        XCTAssertNil(restoredManager.channel(for: id))
        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).closeTombstone, true)
        XCTAssertEqual(restoredTerminal.startCallCount, 1)
        XCTAssertEqual(restoredTerminal.detachCallCount, 0, "Cleanup must wait for asynchronous reattach to commit")

        restoredTerminal.finishStart()
        XCTAssertEqual(restoredTerminal.detachCallCount, 1)
        restoredTerminal.finishDetach(with: nil)

        XCTAssertTrue(configService.load().channels.isEmpty)
    }

    func testRestoredCloseCleanupFailureKeepsTombstoneAndSuppressesRelaunchRecovery() throws {
        let id = UUID()
        let sessionID = BrokerSessionID(rawValue: "restored-close-cleanup-failure")
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: id,
            type: .shell,
            role: "Closed Shell",
            brokerSessionID: sessionID,
            closeTombstone: true
        )]
        XCTAssertTrue(configService.save(config))
        let terminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        terminal.cleanupOutcome = .retryableFailure(TerminalSessionFailure(
            kind: .brokerHostUnavailable,
            description: "cleanup detach failed"
        ))
        let restoredManager = ChannelManager(configService: configService)

        restoredManager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                terminal: terminal
            )
        }

        XCTAssertEqual(restoredManager.count, 0)
        XCTAssertEqual(restoredManager.closePersistenceFailure, "cleanup detach failed")
        let retained = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(retained.id, id)
        XCTAssertEqual(retained.brokerSessionID, sessionID)
        XCTAssertEqual(retained.closeTombstone, true)

        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = [BrokerSessionRecord(
            id: sessionID,
            channelType: .shell,
            label: "Closed Shell",
            command: "/bin/zsh",
            arguments: [],
            workingDirectory: "/tmp",
            environmentProfile: .shell,
            lifecycle: .detached,
            exitCode: nil,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            lastAttachedChannelID: id
        )]
        let relaunchedManager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: coordinator,
            brokerBackedShellCoordinator: coordinator
        )
        let relaunchedTerminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        relaunchedTerminal.cleanupOutcome = terminal.cleanupOutcome
        relaunchedManager.restoreState { metadata in
            ShellChannelController(
                id: metadata.id,
                instanceNumber: metadata.instanceNumber,
                label: metadata.role,
                terminal: relaunchedTerminal
            )
        }

        XCTAssertTrue(relaunchedManager.allChannels().isEmpty)
        XCTAssertTrue(relaunchedManager.unmatchedBrokerBackedSessionsToRestore().isEmpty)
        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).closeTombstone, true)
    }

    func testRestoredAgentCloseCleanupFailureKeepsCredentiallessTombstone() throws {
        let id = UUID()
        let sessionID = BrokerSessionID(rawValue: "restored-agent-cleanup-failure")
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: id,
            type: .agentAPI,
            role: "Closed API Agent",
            command: "claude",
            brokerSessionID: sessionID,
            closeTombstone: true
        )]
        XCTAssertTrue(configService.save(config))
        let terminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        terminal.cleanupOutcome = .retryableFailure(TerminalSessionFailure(
            kind: .failed,
            description: "cleanup reattach failed"
        ))
        var credentialResolutionCount = 0
        let restoredManager = ChannelManager(configService: configService)

        restoredManager.restoreState { metadata in
            AgentChannelController(
                id: metadata.id,
                authType: .deferredAPIKey,
                workingDirectory: nil,
                userLabel: metadata.role,
                instanceNumber: metadata.instanceNumber,
                command: metadata.command ?? "claude",
                terminal: terminal,
                apiAuthTypeResolver: {
                    credentialResolutionCount += 1
                    throw NSError(domain: "unexpected-credential-resolution", code: 1)
                }
            )
        }

        XCTAssertEqual(credentialResolutionCount, 0)
        XCTAssertEqual(restoredManager.count, 0)
        XCTAssertEqual(restoredManager.closePersistenceFailure, "cleanup reattach failed")
        let retained = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(retained.brokerSessionID, sessionID)
        XCTAssertEqual(retained.closeTombstone, true)
    }

    func testRestoredAgentAPICloseTombstoneNeverResolvesCredentials() throws {
        let id = UUID()
        let sessionID = BrokerSessionID(rawValue: "restored-agent-api-close")
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: id,
            type: .agentAPI,
            role: "Closed API Agent",
            command: "claude",
            brokerSessionID: sessionID,
            closeTombstone: true
        )]
        XCTAssertTrue(configService.save(config))
        let terminal = StubTerminalProcess(brokerOwnedSessionID: sessionID)
        terminal.defersStartCompletion = true
        var credentialResolutionCount = 0
        let restoredManager = ChannelManager(configService: configService)

        restoredManager.restoreState { metadata in
            AgentChannelController(
                id: metadata.id,
                authType: .deferredAPIKey,
                workingDirectory: nil,
                userLabel: metadata.role,
                instanceNumber: nil,
                command: metadata.command ?? "claude",
                terminal: terminal,
                apiAuthTypeResolver: {
                    credentialResolutionCount += 1
                    throw NSError(domain: "unexpected-credential-resolution", code: 1)
                }
            )
        }

        XCTAssertEqual(credentialResolutionCount, 0)
        XCTAssertEqual(terminal.startCallCount, 1)
        XCTAssertEqual(terminal.detachCallCount, 0)
        terminal.finishStart()
        XCTAssertEqual(terminal.detachCallCount, 1)
        XCTAssertEqual(credentialResolutionCount, 0)
    }

    func testClosePersistenceFailureRetainsHiddenRemovalUntilRetrySucceeds() throws {
        let service = ControllableConfigService(configDir: temporaryConfigDirectory)
        let closeManager = ChannelManager(configService: service)
        let channel = closeManager.createChannel(type: .shell, role: "Close Save Retry", workingDirectory: nil) {
            id, type, label, instanceNumber, _ in
            MockChannelController(id: id, type: type, label: label, instanceNumber: instanceNumber)
        }
        XCTAssertTrue(closeManager.saveState())
        service.shouldFailSaves = true

        var closeOutcome: TerminalCleanupOutcome?
        closeManager.closeChannel(id: channel.channelId) { closeOutcome = $0 }

        XCTAssertEqual(closeManager.count, 0)
        XCTAssertNil(closeManager.channel(for: channel.channelId))
        XCTAssertNotNil(closeManager.closePersistenceFailure)
        XCTAssertEqual(service.load().channels.map(\.id), [channel.channelId])
        guard case .retryableFailure = closeOutcome else {
            return XCTFail("Close must report the retained persistence failure")
        }

        service.shouldFailSaves = false
        XCTAssertTrue(closeManager.saveState())
        XCTAssertNil(closeManager.closePersistenceFailure)
        XCTAssertTrue(service.load().channels.isEmpty)
    }

    func testCloseTombstoneWithoutRetirementAuthoritySuppressesUnmatchedRecovery() throws {
        let id = UUID()
        let sessionID = BrokerSessionID(rawValue: "closing-before-teardown-resolution")
        var config = configService.load()
        config.channels = [ChannelMetadata(
            id: id,
            type: .shell,
            role: "Interrupted Close",
            brokerSessionID: sessionID,
            closeTombstone: true
        )]
        XCTAssertTrue(configService.save(config))
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionRecords = [BrokerSessionRecord(
            id: sessionID,
            channelType: .shell,
            label: "Interrupted Close",
            command: "/bin/zsh",
            arguments: [],
            workingDirectory: "/tmp",
            environmentProfile: .shell,
            lifecycle: .detached,
            exitCode: nil,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            lastAttachedChannelID: id
        )]
        let restoredManager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: coordinator,
            brokerBackedShellCoordinator: coordinator
        )

        restoredManager.restoreState { metadata in
            MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertTrue(restoredManager.allChannels().isEmpty)
        XCTAssertTrue(restoredManager.unmatchedBrokerBackedSessionsToRestore().isEmpty)
    }

    func testCloseChannelRemovesFromRegistry() {
        let channel = createMockChannel(type: .shell, role: "Shell")
        manager.closeChannel(id: channel.channelId)

        XCTAssertEqual(manager.count, 0)
        XCTAssertNil(manager.channel(for: channel.channelId))
    }

    func testCloseChannelCallsDeactivate() {
        let channel = createMockChannel(type: .shell, role: "Shell") as! MockChannelController
        channel.activate()
        manager.closeChannel(id: channel.channelId)

        XCTAssertEqual(channel.deactivateCallCount, 1)
        XCTAssertEqual(channel.closeDeactivationCallCount, 1)
        XCTAssertEqual(channel.appTerminationDeactivationCallCount, 0)
    }

    func testCloseChannelRemovesFromOrder() {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .shell, role: "Shell")
        let third = createMockChannel(type: .shell, role: "Shell")

        manager.closeChannel(id: second.channelId)

        let all = manager.allChannels()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].channelId, first.channelId)
        XCTAssertEqual(all[1].channelId, third.channelId)
    }

    func testCloseNonexistentChannelIsNoOp() {
        _ = createMockChannel(type: .shell, role: "Shell")
        manager.closeChannel(id: UUID())
        XCTAssertEqual(manager.count, 1)
    }

    func testDetachAllChannelsForAppTerminationDeactivatesWithoutRemovingTabs() {
        let first = createMockChannel(type: .shell, role: "Shell") as! MockChannelController
        let second = createMockChannel(type: .agentDirect, role: "Agent") as! MockChannelController
        first.activate()
        second.activate()

        manager.detachAllChannelsForAppTermination()

        XCTAssertEqual(first.deactivateCallCount, 1)
        XCTAssertEqual(second.deactivateCallCount, 1)
        XCTAssertEqual(first.appTerminationDeactivationCallCount, 1)
        XCTAssertEqual(second.appTerminationDeactivationCallCount, 1)
        XCTAssertEqual(first.closeDeactivationCallCount, 0)
        XCTAssertEqual(second.closeDeactivationCallCount, 0)
        XCTAssertEqual(manager.count, 2)
        XCTAssertEqual(manager.allChannels().map(\.channelId), [first.channelId, second.channelId])
    }

    func testDetachAllChannelsForAppTerminationAlsoDeactivatesDisconnectedTabs() {
        let disconnected = createMockChannel(type: .shell, role: "Failed Start") as! MockChannelController

        manager.detachAllChannelsForAppTermination()

        XCTAssertEqual(disconnected.deactivateCallCount, 1)
        XCTAssertEqual(manager.allChannels().map(\.channelId), [disconnected.channelId])
    }

    func testDetachAllChannelsForAppTerminationCompletesAfterEveryChannelFinishesTeardown() {
        let immediate = createMockChannel(type: .shell, role: "Immediate") as! MockChannelController
        let deferred = createMockChannel(type: .agentDirect, role: "Deferred") as! MockChannelController
        deferred.defersDeactivationCompletion = true
        var didComplete = false

        manager.detachAllChannelsForAppTermination { _ in
            didComplete = true
        }

        XCTAssertEqual(immediate.deactivateCallCount, 1)
        XCTAssertEqual(deferred.deactivateCallCount, 1)
        XCTAssertFalse(didComplete, "App termination must remain deferred while any channel still owns teardown")

        deferred.finishDeactivation()

        XCTAssertTrue(didComplete)
    }

    func testDetachAllChannelsForAppTerminationPropagatesRetryableFailure() {
        let failure = TerminalSessionFailure(
            kind: .brokerHostUnavailable,
            description: "broker unavailable"
        )
        let failing = createMockChannel(type: .shell, role: "Failing") as! MockChannelController
        _ = createMockChannel(type: .agentDirect, role: "Successful")
        failing.appTerminationOutcome = .retryableFailure(failure)
        var outcome: TerminalCleanupOutcome?

        manager.detachAllChannelsForAppTermination { outcome = $0 }

        XCTAssertEqual(outcome, .retryableFailure(failure))
    }

    // MARK: - Close Confirmation

    func testNeedsCloseConfirmationWhenActive() {
        let channel = createMockChannel(type: .shell, role: "Shell") as! MockChannelController
        channel.activate()

        XCTAssertTrue(manager.needsCloseConfirmation(id: channel.channelId))
    }

    func testNoCloseConfirmationWhenDisconnected() {
        let channel = createMockChannel(type: .shell, role: "Shell")
        XCTAssertFalse(manager.needsCloseConfirmation(id: channel.channelId))
    }

    func testNoCloseConfirmationForUnknownId() {
        XCTAssertFalse(manager.needsCloseConfirmation(id: UUID()))
    }

    // MARK: - Unread Ordering

    func testMoveUnreadToFrontReordersChannel() {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .shell, role: "Shell")
        let third = createMockChannel(type: .shell, role: "Shell")

        manager.moveUnreadToFront(id: third.channelId)

        let all = manager.allChannels()
        XCTAssertEqual(all[0].channelId, third.channelId)
        XCTAssertEqual(all[1].channelId, first.channelId)
        XCTAssertEqual(all[2].channelId, second.channelId)
    }

    func testMoveUnreadToFrontWithAlreadyFirstIsNoOp() {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .shell, role: "Shell")

        manager.moveUnreadToFront(id: first.channelId)

        let all = manager.allChannels()
        XCTAssertEqual(all[0].channelId, first.channelId)
        XCTAssertEqual(all[1].channelId, second.channelId)
    }

    func testMoveUnreadToFrontWithUnknownIdIsNoOp() {
        _ = createMockChannel(type: .shell, role: "Shell")
        manager.moveUnreadToFront(id: UUID())
        XCTAssertEqual(manager.count, 1)
    }

    // MARK: - State Persistence

    func testSharedConfigServiceWritesOnlyToPerTestDirectory() throws {
        let channel = createMockChannel(type: .shell, role: "Shell")

        manager.saveState()

        let configURL = temporaryConfigDirectory.appendingPathComponent("config.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertEqual(configService.load().channels.map(\.id), [channel.channelId])
    }

    func testSaveAndRestoreState() {
        let channel = createMockChannel(type: .shell, role: "Shell")
        manager.saveState()

        let newManager = ChannelManager(configService: configService)
        newManager.restoreState { metadata -> (any ChannelController)? in
            return MockChannelController(
                id: metadata.id,
                type: metadata.type,
                label: metadata.role
            )
        }

        XCTAssertEqual(newManager.count, 1)
        let restored = newManager.allChannels().first
        XCTAssertEqual(restored?.channelId, channel.channelId)
    }

    func testSaveStatePersistsBrokerBackedShellSessionIDForExactRestore() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerBrokerSaveTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let brokerSessionID = BrokerSessionID(rawValue: "persisted-shell-broker-session")
        let channel = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                terminal: StubTerminalProcess(brokerOwnedSessionID: brokerSessionID)
            )
        }
        channel.activate()

        manager.saveState()

        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.count, 1)
        XCTAssertEqual(savedChannels.first?.brokerSessionID, brokerSessionID)
    }

    func testSaveStatePersistsOnlyHostConfirmedShellWorkingDirectory() throws {
        let terminal = MockTerminalProcess()
        let channel = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: NSHomeDirectory(),
                terminal: terminal
            )
        }
        channel.activate()

        terminal.userInputHandler?(Array("cd /tmp\n".utf8)[...])
        manager.saveState()

        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).workingDirectory, NSHomeDirectory())

        terminal.workingDirectoryUpdateError = CocoaError(.fileWriteNoPermission)
        terminal.hostCurrentDirectoryHandler?("file://localhost/tmp")
        manager.saveState()

        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).workingDirectory, NSHomeDirectory())

        terminal.workingDirectoryUpdateError = nil
        terminal.hostCurrentDirectoryHandler?("file://localhost/tmp")
        manager.saveState()

        XCTAssertEqual(try XCTUnwrap(configService.load().channels.first).workingDirectory, "/tmp")
    }

    func testSaveStatePersistsAgentLaunchIntentAndBrokerSessionIDForRestore() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerAgentBrokerSaveTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let recordingCoordinator = RecordingBrokerSessionCoordinator()
        let manager = ChannelManager(
            configService: configService,
            brokerSessionCoordinator: recordingCoordinator
        )
        let channel = manager.createChannel(type: .agentDirect, role: "Codex", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            AgentChannelController(
                id: id,
                authType: .oauth,
                workingDirectory: URL(fileURLWithPath: "/tmp/holoscape-agent-restore"),
                userLabel: "Codex",
                instanceNumber: instanceNumber,
                useRawLabel: true,
                command: "codex --dangerously-bypass-approvals-and-sandbox",
                terminal: StubTerminalProcess(brokerOwnedSessionID: nil),
                brokerSessionCoordinator: recordingCoordinator
            )
        }
        channel.activate()

        manager.saveState()

        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.count, 1)
        XCTAssertEqual(savedChannels.first?.workingDirectory, "/tmp/holoscape-agent-restore")
        XCTAssertEqual(savedChannels.first?.command, "codex --dangerously-bypass-approvals-and-sandbox")
        XCTAssertEqual(savedChannels.first?.useRawLabel, true)
        XCTAssertEqual(savedChannels.first?.brokerSessionID, BrokerSessionID(rawValue: "recording-channel-manager-broker-session"))
    }

    /// #7376 — an unreadable broker registry during restore must be reported, not
    /// trapped, and must not be mistaken for "the sessions are gone".
    func testAgentSessionRestoreLookupWithUnreadableRegistryReportsFailureInsteadOfTrapping() throws {
        let fixture = try CoordinatorBackedBrokerFixture()
        defer { fixture.cleanup() }
        let configService = ConfigService(configDir: fixture.directory.appendingPathComponent("config"))
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: fixture.coordinator
        )
        let sessionID = BrokerSessionID(rawValue: "unreadable-registry-session")
        try fixture.corruptRegistry()

        XCTAssertNil(
            manager.brokerBackedAgentSessionToRestore(
                for: UUID(),
                channelType: .agentDirect,
                brokerSessionID: sessionID
            )
        )
        XCTAssertNotNil(manager.brokerRegistryReadFailure, "The read failure must be surfaced, not swallowed")
        XCTAssertNil(manager.brokerBackedShellSessionToRestore(for: UUID(), brokerSessionID: sessionID))

        // A readable registry clears the reported failure again.
        try fixture.registry.save([])
        XCTAssertEqual(manager.unmatchedBrokerBackedSessionsToRestore(), [])
        XCTAssertNil(manager.brokerRegistryReadFailure, "A successful read must clear the reported failure")
    }

    func testFirstUnmatchedLookupWithUnreadableRegistryReportsFailureInsteadOfTrapping() throws {
        let fixture = try CoordinatorBackedBrokerFixture()
        defer { fixture.cleanup() }
        let configService = ConfigService(configDir: fixture.directory.appendingPathComponent("config"))
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: fixture.coordinator
        )
        try fixture.corruptRegistry()

        XCTAssertNil(manager.firstUnmatchedBrokerBackedShellSessionToRestore())
        XCTAssertNotNil(manager.brokerRegistryReadFailure)
        XCTAssertEqual(manager.unmatchedBrokerBackedSessionsToRestore(), [])
    }

    func testRestoreLookupRequiresPreparedBrokerInventoryWithoutCallingCoordinator() {
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.requiresOffMainBrokerWork = true
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: BrokerSessionID(rawValue: "must-not-load-on-main-actor"),
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: ["--login"],
                workingDirectory: "/tmp",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            )
        ]
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )

        XCTAssertNil(manager.firstUnmatchedBrokerBackedShellSessionToRestore())
        XCTAssertEqual(coordinator.reattachableSessionsCallCount, 0)
        XCTAssertNotNil(manager.brokerRegistryReadFailure)
    }

    func testPrepareBrokerRecoveryRetriesTransientInventoryFailureBeforeUsingSurvivors() async {
        let coordinator = RecordingBrokerSessionCoordinator()
        coordinator.reattachableSessionsError = BrokerSessionHostClientRuntime.ClientError.transportFailed(
            "socketTimedOut(/tmp/holoscape-broker.sock)"
        )
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: coordinator
        )

        let firstPreparationSucceeded = await manager.prepareBrokerRecovery()
        XCTAssertFalse(firstPreparationSucceeded)
        XCTAssertNotNil(manager.brokerRegistryReadFailure)
        XCTAssertEqual(coordinator.reattachableSessionsCallCount, 1)

        let survivorID = BrokerSessionID(rawValue: "survivor-after-transient-discovery-failure")
        coordinator.reattachableSessionsError = nil
        coordinator.reattachableSessionRecords = [
            BrokerSessionRecord(
                id: survivorID,
                channelType: .shell,
                label: nil,
                command: "/bin/zsh",
                arguments: ["--login"],
                workingDirectory: "/tmp/survivor",
                environmentProfile: .shell,
                lifecycle: .detached,
                exitCode: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                lastAttachedChannelID: nil
            )
        ]

        let retryPreparationSucceeded = await manager.prepareBrokerRecovery()
        XCTAssertTrue(retryPreparationSucceeded)
        XCTAssertEqual(coordinator.reattachableSessionsCallCount, 2)
        XCTAssertNil(manager.brokerRegistryReadFailure)
        XCTAssertEqual(manager.firstUnmatchedBrokerBackedShellSessionToRestore()?.id, survivorID)
    }

    func testUnmatchedBrokerRecoveryWithUnreadableRegistryRestoresNothingAndKeepsTheFile() throws {
        let fixture = try CoordinatorBackedBrokerFixture()
        defer { fixture.cleanup() }
        let configService = ConfigService(configDir: fixture.directory.appendingPathComponent("config"))
        let manager = ChannelManager(
            configService: configService,
            brokerBackedShellCoordinator: fixture.coordinator
        )
        try fixture.corruptRegistry()

        let restored = manager.restoreUnmatchedBrokerBackedSessions { _ in MockChannelController() }

        XCTAssertEqual(restored, 0, "An unreadable registry cannot be trusted to surface recovered tabs")
        XCTAssertEqual(manager.count, 0)
        XCTAssertNotNil(manager.brokerRegistryReadFailure)
        XCTAssertTrue(
            try fixture.registryFileContents().contains("not a broker session registry"),
            "A read failure must not rewrite or erase the durable session file"
        )
    }

    func testRecoverChannelRecreatesStaleBrokerSessionAndPersistsReplacementID() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerStaleBrokerRecoveryTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let terminal = MockTerminalProcess()
        terminal.startFailureDescription = "missing broker session"
        terminal.startFailureKind = .brokerSessionStale

        let channel = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/recreate-me",
                terminal: terminal
            )
        }
        channel.activate()
        manager.saveState()

        XCTAssertEqual(channel.state, .stale)
        XCTAssertEqual(channel.recoveryAction, .recreateBrokerSession)
        let staleSavedChannels = configService.load().channels
        XCTAssertEqual(staleSavedChannels.count, 1)
        XCTAssertEqual(staleSavedChannels.first?.id, channel.channelId)
        XCTAssertNil(staleSavedChannels.first?.brokerSessionID)

        let replacementID = BrokerSessionID(rawValue: "replacement-broker-session")
        terminal.startFailureDescription = nil
        terminal.startFailureKind = nil
        terminal.brokerOwnedSessionID = replacementID

        let action = manager.recoverChannel(id: channel.channelId)

        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.count, 1)
        let saved = try XCTUnwrap(savedChannels.first)
        XCTAssertEqual(action, .recreateBrokerSession)
        XCTAssertEqual(channel.state, .active)
        XCTAssertEqual(saved.id, channel.channelId)
        XCTAssertEqual(saved.brokerSessionID, replacementID)
        XCTAssertEqual(saved.workingDirectory, "/tmp/recreate-me")
    }

    func testSaveStatePersistsStaleBrokerIdentityWithoutOfferingDeadSessionForReattach() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChannelManagerStaleIdentityPersistenceTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let deadSessionID = BrokerSessionID(rawValue: "stale-identity-persistence-session")
        let configService = ConfigService(configDir: tempDirectory)
        let channelID = UUID(uuidString: "00000000-0000-0000-0000-000000007374")!
        var config = configService.load()
        config.channels = [
            ChannelMetadata(
                id: channelID,
                type: .shell,
                role: "holoscape",
                workingDirectory: "/tmp/stale-identity",
                brokerSessionID: deadSessionID
            )
        ]
        configService.save(config)

        let manager = ChannelManager(configService: configService)
        let terminal = MockTerminalProcess()
        terminal.staleBrokerSessionID = deadSessionID
        terminal.startFailureDescription = "missing broker session"
        terminal.startFailureKind = .brokerSessionStale
        manager.restoreState { metadata in
            let controller = ShellChannelController(
                id: metadata.id,
                instanceNumber: nil,
                label: "holoscape",
                workingDirectory: "/tmp/stale-identity",
                terminal: terminal
            )
            controller.activate()
            return controller
        }

        let restored = try XCTUnwrap(manager.allChannels().first as? ShellChannelController)
        XCTAssertEqual(restored.state, .stale)
        XCTAssertEqual(restored.recoveryAction, .recreateBrokerSession)

        manager.saveState()

        let saved = try XCTUnwrap(configService.load().channels.first)
        XCTAssertEqual(saved.id, channelID)
        XCTAssertNil(
            saved.brokerSessionID,
            "A stale tab must not persist a dead session as a reattachable broker handle"
        )
        XCTAssertEqual(saved.staleBrokerSessionID, deadSessionID)
    }

    func testContextMenuRecreateSessionRunsRecoveryAndPersistsReplacementID() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainWindowContextMenuStaleBrokerRecoveryTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let configService = ConfigService(configDir: tempDirectory)
        let manager = ChannelManager(configService: configService)
        let terminal = MockTerminalProcess()
        terminal.startFailureDescription = "missing broker session"
        terminal.startFailureKind = .brokerSessionStale
        let channel = manager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNumber, _ in
            ShellChannelController(
                id: id,
                instanceNumber: instanceNumber,
                label: "Shell",
                workingDirectory: "/tmp/context-menu-recreate",
                terminal: terminal
            )
        }
        channel.activate()
        manager.saveState()
        let windowController = MainWindowController(channelManager: manager, configService: configService)

        let menu = try XCTUnwrap(windowController.buildContextMenu(for: channel.channelId))
        let recreateItem = try XCTUnwrap(menu.items.first { $0.title == "Recreate Session" })
        XCTAssertTrue(recreateItem.isEnabled)
        XCTAssertEqual(recreateItem.representedObject as? UUID, channel.channelId)

        let replacementID = BrokerSessionID(rawValue: "context-menu-replacement-broker-session")
        terminal.startFailureDescription = nil
        terminal.startFailureKind = nil
        terminal.brokerOwnedSessionID = replacementID

        let recreateAction = try XCTUnwrap(recreateItem.action)
        XCTAssertTrue(NSApp.sendAction(recreateAction, to: recreateItem.target, from: recreateItem))

        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.count, 1)
        let saved = try XCTUnwrap(savedChannels.first)
        XCTAssertEqual(channel.state, .active)
        XCTAssertEqual(saved.id, channel.channelId)
        XCTAssertEqual(saved.brokerSessionID, replacementID)
        XCTAssertEqual(saved.workingDirectory, "/tmp/context-menu-recreate")
    }

    func testTerminationMutationGateDisablesContextActionsAndRejectsDirectChannelChanges() throws {
        let channel = createMockChannel(type: .shell, role: "Shell")
        let windowController = MainWindowController(channelManager: manager, configService: configService)
        windowController.setChannelMutationEnabled(false)

        let menu = try XCTUnwrap(windowController.buildContextMenu(for: channel.channelId))
        for title in ["Close", "Rename", "Duplicate", "Reconnect", "Pin", "Mute Notifications"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title })
            XCTAssertFalse(item.isEnabled, "\(title) must not mutate channels during deferred termination")
        }
        XCTAssertTrue(try XCTUnwrap(menu.items.first { $0.title == "Copy Session Info" }).isEnabled)

        windowController.createShellChannel()
        windowController.closeChannel(id: channel.channelId)

        XCTAssertEqual(manager.count, 1)
        XCTAssertNotNil(manager.channel(for: channel.channelId))
    }

    func testRestoreStateSkipsDuplicateSavedIDBeforeInvokingFactory() {
        let duplicateID = UUID(uuidString: "00000000-0000-0000-0000-000000000765")!
        let laterID = UUID(uuidString: "00000000-0000-0000-0000-000000000768")!
        var config = configService.load()
        config.channels = [
            ChannelMetadata(id: duplicateID, type: .shell, role: "First"),
            ChannelMetadata(id: duplicateID, type: .shell, role: "Duplicate"),
            ChannelMetadata(id: laterID, type: .shell, role: "Later")
        ]
        configService.save(config)

        let newManager = ChannelManager(configService: configService)
        var restoredRoles: [String] = []
        newManager.restoreState { metadata in
            restoredRoles.append(metadata.role)
            return MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertEqual(restoredRoles, ["First", "Later"])
        XCTAssertEqual(newManager.count, 2)

        XCTAssertTrue(newManager.saveState())
        var savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.map(\.role), ["First", "Duplicate", "Later"])
        XCTAssertEqual(savedChannels.map(\.id), [duplicateID, duplicateID, laterID])

        newManager.closeChannel(id: duplicateID)
        savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.map(\.role), ["Duplicate", "Later"])
        XCTAssertEqual(savedChannels.map(\.id), [duplicateID, laterID])
    }

    func testRestoreStateSkipsDuplicateBrokerSessionIDBeforeInvokingFactory() {
        let brokerSessionID = BrokerSessionID(rawValue: "duplicate-restored-broker-session")
        var config = configService.load()
        config.channels = [
            ChannelMetadata(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000766")!,
                type: .shell,
                role: "First",
                brokerSessionID: brokerSessionID
            ),
            ChannelMetadata(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000767")!,
                type: .shell,
                role: "Duplicate Broker Owner",
                brokerSessionID: brokerSessionID
            )
        ]
        configService.save(config)

        let newManager = ChannelManager(configService: configService)
        var restoredRoles: [String] = []
        newManager.restoreState { metadata in
            restoredRoles.append(metadata.role)
            return MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertEqual(restoredRoles, ["First"])
        XCTAssertEqual(newManager.count, 1)

        XCTAssertTrue(newManager.saveState())
        let savedChannels = configService.load().channels
        XCTAssertEqual(savedChannels.map(\.role), ["First", "Duplicate Broker Owner"])
        XCTAssertEqual(savedChannels.map(\.brokerSessionID), [brokerSessionID, brokerSessionID])
    }

    func testRestoreStateFailedFactoryDoesNotClaimBrokerSessionIdentity() {
        let brokerSessionID = BrokerSessionID(rawValue: "surviving-restored-broker-session")
        var config = configService.load()
        config.channels = [
            ChannelMetadata(id: UUID(), type: .shell, role: "Invalid", brokerSessionID: brokerSessionID),
            ChannelMetadata(id: UUID(), type: .shell, role: "Survivor", brokerSessionID: brokerSessionID)
        ]
        configService.save(config)

        let newManager = ChannelManager(configService: configService)
        var restoredRoles: [String] = []
        newManager.restoreState { metadata in
            restoredRoles.append(metadata.role)
            guard metadata.role == "Survivor" else { return nil }
            return MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
        }

        XCTAssertEqual(restoredRoles, ["Invalid", "Survivor"])
        XCTAssertEqual(newManager.allChannels().map(\.displayLabel), ["Survivor"])
    }

    func testRestoreStateWithEmptyConfig() {
        let newManager = ChannelManager(configService: configService)
        newManager.restoreState { _ in nil }
        XCTAssertEqual(newManager.count, 0)
    }

    func testRestoreStateSkipsFailedFactoryCalls() {
        _ = createMockChannel(type: .shell, role: "Shell")
        _ = createMockChannel(type: .agentDirect, role: "Agent")
        manager.saveState()

        let newManager = ChannelManager(configService: configService)
        var callCount = 0
        newManager.restoreState { metadata -> (any ChannelController)? in
            callCount += 1
            // Only restore the first one
            if callCount == 1 {
                return MockChannelController(id: metadata.id, type: metadata.type, label: metadata.role)
            }
            return nil
        }

        XCTAssertEqual(newManager.count, 1)
    }

    func testSplitPaneLayoutSurvivesSaveReloadAndDropsUnavailableChannels() throws {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .agentDirect, role: "Agent")
        let windowController = MainWindowController(channelManager: manager, configService: configService)

        windowController.switchToChannel(first.channelId)
        windowController.splitPaneManagerForTesting.splitHorizontal()
        windowController.switchToChannel(second.channelId)

        let savedLayout = windowController.splitPaneManagerForTesting.exportLayout()
        XCTAssertEqual(savedLayout.panes.map(\.channelId), [first.channelId, second.channelId])
        XCTAssertEqual(savedLayout.activePaneId, savedLayout.panes.last?.paneId)

        let normalSave = expectation(description: "normal save includes split layout")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            normalSave.fulfill()
        }
        wait(for: [normalSave], timeout: 2)
        XCTAssertEqual(configService.load().splitLayout, savedLayout)

        windowController.switchToChannel(first.channelId)
        let terminationLayout = windowController.splitPaneManagerForTesting.exportLayout()
        XCTAssertEqual(terminationLayout.activePaneId, terminationLayout.panes.first?.paneId)
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = manager
        appDelegate.windowControllerRef = windowController
        XCTAssertTrue(appDelegate.terminationSaveChannelState())

        var persisted = configService.load()
        XCTAssertEqual(persisted.splitLayout, terminationLayout)
        persisted.splitLayout?.panes.insert(
            PaneConfig(paneId: UUID(), channelId: UUID()),
            at: 1
        )
        XCTAssertTrue(configService.save(persisted))

        let restoredManager = ChannelManager(configService: configService)
        restoredManager.restoreState { metadata in
            MockChannelController(
                id: metadata.id,
                type: metadata.type,
                label: metadata.role,
                instanceNumber: metadata.instanceNumber
            )
        }
        let restoredWindowController = MainWindowController(
            channelManager: restoredManager,
            configService: configService
        )
        let restoredAppDelegate = AppDelegate()
        restoredAppDelegate.channelManagerRef = restoredManager
        restoredAppDelegate.windowControllerRef = restoredWindowController

        restoredAppDelegate.launchRecoveryEnsureInitialChannel()
        let restoredLayout = restoredWindowController.splitPaneManagerForTesting.exportLayout()
        XCTAssertEqual(restoredLayout, terminationLayout)
        XCTAssertEqual(restoredWindowController.activeChannelId, first.channelId)
    }

    func testSplitPaneLayoutRestoreRejectsDuplicatesAndRemainsBounded() {
        let channels = (0..<5).map { index in
            createMockChannel(type: .shell, role: "Shell \(index)")
        }
        let paneIDs = (0..<5).map { _ in UUID() }
        let unavailablePaneID = UUID()
        let layout = SplitLayoutConfig(
            panes: [
                PaneConfig(paneId: paneIDs[0], channelId: channels[0].channelId),
                PaneConfig(paneId: unavailablePaneID, channelId: UUID()),
                PaneConfig(paneId: paneIDs[0], channelId: channels[1].channelId),
                PaneConfig(paneId: paneIDs[1], channelId: channels[0].channelId),
                PaneConfig(paneId: paneIDs[2], channelId: channels[2].channelId),
                PaneConfig(paneId: paneIDs[3], channelId: channels[3].channelId),
                PaneConfig(paneId: paneIDs[4], channelId: channels[4].channelId),
            ],
            activePaneId: unavailablePaneID
        )
        let windowController = MainWindowController(channelManager: manager, configService: configService)

        XCTAssertTrue(
            windowController.splitPaneManagerForTesting.restoreLayout(layout) { [manager] channelID in
                manager.channel(for: channelID)?.contentView
            }
        )

        let restored = windowController.splitPaneManagerForTesting.exportLayout()
        XCTAssertEqual(restored.panes.count, 4)
        XCTAssertEqual(
            restored.panes.map(\.channelId),
            [channels[0], channels[2], channels[3], channels[4]].map(\.channelId)
        )
        XCTAssertEqual(restored.activePaneId, paneIDs[0])
    }

    func testSplitPaneActivationAndClosePersistThroughDelegate() throws {
        let first = createMockChannel(type: .shell, role: "Shell")
        let second = createMockChannel(type: .agentDirect, role: "Agent")
        let windowController = MainWindowController(channelManager: manager, configService: configService)

        windowController.switchToChannel(first.channelId)
        windowController.splitPaneManagerForTesting.splitHorizontal()
        windowController.switchToChannel(second.channelId)

        let initialSave = expectation(description: "initial layout saved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { initialSave.fulfill() }
        wait(for: [initialSave], timeout: 2)

        let initialLayout = windowController.splitPaneManagerForTesting.exportLayout()
        let firstPaneID = initialLayout.panes[0].paneId
        windowController.splitPaneManagerForTesting.setActivePane(firstPaneID)

        let activationSave = expectation(description: "active pane saved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { activationSave.fulfill() }
        wait(for: [activationSave], timeout: 2)
        XCTAssertEqual(configService.load().splitLayout?.activePaneId, firstPaneID)

        windowController.splitPaneManagerForTesting.closeActivePane()

        let closeSave = expectation(description: "closed pane saved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { closeSave.fulfill() }
        wait(for: [closeSave], timeout: 2)
        let closedLayout = try XCTUnwrap(configService.load().splitLayout)
        XCTAssertEqual(closedLayout.panes.map(\.channelId), [second.channelId])
        XCTAssertEqual(closedLayout.activePaneId, initialLayout.panes[1].paneId)
    }

    // MARK: - Helpers

    @discardableResult
    private func createMockChannel(type: ChannelType, role: String) -> any ChannelController {
        return manager.createChannel(type: type, role: role, workingDirectory: nil) { id, _, _, instanceNum, _ in
            MockChannelController(id: id, type: type, label: role)
        }
    }
}
