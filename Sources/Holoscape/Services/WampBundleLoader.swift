import Foundation
import CryptoKit
import ZIPFoundation

/// Loads `.wamp` skin bundles (ZIP archives with a `.wamp` extension)
/// into a SHA-256-keyed on-disk cache and returns the unzipped
/// directory URL. Applies the same two-layer sandbox used for
/// directory-layout skins (`SkinEngine.validateAssetPath` string gate +
/// `assertPathResolvesInside` symlink-resolve gate) plus per-asset and
/// per-bundle 50 MB size caps so a malicious bundle can't fill the
/// cache disk.
///
/// Cache layout: `cacheRoot/<sha256-hex>/` contains the unzipped skin
/// tree (a clone of the directory-layout skin format so downstream
/// pipeline steps — `loadImages`, `loadNinepatchSidecar`, `registerFonts` —
/// don't need to care whether they started from a `.wamp` or a folder).
///
/// `@MainActor` because `SkinEngine` is `@MainActor` and this type is
/// only ever touched from there. The ZIPFoundation `Archive` API is
/// thread-safe for read-only use, but we hold everything on the main
/// actor to keep the ownership story simple.
@MainActor
final class WampBundleLoader {

    /// Errors raised by `unzipIfNeeded`. Specific cases let callers
    /// surface different banner text and distinct log lines per
    /// Requirement 13.5.
    enum LoadError: LocalizedError, Equatable {
        /// Foundation could not resolve the user's caches directory.
        /// Directory-layout skins remain usable, but `.wamp` bundles
        /// cannot be extracted without an explicit cache authority.
        case cacheDirectoryUnavailable
        /// Bundle bytes couldn't be read or hashed, or a partial
        /// extraction couldn't be cleaned up.
        case ioFailure(String)
        /// File doesn't open as a ZIP archive at all.
        case notAZip(String)
        /// An entry's path violates the sandbox (`..`, absolute path,
        /// URL scheme, or a symlink resolving outside the cache subdir).
        case zipEntryEscapesSandbox(String)
        /// Single asset's uncompressed size exceeded 50 MB.
        case assetTooLarge(path: String, bytes: Int)
        /// Running total of uncompressed bytes would exceed 50 MB.
        case bundleTooLarge(bytes: Int)
        /// Bundle extracted cleanly but has no `skin.json` at the root.
        case missingManifest

        var errorDescription: String? {
            switch self {
            case .cacheDirectoryUnavailable:
                return "WAMP cache directory is unavailable"
            case .ioFailure(let detail):
                return detail
            case .notAZip(let name):
                return "'\(name)' is not a valid ZIP archive"
            case .zipEntryEscapesSandbox(let path):
                return "WAMP entry escapes the cache sandbox: '\(path)'"
            case .assetTooLarge(let path, let bytes):
                return "WAMP asset '\(path)' exceeds the size cap (\(bytes) bytes)"
            case .bundleTooLarge(let bytes):
                return "WAMP bundle exceeds the size cap (\(bytes) bytes)"
            case .missingManifest:
                return "WAMP bundle is missing skin.json"
            }
        }
    }

    /// 50 MB per-asset and per-bundle. Defaults; tests can override
    /// via init parameters to keep property tests from churning real
    /// 50 MB data on every iteration.
    static let defaultAssetSizeCap = 50 * 1024 * 1024
    static let defaultBundleSizeCap = 50 * 1024 * 1024

    // Legacy aliases so call sites and tests that read
    // `WampBundleLoader.assetSizeCap` / `.bundleSizeCap` still work.
    static let assetSizeCap = defaultAssetSizeCap
    static let bundleSizeCap = defaultBundleSizeCap

    /// Root directory for the hash-keyed cache. Nil only when Foundation
    /// cannot resolve the user's caches directory. Injectable for tests.
    let cacheRoot: URL?

    /// Instance cap on a single asset's uncompressed size. Defaults
    /// to `Self.defaultAssetSizeCap`. Property tests override with a
    /// tiny value to exercise the rejection path without writing
    /// megabytes per iteration.
    let assetSizeCap: Int

    /// Instance cap on the running total of all assets in a bundle.
    let bundleSizeCap: Int

    /// Removes one cache entry during LRU eviction. Injectable so deletion
    /// failures can be exercised deterministically without depending on
    /// filesystem permission behavior.
    private let removeCacheEntry: (URL) throws -> Void

    /// The SkinEngine holds the sandbox helpers
    /// (`validateAssetPath`, `assertPathResolvesInside`). Weak to avoid
    /// a retain cycle — the engine owns the loader.
    weak var sandbox: SkinEngine?

    init(
        cacheRoot: URL?,
        assetSizeCap: Int = WampBundleLoader.defaultAssetSizeCap,
        bundleSizeCap: Int = WampBundleLoader.defaultBundleSizeCap,
        removeCacheEntry: @escaping (URL) throws -> Void = { url in
            try FileManager.default.removeItem(at: url)
        }
    ) {
        self.cacheRoot = cacheRoot
        self.assetSizeCap = assetSizeCap
        self.bundleSizeCap = bundleSizeCap
        self.removeCacheEntry = removeCacheEntry
    }

    /// Return the unzipped directory URL for `bundleURL`, unzipping on
    /// cache miss. Second call with an unchanged bundle hits the cache
    /// (keyed by SHA-256 of the bundle bytes).
    ///
    /// On throw from any step beyond the initial hash read, the
    /// partial extraction is cleaned up so the cache never contains a
    /// half-unzipped subdirectory.
    func unzipIfNeeded(bundleURL: URL) throws -> URL {
        guard let cacheRoot else {
            throw LoadError.cacheDirectoryUnavailable
        }
        let hash = try contentHash(bundleURL)
        let subdir = cacheRoot.appendingPathComponent(hash)

        // Fast path: cache hit. We require both the directory and a
        // `skin.json` at its root so a previous failed extraction
        // (leftover empty directory) doesn't register as a hit.
        let manifestPath = subdir.appendingPathComponent("skin.json").path
        if FileManager.default.fileExists(atPath: subdir.path),
           FileManager.default.fileExists(atPath: manifestPath) {
            // Bump mtime so LRU purge sees this as recently used.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: subdir.path
            )
            return subdir
        }

        // Cache miss. Extract with validation + size caps.
        do {
            try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
            try extractArchive(at: bundleURL, into: subdir)
        } catch {
            let primaryError = Self.typedIOError(error)
            if FileManager.default.fileExists(atPath: subdir.path) {
                do {
                    try FileManager.default.removeItem(at: subdir)
                } catch {
                    throw LoadError.ioFailure(
                        "bundle extraction failed (\(primaryError)); partial-cache cleanup failed: \(error.localizedDescription)"
                    )
                }
            }
            throw primaryError
        }

        // Post-condition: the extracted tree must have a skin.json at
        // its root. `SkinEngine.loadComposite` would fail later with a
        // more generic "unknown skin" error; catching it here pins the
        // issue to the bundle structure.
        guard FileManager.default.fileExists(atPath: manifestPath) else {
            do {
                try FileManager.default.removeItem(at: subdir)
            } catch {
                throw LoadError.ioFailure(
                    "bundle is missing skin.json and cache cleanup failed: \(error.localizedDescription)"
                )
            }
            throw LoadError.missingManifest
        }

        return subdir
    }

    /// Extract a ZIP-backed skin archive (`.wamp` or `.zip`) into `destination`,
    /// reusing every sandbox path check, symlink gate, non-file skip, and size cap.
    func extractValidatedArchive(at archiveURL: URL, into destination: URL) throws {
        do {
            try extractArchive(at: archiveURL, into: destination)
        } catch {
            throw Self.typedIOError(error)
        }
    }

    /// Package a directory-layout skin into a portable `.wamp` ZIP archive,
    /// enforcing sandbox path rules, symlink rejection, manifest presence, and size caps.
    internal func archiveDirectory(at sourceDirectory: URL, to archiveURL: URL) throws {
        guard let sandbox = self.sandbox else {
            throw LoadError.ioFailure(
                "sandbox not configured — refusing to archive; SkinEngine must set loader.sandbox"
            )
        }

        let sourceType = try Self.itemType(at: sourceDirectory)
        if sourceType == .typeSymbolicLink {
            throw LoadError.zipEntryEscapesSandbox(sourceDirectory.lastPathComponent)
        }
        guard sourceType == .typeDirectory else {
            throw LoadError.ioFailure("source skin is not a directory: '\(sourceDirectory.lastPathComponent)'")
        }

        let manifestURL = sourceDirectory.appendingPathComponent("skin.json")
        let manifestType = try? Self.itemType(at: manifestURL)
        if manifestType == .typeSymbolicLink {
            throw LoadError.zipEntryEscapesSandbox("skin.json")
        }
        guard manifestType == .typeRegular else {
            throw LoadError.missingManifest
        }

        var collected: [(relativePath: String, fileURL: URL)] = []
        var runningTotal = 0
        try collectArchiveFiles(
            in: sourceDirectory,
            root: sourceDirectory,
            relativePrefix: "",
            sandbox: sandbox,
            runningTotal: &runningTotal,
            into: &collected
        )
        collected.sort { $0.relativePath < $1.relativePath }

        do {
            try FileManager.default.createDirectory(
                at: archiveURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: archiveURL.path) {
                try FileManager.default.removeItem(at: archiveURL)
            }
            let archive = try Archive(url: archiveURL, accessMode: .create)
            for item in collected {
                let data = try Data(contentsOf: item.fileURL, options: .mappedIfSafe)
                guard data.count <= self.assetSizeCap else {
                    throw LoadError.assetTooLarge(path: item.relativePath, bytes: data.count)
                }
                try archive.addEntry(
                    with: item.relativePath,
                    type: .file,
                    uncompressedSize: Int64(data.count),
                    compressionMethod: .deflate
                ) { position, size in
                    let start = Int(position)
                    guard start < data.count else { return Data() }
                    let end = min(start + size, data.count)
                    return data.subdata(in: start..<end)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: archiveURL)
            throw Self.typedIOError(error)
        }
    }

    /// SHA-256 of `bundleURL`'s bytes, lowercase hex-encoded. Property 9
    /// (deterministic, byte-sensitive) is verified in tests.
    func contentHash(_ bundleURL: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: bundleURL, options: .mappedIfSafe)
        } catch {
            throw LoadError.ioFailure("could not read bundle: \(error.localizedDescription)")
        }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func typedIOError(_ error: Error) -> LoadError {
        if let loadError = error as? LoadError {
            return loadError
        }
        return .ioFailure(error.localizedDescription)
    }

    /// Walk `cacheRoot` and remove oldest subdirectories (by directory
    /// mtime) until the total on-disk size is ≤ `cap` (default
    /// `Self.bundleSizeCap`). `preserving` is the hash of the currently-
    /// active bundle — its subdirectory is never evicted, even if it's
    /// the oldest entry (Property 14).
    ///
    /// Callable from `SkinEngine.init` as startup cleanup. Idempotent:
    /// returns immediately when total size is already under cap.
    ///
    /// `cap` is parameterized so property tests can drive the invariant
    /// with tiny (KB-scale) entries rather than real 50 MB data, keeping
    /// the test suite fast. Production always uses the default.
    func purgeLRU(preserving: String?, cap: Int? = nil) throws {
        guard let cacheRoot else {
            throw LoadError.cacheDirectoryUnavailable
        }
        let effectiveCap = cap ?? self.bundleSizeCap
        guard FileManager.default.fileExists(atPath: cacheRoot.path) else { return }

        struct Entry {
            let url: URL
            let mtime: Date
            let bytes: Int
            let name: String
        }

        let entries: [Entry] = (try FileManager.default.contentsOfDirectory(
            at: cacheRoot, includingPropertiesForKeys: [.contentModificationDateKey]
        )).compactMap { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
                  isDir.boolValue else { return nil }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let bytes = Self.directorySize(at: url)
            return Entry(url: url, mtime: mtime, bytes: bytes, name: url.lastPathComponent)
        }

        var total = entries.reduce(0) { $0 + $1.bytes }
        guard total > effectiveCap else { return }

        // Oldest first. Skip `preserving`.
        let evictable = entries
            .filter { $0.name != preserving }
            .sorted { $0.mtime < $1.mtime }

        for entry in evictable {
            guard total > effectiveCap else { break }
            do {
                try removeCacheEntry(entry.url)
            } catch {
                throw LoadError.ioFailure(
                    "could not evict cache entry '\(entry.name)': \(error.localizedDescription)"
                )
            }
            total -= entry.bytes
        }
    }

    // MARK: - Private extraction

    /// Iterate archive entries once, validating each path through the
    /// SkinEngine sandbox before writing it and enforcing the size caps
    /// on the bytes actually inflated while it is written.
    ///
    /// Refuses to run if `sandbox` is nil. `try sandbox?.validate(_:)`
    /// in Swift is a silent no-op when the optional is nil — so without
    /// this guard, an unwired sandbox would bypass BOTH the string-path
    /// gate and the symlink-resolve gate and write every ZIP entry
    /// unchecked. The guard converts that class of bug from "silent
    /// security regression" into "loud init failure."
    private func extractArchive(at bundleURL: URL, into subdir: URL) throws {
        guard let sandbox = self.sandbox else {
            throw LoadError.ioFailure(
                "sandbox not configured — refusing to extract; SkinEngine must set loader.sandbox"
            )
        }

        let archive: Archive
        do {
            archive = try Archive(url: bundleURL, accessMode: .read)
        } catch {
            throw LoadError.notAZip(bundleURL.lastPathComponent)
        }

        var runningTotal = 0

        for entry in archive {
            // Skip every non-file entry type. Directories are implicit
            // (we mkdir the parent as needed when writing files); symlinks
            // are out of scope — a bundle that ships symlinks would let
            // a subsequent entry resolve through the symlink and escape
            // the cache sandbox even though its string path looks clean.
            // Dropping the whole non-file class means the attack surface
            // is "does any file-type entry pass the string gate AND the
            // post-write symlink-resolve gate?" which is what the two
            // existing gates are designed to catch.
            guard entry.type == .file else { continue }

            // 1. String-gate the entry path. Rejects `..`, absolute paths,
            //    URL schemes. Same rule as directory-layout asset paths.
            do {
                try sandbox.validateAssetPath(entry.path)
            } catch {
                throw LoadError.zipEntryEscapesSandbox(entry.path)
            }

            // 2. Create the target file and its parent directory.
            let destination = subdir.appendingPathComponent(entry.path)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard FileManager.default.createFile(atPath: destination.path, contents: nil),
                  let handle = FileHandle(forWritingAtPath: destination.path) else {
                throw LoadError.ioFailure("could not create '\(entry.path)' in the skin cache")
            }

            // 3. Extract, enforcing both size caps on the bytes actually
            //    inflated. The header's `uncompressedSize` is written by
            //    whoever made the archive, so a deflate bomb that claims
            //    1 KB must still stop at the cap instead of filling the disk.
            var assetBytes = 0
            do {
                _ = try archive.extract(entry) { chunk in
                    assetBytes += chunk.count
                    guard assetBytes <= self.assetSizeCap else {
                        throw LoadError.assetTooLarge(path: entry.path, bytes: assetBytes)
                    }
                    guard runningTotal + assetBytes <= self.bundleSizeCap else {
                        throw LoadError.bundleTooLarge(bytes: runningTotal + assetBytes)
                    }
                    try handle.write(contentsOf: chunk)
                }
                try handle.close()
            } catch {
                // Already failing; the caller removes the partial subdir,
                // so a second error from closing adds nothing.
                try? handle.close()
                if let loadError = error as? LoadError { throw loadError }
                throw LoadError.ioFailure("extraction failed for '\(entry.path)': \(error.localizedDescription)")
            }
            runningTotal += assetBytes

            // 4. Symlink-resolve gate: after the file is on disk, verify
            //    its resolved path stays inside the cache subdirectory.
            //    Catches a smuggled symlink whose string path looks
            //    clean but whose target escapes.
            do {
                try sandbox.assertPathResolvesInside(
                    destination,
                    root: subdir,
                    originalPath: entry.path
                )
            } catch {
                throw LoadError.zipEntryEscapesSandbox(entry.path)
            }
        }
    }

    /// Recursive directory size (regular files only). Used by
    /// `purgeLRU` to compute total cache footprint.
    private static func directorySize(at url: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else {
            return 0
        }
        var total = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true, let size = values?.fileSize {
                total += size
            }
        }
        return total
    }

    private func collectArchiveFiles(
        in directory: URL,
        root: URL,
        relativePrefix: String,
        sandbox: SkinEngine,
        runningTotal: inout Int,
        into collected: inout [(relativePath: String, fileURL: URL)]
    ) throws {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            throw LoadError.ioFailure(
                "could not read skin directory '\(directory.lastPathComponent)': \(error.localizedDescription)"
            )
        }

        for entry in entries {
            let name = entry.lastPathComponent
            let relativePath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let entryType = try Self.itemType(at: entry)
            if entryType == .typeSymbolicLink {
                throw LoadError.zipEntryEscapesSandbox(relativePath)
            }
            if Self.isExcludedFinderMetadata(name) {
                continue
            }

            switch entryType {
            case .typeDirectory:
                do {
                    try sandbox.assertPathResolvesInside(entry, root: root, originalPath: relativePath)
                } catch {
                    throw LoadError.zipEntryEscapesSandbox(relativePath)
                }
                try collectArchiveFiles(
                    in: entry,
                    root: root,
                    relativePrefix: relativePath,
                    sandbox: sandbox,
                    runningTotal: &runningTotal,
                    into: &collected
                )
            case .typeRegular:
                do {
                    try sandbox.validateAssetPath(relativePath)
                    try sandbox.assertPathResolvesInside(entry, root: root, originalPath: relativePath)
                } catch {
                    throw LoadError.zipEntryEscapesSandbox(relativePath)
                }
                let attributes: [FileAttributeKey: Any]
                do {
                    attributes = try FileManager.default.attributesOfItem(atPath: entry.path)
                } catch {
                    throw LoadError.ioFailure("could not inspect '\(relativePath)': \(error.localizedDescription)")
                }
                let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard bytes <= self.assetSizeCap else {
                    throw LoadError.assetTooLarge(path: relativePath, bytes: bytes)
                }
                runningTotal += bytes
                guard runningTotal <= self.bundleSizeCap else {
                    throw LoadError.bundleTooLarge(bytes: runningTotal)
                }
                collected.append((relativePath: relativePath, fileURL: entry))
            default:
                throw LoadError.zipEntryEscapesSandbox(relativePath)
            }
        }
    }

    private static func isExcludedFinderMetadata(_ name: String) -> Bool {
        name == ".DS_Store"
            || name == "__MACOSX"
            || name.hasPrefix("._")
            || name == ".Spotlight-V100"
            || name == ".Trashes"
            || name == ".fseventsd"
    }

    private static func itemType(at url: URL) throws -> FileAttributeType {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType else {
                throw LoadError.ioFailure("could not inspect file type for '\(url.lastPathComponent)'")
            }
            return type
        } catch let loadError as LoadError {
            throw loadError
        } catch {
            throw LoadError.ioFailure(error.localizedDescription)
        }
    }
}
