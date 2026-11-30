import Foundation

struct ConfigServiceDiagnostic: Equatable, Sendable {
    enum Operation: String, Sendable {
        case load
        case save
    }

    let operation: Operation
    let configPath: String
    let message: String
}

class ConfigService {
    enum AutomatedLaunchIsolationError: Error, Equatable, CustomStringConvertible {
        case missingConfigDirectory
        case productionConfigDirectory(String)
        case ephemeralBrokerRequiresAutomatedLaunch

        var description: String {
            switch self {
            case .missingConfigDirectory:
                return "automated app launch requires an isolated HOLOSCAPE_CONFIG_DIR"
            case .productionConfigDirectory(let path):
                return "automated app launch refuses the production config directory: \(path)"
            case .ephemeralBrokerRequiresAutomatedLaunch:
                return "ephemeral broker lifecycle is restricted to automated app launches"
            }
        }
    }

    private let configDir: URL
    private let configURL: URL
    private let persistence: DurableAtomicFileCommitter.Persistence
    private let createDirectory: (URL) throws -> Void

    /// In-memory cache — avoids disk reads on every load().
    private var cachedConfig: HoloscapeConfig?
    /// Identity of the directory whose parent linkage was last established.
    /// Path equality is insufficient because deletion and recreation can occur
    /// entirely between two saves.
    private var durableDirectoryIdentity: DurableDirectoryIdentity?
    /// Prevent fallback defaults from replacing unreadable user data. A later
    /// successful disk load proves the file was repaired and releases writes.
    private var unresolvedLoadFailure: ConfigServiceDiagnostic?
    private(set) var lastDiagnostic: ConfigServiceDiagnostic?

    static func defaultConfigDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        explicitConfigDirectory(environment: environment)
            ?? canonicalDirectoryURL(homeDirectory.appendingPathComponent(".holoscape"))
    }

    /// Returns the canonical root selected by `HOLOSCAPE_CONFIG_DIR`.
    ///
    /// The same root namespaces app config, broker metadata, scrollback, and
    /// the broker socket. Existing production sessions are not migrated into
    /// an explicit profile.
    static func explicitConfigDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let override = environment["HOLOSCAPE_CONFIG_DIR"], !override.isEmpty else {
            return nil
        }
        return canonicalDirectoryURL(URL(fileURLWithPath: override))
    }

    /// Prevent automated app-hosted tests from creating broker sessions in the
    /// user's real namespace. Ordinary launches are intentionally unaffected.
    static func validateAutomatedLaunchIsolation(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let isolationFlags = ["--ui-testing", "--app-hosted-verification"]
        let isAutomatedLaunch = arguments.contains(where: isolationFlags.contains)
        if arguments.contains("--ephemeral-broker"), !isAutomatedLaunch {
            throw AutomatedLaunchIsolationError.ephemeralBrokerRequiresAutomatedLaunch
        }
        guard isAutomatedLaunch else { return }
        guard let isolatedDirectory = explicitConfigDirectory(environment: environment) else {
            throw AutomatedLaunchIsolationError.missingConfigDirectory
        }
        let productionDirectory = defaultConfigDirectory(
            environment: [:],
            homeDirectory: homeDirectory
        )
        let productionBrokerDirectory = canonicalDirectoryURL(
            homeDirectory.appendingPathComponent(
                "Library/Application Support/Holoscape",
                isDirectory: true
            )
        )
        if directoriesReferToSameLocation(isolatedDirectory, productionDirectory) {
            throw AutomatedLaunchIsolationError.productionConfigDirectory(productionDirectory.path)
        }
        if directoriesReferToSameLocation(isolatedDirectory, productionBrokerDirectory) {
            throw AutomatedLaunchIsolationError.productionConfigDirectory(productionBrokerDirectory.path)
        }
    }

    private static func directoriesReferToSameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs == rhs { return true }
        if let lhsAttributes = try? FileManager.default.attributesOfItem(atPath: lhs.path),
           let rhsAttributes = try? FileManager.default.attributesOfItem(atPath: rhs.path),
           let lhsDevice = lhsAttributes[.systemNumber] as? NSNumber,
           let rhsDevice = rhsAttributes[.systemNumber] as? NSNumber,
           let lhsInode = lhsAttributes[.systemFileNumber] as? NSNumber,
           let rhsInode = rhsAttributes[.systemFileNumber] as? NSNumber,
           lhsDevice == rhsDevice, lhsInode == rhsInode {
            return true
        }
        guard lhs.path.caseInsensitiveCompare(rhs.path) == .orderedSame else { return false }
        // The protected leaf may not exist yet, so ask its deepest existing
        // ancestor which name-comparison rules the containing volume uses.
        // Fail closed if the filesystem cannot report that capability.
        return volumeSupportsCaseSensitiveNames(at: lhs) != true
    }

    private static func volumeSupportsCaseSensitiveNames(at directory: URL) -> Bool? {
        var ancestor = directory.standardizedFileURL
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }
        return try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
    }

    /// Resolves the deepest existing ancestor before restoring missing path
    /// components. This keeps profile identity stable before and after its
    /// config directory is first created, including paths below symlinked roots.
    static func canonicalDirectoryURL(
        _ directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        var ancestor = directory.standardizedFileURL
        var missingComponents: [String] = []
        while !fileManager.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            missingComponents.append(ancestor.lastPathComponent)
            ancestor = parent
        }

        var canonical = ancestor.resolvingSymlinksInPath()
        for component in missingComponents.reversed() {
            canonical.appendPathComponent(component, isDirectory: true)
        }
        return canonical.standardizedFileURL
    }

    init() {
        // Allow UI tests to isolate config in a per-test directory by setting
        // HOLOSCAPE_CONFIG_DIR in launchEnvironment. Without this override,
        // every test shares ~/.holoscape/config.json, which forces the save
        // guard in applicationWillTerminate / scheduleSaveState to skip
        // persistence under --ui-testing to avoid cross-test pollution —
        // which in turn breaks restart/persistence tests.
        self.configDir = Self.defaultConfigDirectory()
        self.configURL = configDir.appendingPathComponent("config.json")
        self.persistence = .live
        self.createDirectory = { directory in
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false
            )
        }
    }

    /// Test-only init that injects the config directory directly. Avoids the
    /// setenv/unsetenv pattern, which is a process-global mutation unsafe
    /// under parallel XCTest execution.
    init(
        configDir: URL,
        persistence: DurableAtomicFileCommitter.Persistence = .live,
        createDirectory: @escaping (URL) throws -> Void = { directory in
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false
            )
        },
        assumeExistingDirectoryIsDurable: Bool = true
    ) {
        let canonicalConfigDir = configDir.standardizedFileURL.resolvingSymlinksInPath()
        self.configDir = canonicalConfigDir
        self.configURL = canonicalConfigDir.appendingPathComponent("config.json")
        self.persistence = persistence
        self.createDirectory = createDirectory
        // Callers of this test-only initializer own fixture-directory setup.
        // Treat an already-present fixture root as established so the suite
        // does not issue real F_FULLFSYNC calls for every isolated test path.
        if assumeExistingDirectoryIsDurable {
            self.durableDirectoryIdentity = try? DurableDirectoryIdentity.read(at: canonicalConfigDir)
        }
    }

    func load() -> HoloscapeConfig {
        if let cached = cachedConfig {
            return cached
        }
        do {
            try ensureDirectoryExists(initializeDurability: false)
            guard FileManager.default.fileExists(atPath: configURL.path) else {
                // Moving an unreadable file aside is an explicit repair. Restore
                // normal first-launch behavior and recreate a valid default.
                unresolvedLoadFailure = nil
                let defaultConfig = HoloscapeConfig.default
                save(defaultConfig)
                return defaultConfig
            }
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let config = try decoder.decode(HoloscapeConfig.self, from: data)
            cachedConfig = config
            unresolvedLoadFailure = nil
            lastDiagnostic = nil
            return config
        } catch {
            recordDiagnostic(operation: .load, error: error)
            unresolvedLoadFailure = lastDiagnostic
            return HoloscapeConfig.default
        }
    }

    @discardableResult
    func save(_ config: HoloscapeConfig) -> Bool {
        if let unresolvedLoadFailure {
            NSLog(
                "ConfigService: save blocked for \(unresolvedLoadFailure.configPath) "
                    + "after unresolved load failure: \(unresolvedLoadFailure.message)"
            )
            return false
        }
        do {
            try ensureDirectoryExists(initializeDurability: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(config)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let committedConfig = try decoder.decode(HoloscapeConfig.self, from: data)
            do {
                try DurableAtomicFileCommitter(persistence: persistence).commit(
                    data,
                    to: configURL,
                    directoryIdentity: durableDirectoryIdentity,
                    additionalDirectoriesToSynchronize: [configDir.deletingLastPathComponent()]
                )
            } catch let error as DurableAtomicFileCommitter.CommitError {
                switch error {
                case .replacementCommitted,
                     .replacementCommittedWithCleanupFailure,
                     .replacementCommittedWithDurabilityAndCleanupFailure:
                    // The new file is already visible. Preserve that truth in
                    // memory even though save did not complete cleanly.
                    cachedConfig = committedConfig
                case .persistenceCleanupFailed, .persistenceAndCleanupFailed:
                    break
                }
                throw error
            }
            cachedConfig = committedConfig
            lastDiagnostic = nil
            return true
        } catch {
            recordDiagnostic(operation: .save, error: error)
            return false
        }
    }

    private func ensureDirectoryExists(initializeDurability: Bool) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: configDir.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: configDir.path])
            }
            guard initializeDurability else { return }
            let currentIdentity = try DurableDirectoryIdentity.read(at: configDir)
            if durableDirectoryIdentity?.hasSameAuthority(as: currentIdentity) == true {
                durableDirectoryIdentity = currentIdentity
                return
            }
        }
        var missingDirectories: [URL] = []
        var candidate = configDir
        while !FileManager.default.fileExists(atPath: candidate.path) {
            missingDirectories.append(candidate)
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: candidate.path])
            }
            candidate = parent
        }

        for directory in missingDirectories.reversed() {
            do {
                try createDirectory(directory)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(
                    atPath: directory.path,
                    isDirectory: &isDirectory
                ), isDirectory.boolValue else {
                    throw error
                }
                // Another process may create the same configuration ancestry
                // after discovery but before this process reaches mkdir.
            }
        }

        guard initializeDurability else { return }

        let currentIdentity = try DurableDirectoryIdentity.read(at: configDir)
        let needsDurabilityInitialization = !missingDirectories.isEmpty
            || durableDirectoryIdentity != currentIdentity
        let directoriesToSynchronize = needsDurabilityInitialization
            ? Self.directoryEntryParents(endingAt: configDir)
            : missingDirectories.reversed().map { $0.deletingLastPathComponent() }
        for directory in directoriesToSynchronize {
            try persistence.synchronizeDirectory(directory)
        }
        durableDirectoryIdentity = currentIdentity
    }

    /// Synchronize the full ancestry until one complete pass succeeds. This
    /// repairs a prior attempt that created directories but failed before their
    /// entries became durable, including retries by a fresh ConfigService.
    private static func directoryEntryParents(endingAt directoryURL: URL) -> [URL] {
        let components = directoryURL.standardizedFileURL.pathComponents
        guard components.first == "/", components.count > 1 else { return [] }

        var result = [URL(fileURLWithPath: "/", isDirectory: true)]
        var parent = result[0]
        for component in components.dropFirst().dropLast() {
            parent.appendPathComponent(component, isDirectory: true)
            result.append(parent)
        }
        return result
    }

    private func recordDiagnostic(operation: ConfigServiceDiagnostic.Operation, error: Error) {
        let diagnostic = ConfigServiceDiagnostic(
            operation: operation,
            configPath: configURL.path,
            message: error.localizedDescription
        )
        lastDiagnostic = diagnostic
        NSLog("ConfigService: \(operation.rawValue) failed for \(diagnostic.configPath): \(diagnostic.message)")
    }
}
