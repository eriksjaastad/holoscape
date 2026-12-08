import XCTest
@testable import Holoscape

final class ConfigServiceTests: XCTestCase {
    func testEphemeralBrokerLifecycleRequiresAutomatedLaunchMode() throws {
        let home = temporaryConfigDir().appendingPathComponent("home", isDirectory: true)
        let isolated = temporaryConfigDir().appendingPathComponent("isolated", isDirectory: true)

        XCTAssertThrowsError(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--ephemeral-broker"],
                environment: ["HOLOSCAPE_CONFIG_DIR": isolated.path],
                homeDirectory: home
            )
        ) { error in
            XCTAssertEqual(
                error as? ConfigService.AutomatedLaunchIsolationError,
                .ephemeralBrokerRequiresAutomatedLaunch
            )
        }
    }

    func testUITestLaunchRequiresExplicitIsolatedConfigDirectory() throws {
        let home = temporaryConfigDir().appendingPathComponent("home", isDirectory: true)

        XCTAssertThrowsError(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--ui-testing"],
                environment: [:],
                homeDirectory: home
            )
        ) { error in
            XCTAssertEqual(error as? ConfigService.AutomatedLaunchIsolationError, .missingConfigDirectory)
        }
    }

    func testAppHostedVerificationRequiresExplicitIsolatedConfigDirectory() throws {
        XCTAssertThrowsError(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--app-hosted-verification"],
                environment: [:],
                homeDirectory: temporaryConfigDir()
            )
        ) { error in
            XCTAssertEqual(error as? ConfigService.AutomatedLaunchIsolationError, .missingConfigDirectory)
        }
    }

    func testUITestLaunchRejectsProductionConfigDirectory() throws {
        let home = temporaryConfigDir().appendingPathComponent("home", isDirectory: true)
        let production = ConfigService.defaultConfigDirectory(environment: [:], homeDirectory: home)

        XCTAssertThrowsError(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--ui-testing"],
                environment: ["HOLOSCAPE_CONFIG_DIR": production.path],
                homeDirectory: home
            )
        ) { error in
            XCTAssertEqual(
                error as? ConfigService.AutomatedLaunchIsolationError,
                .productionConfigDirectory(production.path)
            )
        }
    }

    func testUITestLaunchRejectsProductionBrokerRegistryDirectory() throws {
        let home = temporaryConfigDir().appendingPathComponent("home", isDirectory: true)
        let productionBrokerDirectory = ConfigService.canonicalDirectoryURL(
            home.appendingPathComponent(
                "Library/Application Support/Holoscape",
                isDirectory: true
            )
        )

        XCTAssertThrowsError(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--ui-testing"],
                environment: ["HOLOSCAPE_CONFIG_DIR": productionBrokerDirectory.path],
                homeDirectory: home
            )
        ) { error in
            XCTAssertEqual(
                error as? ConfigService.AutomatedLaunchIsolationError,
                .productionConfigDirectory(productionBrokerDirectory.path)
            )
        }
    }

    func testUITestLaunchRejectsCaseAliasesOfProductionRoots() throws {
        let home = temporaryConfigDir().appendingPathComponent("home", isDirectory: true)
        let productionConfig = ConfigService.defaultConfigDirectory(environment: [:], homeDirectory: home)
        let productionBroker = home.appendingPathComponent(
            "Library/Application Support/Holoscape",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: productionConfig, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: productionBroker, withIntermediateDirectories: true)

        let aliases = [
            productionConfig.deletingLastPathComponent().appendingPathComponent(".HOLOSCAPE"),
            productionBroker.deletingLastPathComponent().appendingPathComponent("holoscape"),
        ]
        guard aliases.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("Case-alias regression requires a case-insensitive filesystem")
        }

        for alias in aliases {
            XCTAssertThrowsError(
                try ConfigService.validateAutomatedLaunchIsolation(
                    arguments: ["Holoscape", "--ui-testing"],
                    environment: ["HOLOSCAPE_CONFIG_DIR": alias.path],
                    homeDirectory: home
                )
            ) { error in
                guard let isolationError = error as? ConfigService.AutomatedLaunchIsolationError,
                      case .productionConfigDirectory = isolationError else {
                    return XCTFail("Expected productionConfigDirectory, got \(error)")
                }
            }
        }
    }

    func testUITestLaunchRejectsCaseAliasBeforeProductionRootExists() throws {
        let root = temporaryConfigDir()
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let volumeIsCaseSensitive = try home.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames ?? true
        guard !volumeIsCaseSensitive else {
            throw XCTSkip("Case-alias regression requires a case-insensitive filesystem")
        }

        let productionConfig = ConfigService.defaultConfigDirectory(environment: [:], homeDirectory: home)
        let productionBroker = ConfigService.canonicalDirectoryURL(
            home.appendingPathComponent("Library/Application Support/Holoscape", isDirectory: true)
        )
        let aliases = [
            (
                productionConfig,
                productionConfig.deletingLastPathComponent().appendingPathComponent(".HOLOSCAPE")
            ),
            (
                productionBroker,
                productionBroker.deletingLastPathComponent().appendingPathComponent("holoscape")
            ),
        ]

        for (production, alias) in aliases {
            XCTAssertFalse(FileManager.default.fileExists(atPath: production.path))
            XCTAssertThrowsError(
                try ConfigService.validateAutomatedLaunchIsolation(
                    arguments: ["Holoscape", "--ui-testing"],
                    environment: ["HOLOSCAPE_CONFIG_DIR": alias.path],
                    homeDirectory: home
                )
            ) { error in
                XCTAssertEqual(
                    error as? ConfigService.AutomatedLaunchIsolationError,
                    .productionConfigDirectory(production.path)
                )
            }
        }
    }

    func testUITestLaunchAcceptsDisposableConfigDirectory() throws {
        let root = temporaryConfigDir()
        let home = root.appendingPathComponent("home", isDirectory: true)
        let isolated = root.appendingPathComponent("ui-test", isDirectory: true)

        XCTAssertNoThrow(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape", "--ui-testing"],
                environment: ["HOLOSCAPE_CONFIG_DIR": isolated.path],
                homeDirectory: home
            )
        )
    }

    func testOrdinaryLaunchDoesNotRequireConfigOverride() throws {
        XCTAssertNoThrow(
            try ConfigService.validateAutomatedLaunchIsolation(
                arguments: ["Holoscape"],
                environment: [:],
                homeDirectory: temporaryConfigDir()
            )
        )
    }

    func testConfigSerializationRoundTrip() throws {
        let config = HoloscapeConfig(
            appearance: AppearanceConfig(
                backgroundColor: "#ff0000",
                transparency: 0.8,
                fontFamily: "Menlo",
                fontSize: 14.0,
                ansiColors: ["red": "#ff0000"]
            ),
            channels: [
                ChannelMetadata(
                    id: UUID(),
                    type: .shell,
                    role: "Shell",
                    context: nil,
                    instanceNumber: 1,
                    workingDirectory: "/tmp"
                ),
            ],
            lastLaunchTimestamp: Date(),
            windowFrame: PersistedWindowFrame(x: 120, y: 140, width: 1000, height: 700)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(config)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(HoloscapeConfig.self, from: data)

        XCTAssertEqual(decoded.appearance.backgroundColor, config.appearance.backgroundColor)
        XCTAssertEqual(decoded.appearance.transparency, config.appearance.transparency)
        XCTAssertEqual(decoded.appearance.fontFamily, config.appearance.fontFamily)
        XCTAssertEqual(decoded.channels.count, config.channels.count)
        XCTAssertEqual(decoded.channels.first?.type, .shell)
        XCTAssertEqual(decoded.windowFrame, config.windowFrame)
    }

    func testDefaultConfigStartsWithoutPersistedWindowFrame() {
        XCTAssertNil(HoloscapeConfig.default.windowFrame)
    }

    func testWindowGeometryPreservesValidFrameInsideVisibleScreen() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let persisted = PersistedWindowFrame(x: 120, y: 140, width: 1000, height: 700)
        let defaultFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)

        XCTAssertEqual(
            WindowGeometry.restoredFrame(
                persisted: persisted,
                visibleFrame: visibleFrame,
                defaultFrame: defaultFrame
            ),
            persisted.cgRect
        )
    }

    func testWindowGeometryClampsPartiallyOffscreenFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let persisted = PersistedWindowFrame(x: -40, y: 260, width: 1000, height: 700)
        let defaultFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)

        XCTAssertEqual(
            WindowGeometry.restoredFrame(
                persisted: persisted,
                visibleFrame: visibleFrame,
                defaultFrame: defaultFrame
            ),
            CGRect(x: 0, y: 200, width: 1000, height: 700)
        )
    }

    func testWindowGeometryFallsBackForFullyOffscreenFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let persisted = PersistedWindowFrame(x: 2000, y: 2000, width: 1000, height: 700)
        let defaultFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)

        XCTAssertEqual(
            WindowGeometry.restoredFrame(
                persisted: persisted,
                visibleFrame: visibleFrame,
                defaultFrame: defaultFrame
            ),
            defaultFrame
        )
    }

    func testWindowGeometryFallsBackForInvalidFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let defaultFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)
        let invalidFrames = [
            PersistedWindowFrame(x: 0, y: 0, width: 0, height: 700),
            PersistedWindowFrame(x: 0, y: 0, width: 1000, height: -1),
            PersistedWindowFrame(x: .nan, y: 0, width: 1000, height: 700)
        ]

        for invalid in invalidFrames {
            XCTAssertEqual(
                WindowGeometry.restoredFrame(
                    persisted: invalid,
                    visibleFrame: visibleFrame,
                    defaultFrame: defaultFrame
                ),
                defaultFrame,
                "Expected invalid frame \(invalid) to use the default"
            )
        }
    }

    func testMalformedConfigFallsBackToDefaults() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let malformed = "{ not valid json !!!".data(using: .utf8)!
        let result = try? decoder.decode(HoloscapeConfig.self, from: malformed)
        XCTAssertNil(result, "Malformed JSON should not decode successfully")
    }

    func testMalformedConfigRecordsDiagnosticWithoutOverwritingFile() throws {
        let configDir = temporaryConfigDir()
        let configURL = configDir.appendingPathComponent("config.json")
        let malformed = "{ not valid json !!!"
        try malformed.write(to: configURL, atomically: true, encoding: .utf8)
        let service = ConfigService(configDir: configDir)

        let loaded = service.load()

        XCTAssertEqual(loaded, HoloscapeConfig.default)
        XCTAssertEqual(service.lastDiagnostic?.operation, .load)
        XCTAssertEqual(service.lastDiagnostic?.configPath, configURL.path)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), malformed)
    }

    func testSaveAfterMalformedLoadPreservesOriginalFile() throws {
        let configDir = temporaryConfigDir()
        let configURL = configDir.appendingPathComponent("config.json")
        let malformed = "{ preserve this malformed config !!!"
        try malformed.write(to: configURL, atomically: true, encoding: .utf8)
        let service = ConfigService(configDir: configDir)

        XCTAssertEqual(service.load(), .default)
        XCTAssertFalse(service.save(.default))

        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), malformed)
        XCTAssertEqual(service.lastDiagnostic?.operation, .load)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("correct format") == true)
    }

    func testSuccessfulLoadAfterRepairAllowsSavingAgain() throws {
        let configDir = temporaryConfigDir()
        let configURL = configDir.appendingPathComponent("config.json")
        try "{ malformed".write(to: configURL, atomically: true, encoding: .utf8)
        let service = ConfigService(configDir: configDir)
        XCTAssertEqual(service.load(), .default)
        XCTAssertFalse(service.save(.default))

        var repaired = HoloscapeConfig.default
        repaired.appearance.fontFamily = "Repaired Font"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(repaired).write(to: configURL)

        XCTAssertEqual(service.load().appearance.fontFamily, "Repaired Font")
        var updated = repaired
        updated.appearance.fontFamily = "Saved After Repair"
        XCTAssertTrue(service.save(updated))
        XCTAssertEqual(
            ConfigService(configDir: configDir).load().appearance.fontFamily,
            "Saved After Repair"
        )
    }

    func testRemovingMalformedConfigAllowsDefaultRecreationAndSaving() throws {
        let configDir = temporaryConfigDir()
        let configURL = configDir.appendingPathComponent("config.json")
        try "{ malformed".write(to: configURL, atomically: true, encoding: .utf8)
        let service = ConfigService(configDir: configDir)
        XCTAssertEqual(service.load(), .default)
        XCTAssertFalse(service.save(.default))

        try FileManager.default.removeItem(at: configURL)

        XCTAssertEqual(service.load(), .default)
        XCTAssertNil(service.lastDiagnostic)
        var updated = HoloscapeConfig.default
        updated.appearance.fontFamily = "Saved After Removal"
        XCTAssertTrue(service.save(updated))
        XCTAssertEqual(
            ConfigService(configDir: configDir).load().appearance.fontFamily,
            "Saved After Removal"
        )
    }

    func testExistingConfigLoadDoesNotRequireDirectoryDurabilityInitialization() throws {
        let configDir = temporaryConfigDir()
        let configURL = configDir.appendingPathComponent("config.json")
        var expected = HoloscapeConfig.default
        expected.appearance.fontFamily = "Readable Without Directory Sync"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(expected).write(to: configURL)

        enum InjectedFailure: Error { case directorySync }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in XCTFail("load must not write") },
            replaceFile: { _, _ in XCTFail("load must not replace") },
            synchronizeDirectory: { _ in throw InjectedFailure.directorySync },
            removeTemporaryFile: { _ in XCTFail("load must not clean temporary files") }
        )
        let service = ConfigService(
            configDir: configDir,
            persistence: persistence,
            assumeExistingDirectoryIsDurable: false
        )

        XCTAssertEqual(service.load().appearance.fontFamily, expected.appearance.fontFamily)
        XCTAssertNil(service.lastDiagnostic)
    }

    func testConcurrentDirectoryCreationIsAcceptedWhenAnotherProcessWinsRace() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("nested/config")
        var simulatedRace = false
        let service = ConfigService(
            configDir: configDir,
            createDirectory: { directory in
                if !simulatedRace {
                    simulatedRace = true
                    try FileManager.default.createDirectory(
                        at: directory,
                        withIntermediateDirectories: false
                    )
                    throw CocoaError(
                        .fileWriteFileExists,
                        userInfo: [NSFilePathErrorKey: directory.path]
                    )
                }
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: false
                )
            },
            assumeExistingDirectoryIsDurable: false
        )

        XCTAssertTrue(service.save(.default))
        XCTAssertTrue(simulatedRace)
        XCTAssertEqual(ConfigService(configDir: configDir).load(), .default)
    }

    func testFailedSaveDoesNotPoisonLoadCacheWithUnsavedConfig() throws {
        let tempRoot = temporaryConfigDir()
        let configDir = tempRoot.appendingPathComponent("not-a-directory")
        try "blocking file".write(to: configDir, atomically: true, encoding: .utf8)
        let service = ConfigService(configDir: configDir)
        var config = HoloscapeConfig.default
        config.appearance.fontFamily = "Unsaved Font"

        XCTAssertFalse(service.save(config))
        let loaded = service.load()

        XCTAssertEqual(service.lastDiagnostic?.operation, .load)
        XCTAssertEqual(loaded.appearance.fontFamily, HoloscapeConfig.default.appearance.fontFamily)
    }

    func testSaveSynchronizesTemporaryBytesBeforeReplacementAndDirectoryAfterward() throws {
        let configDir = temporaryConfigDir()
        var operations: [String] = []
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                operations.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                operations.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { _ in operations.append("sync-directory") },
            removeTemporaryFile: { url in
                operations.append("remove")
                try FileManager.default.removeItem(at: url)
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var config = HoloscapeConfig.default
        config.appearance.fontFamily = "Durable Font"

        XCTAssertTrue(service.save(config))
        XCTAssertEqual(
            Array(operations.suffix(4)),
            ["write", "replace", "sync-directory", "sync-directory"]
        )
        XCTAssertEqual(ConfigService(configDir: configDir).load().appearance.fontFamily, "Durable Font")
    }

    func testPreReplacementFailurePreservesPriorConfigAndCache() throws {
        let configDir = temporaryConfigDir()
        let baselineService = ConfigService(configDir: configDir)
        var baseline = HoloscapeConfig.default
        baseline.appearance.fontFamily = "Baseline Font"
        XCTAssertTrue(baselineService.save(baseline))

        enum InjectedFailure: Error { case write }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in throw InjectedFailure.write },
            replaceFile: { _, _ in XCTFail("replacement must not run") },
            synchronizeDirectory: { _ in XCTFail("directory sync must not run") },
            removeTemporaryFile: { _ in XCTFail("no temporary file was created") }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        var replacement = baseline
        replacement.appearance.fontFamily = "Unsaved Font"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        XCTAssertEqual(ConfigService(configDir: configDir).load().appearance.fontFamily, "Baseline Font")
        XCTAssertEqual(service.lastDiagnostic?.operation, .save)
    }

    func testPostReplacementSyncFailureKeepsCommittedConfigAuthoritative() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case directorySync }
        var replacementCommitted = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try FileManager.default.moveItem(at: source, to: destination)
                replacementCommitted = true
            },
            synchronizeDirectory: { _ in
                if replacementCommitted { throw InjectedFailure.directorySync }
            },
            removeTemporaryFile: { _ in XCTFail("committed replacement must not be removed") }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var config = HoloscapeConfig.default
        config.appearance.fontFamily = "Visible Committed Font"

        XCTAssertFalse(service.save(config))
        XCTAssertEqual(service.load().appearance.fontFamily, "Visible Committed Font")
        XCTAssertEqual(
            ConfigService(configDir: configDir).load().appearance.fontFamily,
            "Visible Committed Font"
        )
        XCTAssertEqual(service.lastDiagnostic?.operation, .save)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("replacement committed") == true)
    }

    func testFirstSaveSynchronizesEveryCreatedDirectoryEntryBeforeWriting() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("nested/config")
        var operations: [String] = []
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                operations.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                operations.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { url in operations.append("sync:\(url.path)") },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )

        XCTAssertTrue(ConfigService(configDir: configDir, persistence: persistence).save(.default))
        XCTAssertEqual(
            Array(operations.suffix(6)),
            [
                "sync:\(root.path)",
                "sync:\(root.appendingPathComponent("nested").path)",
                "write",
                "replace",
                "sync:\(configDir.path)",
                "sync:\(configDir.deletingLastPathComponent().path)",
            ]
        )
    }

    func testReplacementFailureRemovesTemporaryFileAndPreservesPriorConfig() throws {
        let configDir = temporaryConfigDir()
        var baseline = HoloscapeConfig.default
        baseline.appearance.fontFamily = "Prior Font"
        XCTAssertTrue(ConfigService(configDir: configDir).save(baseline))

        enum InjectedFailure: Error { case replace }
        var removedTemporaryURL: URL?
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { _, _ in throw InjectedFailure.replace },
            synchronizeDirectory: { _ in XCTFail("directory sync must not run") },
            removeTemporaryFile: { _ in XCTFail("descriptor cleanup must be used") },
            removeTemporaryFileAtDescriptor: { descriptor, leaf in
                removedTemporaryURL = configDir.appendingPathComponent(leaf)
                try DurableAtomicFileCommitter.removeTemporaryFile(at: descriptor, named: leaf)
            }
        )
        var replacement = baseline
        replacement.appearance.fontFamily = "Replacement Font"
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(replacement))
        XCTAssertNotNil(removedTemporaryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedTemporaryURL!.path))
        XCTAssertEqual(ConfigService(configDir: configDir).load().appearance.fontFamily, "Prior Font")
    }

    func testCreatedDirectorySyncFailureRetriesDurabilityInitializationBeforeWriting() throws {
        let configDir = temporaryConfigDir().appendingPathComponent("new-config")
        enum InjectedFailure: Error { case directorySync }
        var events: [String] = []
        var shouldFailSynchronization = true
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                events.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                events.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { url in
                events.append("sync:\(url.path)")
                if shouldFailSynchronization {
                    shouldFailSynchronization = false
                    throw InjectedFailure.directorySync
                }
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(.default))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: configDir.appendingPathComponent("config.json").path)
        )
        XCTAssertEqual(service.lastDiagnostic?.operation, .save)

        XCTAssertTrue(service.save(.default))
        XCTAssertTrue(events[1].hasPrefix("sync:"), "retry must resynchronize directory ancestry before write")
        XCTAssertGreaterThan(events.firstIndex(of: "write") ?? 0, 1)
    }

    func testRecreatedDirectorySyncFailureRetriesDurabilityInitializationBeforeWriting() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("recreated-config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        var events: [String] = []
        var failRecreationSynchronization = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                events.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                events.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { url in
                events.append("sync:\(url.path)")
                if failRecreationSynchronization {
                    failRecreationSynchronization = false
                    throw CocoaError(.fileWriteUnknown)
                }
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertTrue(service.save(.default))

        try FileManager.default.removeItem(at: configDir)
        events.removeAll()
        failRecreationSynchronization = true
        XCTAssertFalse(service.save(.default))
        XCTAssertFalse(events.contains("write"))

        events.removeAll()
        XCTAssertTrue(service.save(.default))
        let firstWrite = try XCTUnwrap(events.firstIndex(of: "write"))
        XCTAssertTrue(
            events[..<firstWrite].contains("sync:\(root.path)"),
            "retry must resynchronize the recreated directory entry before writing"
        )
    }

    func testCompletedDirectoryRecreationResynchronizesParentBeforeWriting() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("replaced-config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        var events: [String] = []
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                events.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                events.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { events.append("sync:\($0.path)") },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertTrue(service.save(.default))

        try FileManager.default.removeItem(at: configDir)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        events.removeAll()

        XCTAssertTrue(service.save(.default))
        let firstWrite = try XCTUnwrap(events.firstIndex(of: "write"))
        XCTAssertTrue(
            events[..<firstWrite].contains("sync:\(root.path)"),
            "same-path directory replacement must invalidate cached durability authority"
        )
    }

    func testFreshServiceWithExistingConfigResynchronizesCanonicalParentBeforeWriting() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("restored-config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        try Data("{}".utf8).write(to: configDir.appendingPathComponent("config.json"))
        var events: [String] = []
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                events.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                events.append("replace")
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
            },
            synchronizeDirectory: { events.append("sync:\($0.path)") },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(
            configDir: configDir,
            persistence: persistence,
            assumeExistingDirectoryIsDurable: false
        )

        XCTAssertTrue(service.save(.default))
        let firstWrite = try XCTUnwrap(events.firstIndex(of: "write"))
        XCTAssertTrue(events[..<firstWrite].contains("sync:\(root.path)"))
    }

    func testSymlinkedConfigRootSynchronizesTargetParentBeforeWriting() throws {
        let root = temporaryConfigDir()
        let targetParent = root.appendingPathComponent("target-parent")
        let target = targetParent.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("config-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        var events: [String] = []
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                events.append("write")
                try data.write(to: url)
            },
            replaceFile: { source, destination in
                events.append("replace")
                try FileManager.default.moveItem(at: source, to: destination)
            },
            synchronizeDirectory: { events.append("sync:\($0.path)") },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(
            configDir: alias,
            persistence: persistence,
            assumeExistingDirectoryIsDurable: false
        )

        XCTAssertTrue(service.save(.default))
        let firstWrite = try XCTUnwrap(events.firstIndex(of: "write"))
        XCTAssertTrue(events[..<firstWrite].contains("sync:\(targetParent.path)"))
    }

    func testDirectorySwapDuringCommitFailsBeforeReplacement() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        let displaced = root.appendingPathComponent("displaced")
        var didReplace = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                try data.write(to: url)
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
            },
            replaceFile: { _, _ in didReplace = true },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { url in
                let displacedTemporary = displaced.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: displacedTemporary.path) {
                    try FileManager.default.removeItem(at: displacedTemporary)
                }
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(HoloscapeConfig.default))
        XCTAssertFalse(didReplace)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("Directory authority changed") == true)
        let displacedEntries = try FileManager.default.contentsOfDirectory(atPath: displaced.path)
        XCTAssertFalse(displacedEntries.contains { $0.hasSuffix(".tmp") })
    }

    func testDirectorySwapAfterReplacementDoesNotPoisonCache() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        var baseline = HoloscapeConfig.default
        baseline.appearance.fontFamily = "Baseline Font"
        XCTAssertTrue(ConfigService(configDir: configDir).save(baseline))

        let displaced = root.appendingPathComponent("displaced")
        var didSwap = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
            },
            synchronizeDirectory: { _ in
                guard !didSwap else { return }
                didSwap = true
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        var replacement = baseline
        replacement.appearance.fontFamily = "Uncertain Font"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        XCTAssertTrue(service.lastDiagnostic?.message.contains("Directory authority changed") == true)
    }

    func testReplacementDirectorySynchronizationUsesRetainedAuthorityDescriptor() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        let originalIdentity = try DurableDirectoryIdentity.read(at: configDir)
        let displaced = root.appendingPathComponent("displaced")
        var synchronizedDescriptorIdentity: DurableDirectoryIdentity?
        var didRestorePath = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            writeAndSynchronizeTemporaryFileAtDescriptor: { data, descriptor, leaf in
                try DurableAtomicFileCommitter.writeAndSynchronizeTemporaryFile(
                    data,
                    at: descriptor,
                    named: leaf
                )
            },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
            },
            synchronizeDirectory: { url in
                XCTAssertNotEqual(url.path, configDir.path, "replacement directory must not be reopened by path")
            },
            synchronizeDirectoryAtDescriptor: { descriptor in
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
                var metadata = stat()
                XCTAssertEqual(fstat(descriptor, &metadata), 0)
                synchronizedDescriptorIdentity = DurableDirectoryIdentity(
                    device: UInt64(metadata.st_dev),
                    inode: UInt64(metadata.st_ino),
                    generation: metadata.st_gen,
                    changeSeconds: Int64(metadata.st_ctimespec.tv_sec),
                    changeNanoseconds: Int64(metadata.st_ctimespec.tv_nsec)
                )
                try DurableAtomicFileCommitter.synchronizeDirectory(descriptor)
                try FileManager.default.removeItem(at: configDir)
                try FileManager.default.moveItem(at: displaced, to: configDir)
                didRestorePath = true
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertTrue(service.save(.default))
        XCTAssertTrue(didRestorePath)
        XCTAssertTrue(synchronizedDescriptorIdentity?.hasSameAuthority(as: originalIdentity) == true)
    }

    func testReplacementRemainsBoundToAuthorityDuringPathDisplacement() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        let displaced = root.appendingPathComponent("displaced")
        var didDisplace = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in XCTFail("pathname writer must not be used") },
            writeAndSynchronizeTemporaryFileAtDescriptor: { data, descriptor, leaf in
                try DurableAtomicFileCommitter.writeAndSynchronizeTemporaryFile(
                    data,
                    at: descriptor,
                    named: leaf
                )
            },
            replaceFile: { _, _ in XCTFail("pathname replacement must not be used") },
            replaceFileAtDescriptor: { descriptor, source, destination in
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
                didDisplace = true
                try DurableAtomicFileCommitter.replaceFile(
                    at: descriptor,
                    sourceName: source,
                    destinationName: destination
                )
                try FileManager.default.removeItem(at: configDir)
                try FileManager.default.moveItem(at: displaced, to: configDir)
            },
            synchronizeDirectory: { _ in },
            synchronizeDirectoryAtDescriptor: DurableAtomicFileCommitter.synchronizeDirectory,
            removeTemporaryFile: { _ in XCTFail("descriptor cleanup must be used") }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Descriptor Replacement"

        XCTAssertTrue(service.save(replacement))
        XCTAssertTrue(didDisplace)
        XCTAssertEqual(
            ConfigService(configDir: configDir).load().appearance.fontFamily,
            replacement.appearance.fontFamily
        )
    }

    func testDirectorySwapAndSyncFailureAfterReplacementDoesNotPoisonCache() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        var baseline = HoloscapeConfig.default
        baseline.appearance.fontFamily = "Baseline Font"
        XCTAssertTrue(ConfigService(configDir: configDir).save(baseline))

        let displaced = root.appendingPathComponent("displaced")
        enum InjectedFailure: Error { case directorySync }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
            },
            synchronizeDirectory: { url in
                guard url.path == configDir.path else { return }
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
                throw InjectedFailure.directorySync
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        var replacement = baseline
        replacement.appearance.fontFamily = "Unreachable Font"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, "Baseline Font")
        XCTAssertTrue(service.lastDiagnostic?.message.contains("Directory authority") == true)
    }

    func testPreReplacementDisplacementCleansAuthorityWithoutDeletingReplacementLeaf() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        let displaced = root.appendingPathComponent("displaced")
        let replacementMarker = Data("replacement-authority".utf8)
        var temporaryLeaf = ""
        enum InjectedFailure: Error { case replace }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in
                temporaryLeaf = url.lastPathComponent
                try data.write(to: url)
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
                try replacementMarker.write(to: configDir.appendingPathComponent(temporaryLeaf))
            },
            replaceFile: { _, _ in throw InjectedFailure.replace },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { _ in XCTFail("cleanup must remain bound to retained directory authority") }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(.default))
        XCTAssertEqual(
            try Data(contentsOf: configDir.appendingPathComponent(temporaryLeaf)),
            replacementMarker
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: displaced.appendingPathComponent(temporaryLeaf).path)
        )
    }

    func testDescriptorBoundCleanupFailureIsReported() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case replace, cleanup }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { _, _ in throw InjectedFailure.replace },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { _ in XCTFail("descriptor cleanup must be used") },
            removeTemporaryFileAtDescriptor: { _, _ in throw InjectedFailure.cleanup }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(.default))
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup also failed") == true)
    }

    func testDisplacementBeforeTemporaryCreationRemainsDescriptorBound() throws {
        let root = temporaryConfigDir()
        let configDir = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
        let displaced = root.appendingPathComponent("displaced")
        var temporaryLeaf = ""
        var didDisplace = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in XCTFail("pathname writer must not be used") },
            writeAndSynchronizeTemporaryFileAtDescriptor: { data, descriptor, leaf in
                temporaryLeaf = leaf
                try FileManager.default.moveItem(at: configDir, to: displaced)
                try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: false)
                didDisplace = true
                try DurableAtomicFileCommitter.writeAndSynchronizeTemporaryFile(
                    data,
                    at: descriptor,
                    named: leaf
                )
            },
            replaceFile: { _, _ in XCTFail("replacement must not run after authority loss") },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { _ in XCTFail("descriptor cleanup must be used") }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(.default))
        XCTAssertTrue(didDisplace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: displaced.appendingPathComponent(temporaryLeaf).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: configDir.appendingPathComponent(temporaryLeaf).path))
    }

    func testCommittedClassificationSurvivesDirectoryDescriptorCloseFailure() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case directorySync }
        var replacementCommitted = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
                replacementCommitted = true
            },
            synchronizeDirectory: { _ in
                if replacementCommitted { throw InjectedFailure.directorySync }
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) },
            closeDirectoryDescriptor: { descriptor in
                _ = Darwin.close(descriptor)
                return -1
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Committed Despite Close Failure"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, replacement.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("replacement committed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("durability could not be confirmed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup also failed") == true)
    }

    func testCloseOnlyFailureAfterDurableReplacementIsReportedAsCleanupFailure() throws {
        let configDir = temporaryConfigDir()
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: DurableAtomicFileCommitter.writeAndSynchronizeTemporaryFile,
            writeAndSynchronizeTemporaryFileAtDescriptor: DurableAtomicFileCommitter.writeAndSynchronizeTemporaryFile,
            replaceFile: DurableAtomicFileCommitter.replaceFile,
            replaceFileAtDescriptor: DurableAtomicFileCommitter.replaceFile,
            synchronizeDirectory: DurableAtomicFileCommitter.synchronizeDirectory,
            synchronizeDirectoryAtDescriptor: DurableAtomicFileCommitter.synchronizeDirectory,
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) },
            closeDirectoryDescriptor: { descriptor in
                _ = Darwin.close(descriptor)
                return -1
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Durable Before Close Failure"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, replacement.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("durability was confirmed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup failed") == true)
        XCTAssertFalse(service.lastDiagnostic?.message.contains("durability could not be confirmed") == true)
    }

    func testPreReplacementOperationAndDescriptorCloseFailureNamesGenericCleanup() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case write }
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in throw InjectedFailure.write },
            replaceFile: { _, _ in XCTFail("replacement must not run") },
            synchronizeDirectory: { _ in XCTFail("directory sync must not run") },
            removeTemporaryFile: { _ in },
            closeDirectoryDescriptor: { descriptor in
                _ = Darwin.close(descriptor)
                return -1
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)

        XCTAssertFalse(service.save(.default))
        XCTAssertTrue(service.lastDiagnostic?.message.contains("Persistence operation failed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup also failed") == true)
        XCTAssertFalse(service.lastDiagnostic?.message.contains("temporary-file cleanup") == true)
    }

    func testHelperDescriptorCloseOutcomesPreserveOperationAndCleanupPhases() throws {
        enum InjectedFailure: Error { case operation, close }

        XCTAssertThrowsError(
            try DurableAtomicFileCommitter.resolveDescriptorOperation(
                Result<Void, Error>.success(()),
                closeError: InjectedFailure.close
            )
        ) { error in
            guard case .persistenceCleanupFailed = error as? DurableAtomicFileCommitter.CommitError else {
                return XCTFail("expected cleanup-only classification, got \(error)")
            }
        }

        XCTAssertThrowsError(
            try DurableAtomicFileCommitter.resolveDescriptorOperation(
                Result<Void, Error>.failure(InjectedFailure.operation),
                closeError: InjectedFailure.close
            )
        ) { error in
            guard case .persistenceAndCleanupFailed = error as? DurableAtomicFileCommitter.CommitError else {
                return XCTFail("expected operation-and-cleanup classification, got \(error)")
            }
        }
    }

    func testTemporaryFileCloseOnlyFailureIsPrecommitCleanupFailure() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case close }
        var baseline = HoloscapeConfig.default
        baseline.appearance.fontFamily = "Baseline"
        XCTAssertTrue(ConfigService(configDir: configDir).save(baseline))

        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { _, _ in
                throw DurableAtomicFileCommitter.CommitError.persistenceCleanupFailed(
                    cleanup: String(describing: InjectedFailure.close)
                )
            },
            replaceFile: { _, _ in XCTFail("replacement must not run") },
            synchronizeDirectory: { _ in XCTFail("directory sync must not run") },
            removeTemporaryFile: { _ in }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        XCTAssertEqual(service.load().appearance.fontFamily, baseline.appearance.fontFamily)
        var replacement = baseline
        replacement.appearance.fontFamily = "Must Not Commit"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, baseline.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("Persistence cleanup failed") == true)
        XCTAssertFalse(service.lastDiagnostic?.message.contains("replacement committed") == true)
    }

    func testParentDirectoryCloseOnlyFailurePreservesCommittedCacheAndConfirmedDurability() throws {
        let configDir = temporaryConfigDir()
        var replacementCommitted = false
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
                replacementCommitted = true
            },
            synchronizeDirectory: { _ in
                if replacementCommitted {
                    throw DurableAtomicFileCommitter.CommitError.persistenceCleanupFailed(
                        cleanup: "injected parent descriptor close"
                    )
                }
            },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Committed Parent Close"

        XCTAssertFalse(service.save(replacement))
        XCTAssertEqual(service.load().appearance.fontFamily, replacement.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("durability was confirmed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup failed") == true)
        XCTAssertFalse(service.lastDiagnostic?.message.contains("durability could not be confirmed") == true)
    }

    func testRepeatedFinalIdentityCloseOnlyFailuresPreserveCommittedCache() throws {
        let configDir = temporaryConfigDir()
        var replacementCommitted = false
        var identityReadCount = 0
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
                replacementCommitted = true
            },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) },
            readDirectoryIdentity: { url in
                identityReadCount += 1
                if identityReadCount >= 3 {
                    throw DurableAtomicFileCommitter.CommitError.persistenceCleanupFailed(
                        cleanup: "injected identity descriptor close \(identityReadCount)"
                    )
                }
                return try DurableDirectoryIdentity.read(at: url)
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Committed Identity Close"

        XCTAssertFalse(service.save(replacement))
        XCTAssertTrue(replacementCommitted)
        XCTAssertEqual(service.load().appearance.fontFamily, replacement.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("durability was confirmed") == true)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("cleanup failed") == true)
    }

    func testTransientFinalIdentityReadFailureRemainsCommitted() throws {
        let configDir = temporaryConfigDir()
        enum InjectedFailure: Error { case finalIdentityRead }
        var replacementCommitted = false
        var identityReadCount = 0
        let persistence = DurableAtomicFileCommitter.Persistence(
            writeAndSynchronizeTemporaryFile: { data, url in try data.write(to: url) },
            replaceFile: { source, destination in
                try DurableAtomicFileCommitter.replaceFile(at: source, with: destination)
                replacementCommitted = true
            },
            synchronizeDirectory: { _ in },
            removeTemporaryFile: { try FileManager.default.removeItem(at: $0) },
            readDirectoryIdentity: { url in
                identityReadCount += 1
                if identityReadCount == 3 { throw InjectedFailure.finalIdentityRead }
                return try DurableDirectoryIdentity.read(at: url)
            }
        )
        let service = ConfigService(configDir: configDir, persistence: persistence)
        var replacement = HoloscapeConfig.default
        replacement.appearance.fontFamily = "Committed Despite Identity Read Failure"

        XCTAssertFalse(service.save(replacement))
        XCTAssertTrue(replacementCommitted)
        XCTAssertEqual(service.load().appearance.fontFamily, replacement.appearance.fontFamily)
        XCTAssertTrue(service.lastDiagnostic?.message.contains("replacement committed") == true)
    }

    private func temporaryConfigDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigServiceTests")
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
