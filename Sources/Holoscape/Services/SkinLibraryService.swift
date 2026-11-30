import Foundation

/// User-facing failures from the skin library management boundary.
enum SkinLibraryError: Error, Equatable, LocalizedError {
    case invalidName(String)
    case duplicateName(String)
    case sourceMissing(String)
    case invalidSource(String)
    case destinationFailure(String)
    case validationFailure(String)
    case notUserManaged(String)
    case unsafePath(String)
    case activeSkin(String)

    var errorDescription: String? {
        switch self {
        case .invalidName(let name): return "The skin name '\(name)' is not valid."
        case .duplicateName(let name): return "A skin or filesystem entry named '\(name)' already exists."
        case .sourceMissing(let name): return "The source skin '\(name)' could not be found."
        case .invalidSource(let name): return "The source skin '\(name)' is invalid or unreadable."
        case .destinationFailure(let reason): return "The skin could not be written: \(reason)"
        case .validationFailure(let reason): return "The new skin failed validation: \(reason)"
        case .notUserManaged(let name): return "'\(name)' is not a user-managed directory skin."
        case .unsafePath(let name): return "The skin path for '\(name)' is unsafe."
        case .activeSkin(let name): return "The active skin '\(name)' cannot be deleted."
        }
    }
}

/// Safe filesystem/domain operations for skins created and managed in-app.
@MainActor
final class SkinLibraryService {
    enum CreationSource: Equatable {
        case starter
        case existing(String)
    }

    private let engine: SkinEngine
    private let fileManager: FileManager
    private let encoder: JSONEncoder

    init(engine: SkinEngine, fileManager: FileManager = .default) {
        self.engine = engine
        self.fileManager = fileManager
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    func create(name: String, from source: CreationSource = .starter) throws -> URL {
        try validateName(name)
        try ensureDestinationIsFree(name)

        let staging = engine.skinsDirectory
            .appendingPathComponent(".\(name).staging-\(UUID().uuidString)", isDirectory: true)
        var stagingExists = false

        do {
            try fileManager.createDirectory(at: engine.skinsDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            stagingExists = true

            switch source {
            case .starter:
                try writeStarterManifest(to: staging, name: name)
            case .existing(let sourceName):
                let (sourceDirectory, _) = try resolveApprovedSourceDirectory(named: sourceName)
                try copyDirectoryContents(from: sourceDirectory, to: staging)
                try rewriteManifestName(in: staging, to: name)
            }

            guard let definition = engine.loadSkinDefinition(from: staging) else {
                throw SkinLibraryError.validationFailure("skin.json could not be decoded")
            }
            guard definition.name == name else {
                throw SkinLibraryError.validationFailure("skin.json has an unexpected name")
            }

            let destination = try validateAndInstall(from: staging, definition: definition, name: name)
            stagingExists = false
            return destination
        } catch let error as SkinLibraryError {
            if stagingExists { try cleanupStaging(staging, after: error.localizedDescription) }
            throw error
        } catch {
            if stagingExists { try cleanupStaging(staging, after: error.localizedDescription) }
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
    }

    /// Import an external skin from a directory, `.wamp` bundle, or `.zip` archive,
    /// validating its manifest, sandbox rules, and composite assets before installing
    /// atomically into `engine.skinsDirectory`. Returns the installed skin identifier.
    @discardableResult
    func importSkin(from sourceURL: URL, nameOverride: String? = nil) throws -> String {
        guard let sourceType = try fileTypeIfPresent(at: sourceURL) else {
            throw SkinLibraryError.sourceMissing(sourceURL.lastPathComponent)
        }
        let sourceName = sourceURL.lastPathComponent
        let isDirectory: Bool
        switch sourceType {
        case .typeSymbolicLink:
            throw SkinLibraryError.unsafePath(sourceName)
        case .typeDirectory:
            isDirectory = true
            try rejectSymlinks(in: sourceURL, sourceName: sourceName)
        case .typeRegular:
            let ext = sourceURL.pathExtension.lowercased()
            guard ext == "wamp" || ext == "zip" else {
                throw SkinLibraryError.invalidSource(sourceName)
            }
            isDirectory = false
        default:
            throw SkinLibraryError.invalidSource(sourceName)
        }

        let staging = engine.skinsDirectory
            .appendingPathComponent(".import.staging-\(UUID().uuidString)", isDirectory: true)
        var stagingExists = false

        do {
            try fileManager.createDirectory(at: engine.skinsDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            stagingExists = true

            if isDirectory {
                try copyDirectoryContents(from: sourceURL, to: staging)
            } else {
                do {
                    try engine.wampLoader.extractValidatedArchive(at: sourceURL, into: staging)
                } catch let loadError as WampBundleLoader.LoadError {
                    if case .zipEntryEscapesSandbox(let path) = loadError {
                        throw SkinLibraryError.unsafePath(path)
                    }
                    throw SkinLibraryError.invalidSource(sourceName)
                }
            }

            let contentDir = try normalizedImportRoot(in: staging, sourceName: sourceName)
            try rejectSymlinks(in: contentDir, sourceName: sourceName)

            guard let initialDefinition = engine.loadSkinDefinition(from: contentDir) else {
                throw SkinLibraryError.invalidSource(sourceName)
            }

            let resolvedName: String
            if let nameOverride {
                resolvedName = nameOverride
            } else if let manifestName = initialDefinition.name, isValidName(manifestName) {
                resolvedName = manifestName
            } else {
                resolvedName = sourceURL.deletingPathExtension().lastPathComponent
            }

            try validateName(resolvedName)
            try ensureDestinationIsFree(resolvedName)

            if initialDefinition.name != resolvedName {
                try rewriteManifestName(in: contentDir, to: resolvedName)
            }
            guard let finalDefinition = engine.loadSkinDefinition(from: contentDir) else {
                throw SkinLibraryError.validationFailure("skin.json could not be decoded")
            }

            _ = try validateAndInstall(from: contentDir, definition: finalDefinition, name: resolvedName)
            if contentDir != staging {
                stagingExists = false
                do {
                    try fileManager.removeItem(at: staging)
                } catch {
                    NSLog("SkinLibraryService: could not remove import staging wrapper '\(staging.lastPathComponent)': \(error.localizedDescription)")
                }
            } else {
                stagingExists = false
            }
            return resolvedName
        } catch let error as SkinLibraryError {
            if stagingExists { try cleanupStaging(staging, after: error.localizedDescription) }
            throw error
        } catch {
            if stagingExists { try cleanupStaging(staging, after: error.localizedDescription) }
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
    }

    /// Package and export a validated user or bundled skin as a portable `.wamp` archive
    /// at `destinationURL`, writing to a sibling staging file before atomically installing/replacing.
    @discardableResult
    func exportWamp(name: String, to destinationURL: URL) throws -> URL {
        if let destinationType = try fileTypeIfPresent(at: destinationURL) {
            if destinationType == .typeSymbolicLink {
                throw SkinLibraryError.unsafePath(destinationURL.lastPathComponent)
            }
            if destinationType != .typeRegular {
                throw SkinLibraryError.destinationFailure("'\(destinationURL.lastPathComponent)' is not a regular file.")
            }
        }

        let (sourceDirectory, definition) = try resolveApprovedSourceDirectory(named: name)
        try validateComposite(from: sourceDirectory, definition: definition, name: name)

        let parentDirectory = destinationURL.deletingLastPathComponent()
        let stagingURL = parentDirectory
            .appendingPathComponent(".\(destinationURL.lastPathComponent).staging-\(UUID().uuidString).wamp")
        var stagingExists = false

        do {
            try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            try engine.wampLoader.archiveDirectory(at: sourceDirectory, to: stagingURL)
            stagingExists = fileManager.fileExists(atPath: stagingURL.path)

            if try fileTypeIfPresent(at: destinationURL) == .typeRegular {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingURL)
            } else {
                try fileManager.moveItem(at: stagingURL, to: destinationURL)
            }
            stagingExists = false
            return destinationURL
        } catch let error as SkinLibraryError {
            if stagingExists, fileManager.fileExists(atPath: stagingURL.path) {
                try cleanupStaging(stagingURL, after: error.localizedDescription)
            }
            throw error
        } catch let loadError as WampBundleLoader.LoadError {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try cleanupStaging(stagingURL, after: loadError.localizedDescription)
            }
            switch loadError {
            case .zipEntryEscapesSandbox(let path):
                throw SkinLibraryError.unsafePath(path)
            case .ioFailure(let detail):
                throw SkinLibraryError.destinationFailure(detail)
            default:
                throw SkinLibraryError.validationFailure(loadError.localizedDescription)
            }
        } catch {
            if stagingExists, fileManager.fileExists(atPath: stagingURL.path) {
                try cleanupStaging(stagingURL, after: error.localizedDescription)
            }
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
    }

    /// Returns the resolved skin directory, including bundled skins and
    /// extracted bundle sources, for a UI reveal action.
    func revealURL(for name: String) throws -> URL {
        guard isSafePathComponent(name), name != "Default" else { throw SkinLibraryError.notUserManaged(name) }
        guard let url = engine.resolvedSkinDirectoryForManagement(named: name) else {
            throw SkinLibraryError.sourceMissing(name)
        }
        guard try !isSymbolicLink(url), isApprovedSourceDirectory(url), try isRealDirectory(url) else {
            throw SkinLibraryError.unsafePath(name)
        }
        return url
    }

    func isUserManaged(name: String) -> Bool {
        guard name != "Default" else { return false }
        let url = engine.skinsDirectory.appendingPathComponent(name, isDirectory: true)
        do {
            return try isSafeUserDirectory(url)
        } catch {
            NSLog("SkinLibraryService: could not inspect user skin '\(name)': \(error.localizedDescription)")
            return false
        }
    }

    func delete(name: String, activeSkinName: String?) throws {
        if name.caseInsensitiveCompare(activeSkinName ?? "") == .orderedSame {
            throw SkinLibraryError.activeSkin(name)
        }
        guard name != "Default" else { throw SkinLibraryError.notUserManaged(name) }
        let url = engine.skinsDirectory.appendingPathComponent(name, isDirectory: true)
        if try isSymbolicLink(url) {
            throw SkinLibraryError.unsafePath(name)
        }
        guard try isSafeUserDirectory(url) else {
            if !isSafePathComponent(name) { throw SkinLibraryError.unsafePath(name) }
            throw SkinLibraryError.notUserManaged(name)
        }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
    }

    private func isValidName(_ name: String) -> Bool {
        !name.isEmpty
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            && isSafePathComponent(name)
            && name.caseInsensitiveCompare("Default") != .orderedSame
    }

    private func validateName(_ name: String) throws {
        guard isValidName(name) else {
            throw SkinLibraryError.invalidName(name)
        }
    }

    private func resolveApprovedSourceDirectory(named sourceName: String) throws -> (URL, SkinDefinition) {
        guard isSafePathComponent(sourceName),
              sourceName.caseInsensitiveCompare("Default") != .orderedSame else {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        guard let sourceDirectory = engine.resolvedSkinDirectoryForManagement(named: sourceName) else {
            throw SkinLibraryError.sourceMissing(sourceName)
        }
        if try fileType(at: sourceDirectory) == .typeSymbolicLink {
            throw SkinLibraryError.unsafePath(sourceName)
        }
        guard isApprovedSourceDirectory(sourceDirectory) else {
            throw SkinLibraryError.unsafePath(sourceName)
        }
        try rejectSymlinks(in: sourceDirectory, sourceName: sourceName)
        guard let definition = engine.loadSkinDefinition(from: sourceDirectory) else {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        return (sourceDirectory, definition)
    }

    private func validateComposite(from contentDir: URL, definition: SkinDefinition, name: String) throws {
        let validated: LoadedSkin
        do {
            validated = try engine.loadComposite(from: contentDir, name: name)
        } catch {
            throw SkinLibraryError.validationFailure(error.localizedDescription)
        }
        engine.unregisterFonts(validated.fonts)

        if definition.chrome != nil, validated.chrome == nil {
            throw SkinLibraryError.validationFailure(validated.validationBannerReason ?? "chrome validation failed")
        }
        if definition.layout?.islands != nil, validated.layout?.islands == nil {
            throw SkinLibraryError.validationFailure(validated.validationBannerReason ?? "layout.islands validation failed")
        }
        if definition.chrome == nil,
           definition.windowShape != nil,
           ShapedWindowController.isFeatureFlagEnabled(),
           validated.windowShape == nil {
            throw SkinLibraryError.validationFailure(validated.validationBannerReason ?? "windowShape validation failed")
        }
    }

    private func validateAndInstall(from contentDir: URL, definition: SkinDefinition, name: String) throws -> URL {
        try validateComposite(from: contentDir, definition: definition, name: name)
        try synchronizeManifest(in: contentDir)
        try ensureDestinationIsFree(name)
        let destination = engine.skinsDirectory.appendingPathComponent(name, isDirectory: true)
        try fileManager.moveItem(at: contentDir, to: destination)
        return destination
    }

    private func normalizedImportRoot(in staging: URL, sourceName: String) throws -> URL {
        let directManifest = staging.appendingPathComponent("skin.json")
        if try fileTypeIfPresent(at: directManifest) == .typeRegular {
            removeFinderMetadata(in: staging)
            return staging
        }

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        } catch {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        let meaningful = entries.filter { !Self.ignoredFinderEntries.contains($0.lastPathComponent) }
        guard meaningful.count == 1, let candidate = meaningful.first else {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        guard try fileTypeIfPresent(at: candidate) == .typeDirectory,
              try fileTypeIfPresent(at: candidate.appendingPathComponent("skin.json")) == .typeRegular else {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        removeFinderMetadata(in: candidate)
        return candidate
    }

    private func removeFinderMetadata(in directory: URL) {
        for name in Self.ignoredFinderEntries {
            let metadataURL = directory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: metadataURL.path) {
                try? fileManager.removeItem(at: metadataURL)
            }
        }
    }

    private static let ignoredFinderEntries: Set<String> = [".DS_Store", "__MACOSX"]

    private func isSafePathComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\") else { return false }
        return !name.contains(":")
    }

    private func ensureDestinationIsFree(_ name: String) throws {
        if engine.availableSkins().contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw SkinLibraryError.duplicateName(name)
        }
        let entries: [URL]
        guard fileManager.fileExists(atPath: engine.skinsDirectory.path) else { return }
        do {
            entries = try fileManager.contentsOfDirectory(at: engine.skinsDirectory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
        if entries.contains(where: { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }) {
            throw SkinLibraryError.duplicateName(name)
        }
    }

    private func writeStarterManifest(to directory: URL, name: String) throws {
        let starter = SkinDefinition(
            windowBackground: "#10151d",
            titleBarBackground: "#182331",
            sidebarBackground: "#121b27",
            tabActiveColor: "#8de7ff",
            tabInactiveColor: "#75879b",
            textForeground: "#e7f2f8",
            ansiColors: ["#10151d", "#ff6b7a", "#8be28b", "#ffd166", "#78b7ff", "#d19cff", "#66d9e8", "#e7f2f8", "#526273", "#ff9aa5", "#a8f0a8", "#ffe29a", "#a8d0ff", "#e4c2ff", "#a5edf5", "#ffffff"],
            version: "2.0",
            name: name,
            author: "Holoscape",
            description: "A clean, modern dark workspace with cool blue surfaces and high-contrast readable type.",
            surfaces: [
                "window.background": SurfaceDescriptor(fill: .gradient(direction: .vertical, stops: [.init(offset: 0, color: "#10151d"), .init(offset: 1, color: "#1a2735")])),
                "tabBar.container": SurfaceDescriptor(fill: .color("#182331"), border: .init(color: "#33495d", width: 1), corner: .uniform(10)),
                "tabBar.tab.active": SurfaceDescriptor(fill: .color("#24485b"), corner: .uniform(8), font: .init(family: "SF Pro", size: 13, weight: "semibold"), text: .init(color: "#e7f2f8", shadow: nil)),
                "tabBar.tab.normal": SurfaceDescriptor(fill: .color("#182331"), corner: .uniform(8), font: .init(family: "SF Pro", size: 13, weight: "medium"), text: .init(color: "#9db0c3", shadow: nil)),
                "sidebar.container": SurfaceDescriptor(fill: .color("#121b27")),
                "sidebar.row.normal": SurfaceDescriptor(font: .init(family: "SF Pro", size: 13, weight: "regular"), text: .init(color: "#c5d4df", shadow: nil)),
                "sidebar.row.selected": SurfaceDescriptor(fill: .color("#24485b"), corner: .uniform(8), font: .init(family: "SF Pro", size: 13, weight: "semibold"), text: .init(color: "#ffffff", shadow: nil)),
                "inputBox.container": SurfaceDescriptor(fill: .color("#0c1118"), border: .init(color: "#2b3d4e", width: 1), corner: .uniform(12), padding: .init(top: 10, right: 12, bottom: 10, left: 12)),
                "inputBox.field": SurfaceDescriptor(fill: .color("#101923"), corner: .uniform(9), font: .init(family: "SF Pro", size: 14, weight: "regular"), text: .init(color: "#e7f2f8", shadow: nil)),
                "sessionLauncher.container": SurfaceDescriptor(fill: .color("#111b26"), border: .init(color: "#33495d", width: 1), corner: .uniform(14)),
                "sessionLauncher.row": SurfaceDescriptor(corner: .uniform(8), font: .init(family: "SF Pro", size: 13, weight: "medium"), text: .init(color: "#e7f2f8", shadow: nil)),
                "settings.panel": SurfaceDescriptor(fill: .color("#121b27"), border: .init(color: "#2b3d4e", width: 1), corner: .uniform(14))
            ]
        )
        let data = try encoder.encode(starter)
        try data.write(to: directory.appendingPathComponent("skin.json"), options: .atomic)
    }

    private func rewriteManifestName(in directory: URL, to name: String) throws {
        let manifestURL = directory.appendingPathComponent("skin.json")
        do {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
            guard var manifest = object else { throw SkinLibraryError.invalidSource(directory.lastPathComponent) }
            manifest["name"] = name
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: manifestURL, options: .atomic)
        } catch let error as SkinLibraryError { throw error }
        catch { throw SkinLibraryError.invalidSource(directory.lastPathComponent) }
    }

    private func copyDirectoryContents(from source: URL, to destination: URL) throws {
        let entries = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        for entry in entries {
            try fileManager.copyItem(at: entry, to: destination.appendingPathComponent(entry.lastPathComponent))
        }
    }

    private func isApprovedSourceDirectory(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return engine.approvedSkinSourceRoots.contains { root in
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
            return resolved != resolvedRoot && resolved.hasPrefix(resolvedRoot + "/")
        }
    }

    private func rejectSymlinks(in root: URL, sourceName: String) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        if try fileType(at: root) == .typeSymbolicLink {
            throw SkinLibraryError.unsafePath(sourceName)
        }

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch {
            throw SkinLibraryError.invalidSource(sourceName)
        }
        for entry in entries {
            if try fileType(at: entry) == .typeSymbolicLink {
                throw SkinLibraryError.invalidSource(sourceName)
            }
            var childIsDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: entry.path, isDirectory: &childIsDirectory), childIsDirectory.boolValue {
                try rejectSymlinks(in: entry, sourceName: sourceName)
            }
        }
    }

    private func fileType(at url: URL) throws -> FileAttributeType {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType else {
                throw SkinLibraryError.invalidSource(url.lastPathComponent)
            }
            return type
        } catch let error as SkinLibraryError {
            throw error
        } catch {
            throw SkinLibraryError.invalidSource(url.lastPathComponent)
        }
    }

    private func synchronizeManifest(in directory: URL) throws {
        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: directory.appendingPathComponent("skin.json")) }
        catch { throw SkinLibraryError.destinationFailure(error.localizedDescription) }
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            let synchronizationError = error.localizedDescription
            do {
                try handle.close()
            } catch {
                throw SkinLibraryError.destinationFailure(
                    "\(synchronizationError); closing skin.json also failed: \(error.localizedDescription)"
                )
            }
            throw SkinLibraryError.destinationFailure(synchronizationError)
        }
    }

    private func cleanupStaging(_ staging: URL, after originalFailure: String) throws {
        do {
            try fileManager.removeItem(at: staging)
        } catch {
            throw SkinLibraryError.destinationFailure(
                "\(originalFailure); staging cleanup also failed: \(error.localizedDescription)"
            )
        }
    }

    private func isSafeResolvedDirectory(_ url: URL) -> Bool {
        let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPath = engine.skinsDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedPath != rootPath && resolvedPath.hasPrefix(rootPath + "/")
    }

    private func isSafeUserDirectory(_ url: URL) throws -> Bool {
        let rootPath = engine.skinsDirectory.standardizedFileURL.path
        let candidate = url.standardizedFileURL
        let candidatePath = candidate.path
        guard isSafePathComponent(url.lastPathComponent),
              candidatePath.hasPrefix(rootPath + "/"),
              candidatePath != rootPath,
              try !isSymbolicLink(candidate),
              try isRealDirectory(candidate),
              isSafeResolvedDirectory(candidate) else { return false }
        let manifest = candidate.appendingPathComponent("skin.json")
        return try !isSymbolicLink(manifest) && fileTypeIfPresent(at: manifest) == .typeRegular
    }

    private func isRealDirectory(_ url: URL) throws -> Bool {
        try fileTypeIfPresent(at: url) == .typeDirectory
    }

    private func isSymbolicLink(_ url: URL) throws -> Bool {
        try fileTypeIfPresent(at: url) == .typeSymbolicLink
    }

    private func fileTypeIfPresent(at url: URL) throws -> FileAttributeType? {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType else {
                throw SkinLibraryError.destinationFailure("Could not determine the filesystem type of '\(url.lastPathComponent)'.")
            }
            return type
        } catch {
            let cocoaError = error as NSError
            if cocoaError.domain == NSCocoaErrorDomain,
               (cocoaError.code == NSFileNoSuchFileError || cocoaError.code == NSFileReadNoSuchFileError) {
                return nil
            }
            throw SkinLibraryError.destinationFailure(error.localizedDescription)
        }
    }
}
